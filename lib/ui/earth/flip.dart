import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Carries its child (the globe) to its new place when [layout] changes
/// (portrait ↔ landscape), in two eased steps:
///
/// 1. it shrinks where it was to a small globe (about 15 %), the landmarks
///    fading out;
/// 2. from that small size it grows straight into its new place, moving and
///    growing together and slowing right down at the end; the landmarks fade
///    back in last.
///
/// The globe itself never disappears. Done at paint time: the render box
/// remembers the global rect it last painted and transforms the child (laid
/// out at its new place) along that path, so nothing is drawn at the new
/// place before the animation starts. [builder] gets the landmark opacity to
/// pass to the globe. Give the widget a GlobalKey so it survives being moved
/// between the two layouts.
class FlipOnLayout extends StatefulWidget {
  const FlipOnLayout({
    super.key,
    required this.layout,
    required this.builder,
    this.duration = const Duration(milliseconds: 1700),
    this.anchor,
  });
  final Object layout;

  /// The page the globe sits in. Any other change of the globe's size or
  /// place inside it (a strip appearing, the window resized, the panel
  /// changing height) glides there instead of jumping. Measured against the
  /// page, so the page itself moving (tab switches) is not a change.
  final GlobalKey? anchor;
  final Widget Function(BuildContext context, ValueListenable<double> overlayOpacity) builder;
  final Duration duration;
  @override
  State<FlipOnLayout> createState() => _FlipOnLayoutState();
}

/// Where the shrink ends and the grow begins, as a fraction of the whole.
const _shrinkEnd = 0.38;

/// Size of the globe at its smallest, relative to the smaller of the two.
const _small = 0.15;

class _FlipOnLayoutState extends State<FlipOnLayout> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: widget.duration, value: 1)..addListener(_onTick);
  late final _glide = AnimationController(vsync: this, duration: const Duration(milliseconds: 460), value: 1);
  bool _glideQueued = false;
  final _overlay = ValueNotifier<double>(1);

  void _onTick() {
    final t = _c.value;
    // Landmarks: out early in the shrink, back in near the end of the grow.
    _overlay.value = t < 1 && _c.status == AnimationStatus.forward
        ? (t < _shrinkEnd
            ? 1 - Curves.easeInOutCubic.transform((t / (_shrinkEnd * 0.6)).clamp(0, 1))
            : t < 0.72
                ? 0
                : Curves.easeOutCubic.transform(((t - 0.72) / 0.28).clamp(0, 1)))
        : 1;
  }

  @override
  void dispose() {
    _c.dispose();
    _glide.dispose();
    _overlay.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Flip(
        layout: widget.layout,
        screen: MediaQuery.sizeOf(context),
        animation: _c,
        // Started after the frame that found the old rect: starting a ticker
        // from paint is not allowed.
        start: () => SchedulerBinding.instance.addPostFrameCallback((_) {
          if (mounted) _c.forward(from: 0);
        }),
        glide: _glide,
        startGlide: () {
          if (_glideQueued) return;
          _glideQueued = true;
          SchedulerBinding.instance.addPostFrameCallback((_) {
            _glideQueued = false;
            if (mounted) _glide.forward(from: 0);
          });
        },
        anchor: widget.anchor,
        child: widget.builder(context, _overlay),
      );
}

class _Flip extends SingleChildRenderObjectWidget {
  const _Flip({
    required this.layout,
    required this.screen,
    required this.animation,
    required this.start,
    required this.glide,
    required this.startGlide,
    this.anchor,
    super.child,
  });
  final Object layout;
  final Size screen;
  final Animation<double> animation, glide;
  final VoidCallback start, startGlide;
  final GlobalKey? anchor;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFlip(layout, animation, start, glide)
    ..screen = screen
    ..startGlide = startGlide
    ..anchor = anchor;

  @override
  void updateRenderObject(BuildContext context, _RenderFlip r) {
    r
      ..start = start
      ..startGlide = startGlide
      ..anchor = anchor
      ..screen = screen
      ..layoutId = layout;
  }
}

class _RenderFlip extends RenderProxyBox {
  _RenderFlip(this._layout, this._animation, this.start, this._glide);

  Object _layout;
  final Animation<double> _animation, _glide;
  VoidCallback start;
  VoidCallback startGlide = () {};
  GlobalKey? anchor;

  /// Glide (any change other than a layout flip), in the anchor's
  /// coordinates: where the globe is laid out now, and how far the drawn
  /// globe was from it when the glide started (centre offset, log of the
  /// diameter ratio). The offset fades to nothing as the glide runs. While
  /// the window is dragged the globe follows it frame by frame (the offset
  /// is kept, not restarted); only a jump beyond what the resize explains
  /// (a strip folding, the panel changing) starts a new glide.
  Rect? _gTarget;
  Offset _gOff = Offset.zero;
  double _gLs = 0;
  bool _gWaiting = false;
  Size _gScreen = Size.zero;

  /// Where the child was last drawn at rest (global), and where a running
  /// flip started.
  Rect? _last, _from;
  bool _pending = false;

  /// The screen now, and when [_last] was painted. Turning the phone swaps
  /// width and height: the old rect is mapped onto the new screen by
  /// proportion, so the globe shrinks from where it appeared, on screen.
  Size screen = Size.zero;
  Size _lastScreen = Size.zero;

  /// A flip was found but the controller has not started yet (it starts
  /// after this frame): paint at its beginning, t = 0.
  bool _waiting = false;

  set layoutId(Object v) {
    if (v == _layout) return;
    _layout = v;
    _pending = true;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addListener(markNeedsPaint);
    _glide.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _animation.removeListener(markNeedsPaint);
    _glide.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final now = localToGlobal(Offset.zero) & size;
    if (_pending) {
      _pending = false;
      final last = _last;
      if (last != null && !last.isEmpty && !size.isEmpty && last != now) {
        _from = _mapped(last, _lastScreen, screen);
        _waiting = true;
        start();
      }
    }
    _last = now;
    _lastScreen = screen;
    if (_waiting && _animation.status == AnimationStatus.forward) _waiting = false;
    final from = _from;
    final t = from == null ? 1.0 : (_waiting ? 0.0 : _animation.value);
    if (from == null || t >= 1) {
      _from = null;
      _paintGliding(context, offset);
      return;
    }
    // A flip owns the globe; the glide starts afresh after it.
    _gTarget = null;
    _gOff = Offset.zero;
    _gLs = 0;

    // The globe is drawn from the shorter side: work in displayed diameters.
    final dOld = math.min(from.width, from.height);
    final dNew = math.max(1.0, math.min(now.width, now.height));
    final dSmall = _small * math.min(dOld, dNew);
    double d;
    Offset centre;
    if (t < _shrinkEnd) {
      // Shrinks in place: slow start, quick middle, settling small.
      final k = Curves.easeInOutCubic.transform(t / _shrinkEnd);
      d = dOld + (dSmall - dOld) * k;
      centre = from.center;
    } else {
      // From small, straight into the new place: moves and grows together,
      // both slowing right down towards the end.
      final g = (t - _shrinkEnd) / (1 - _shrinkEnd);
      d = dSmall + (dNew - dSmall) * Curves.easeInOutQuart.transform(g);
      centre = Offset.lerp(from.center, now.center, Curves.easeInOutCubic.transform(g))!;
    }
    final scale = d / dNew;
    final delta = centre - now.center;
    final c = size.center(Offset.zero);
    final m = Matrix4.identity()
      ..translateByDouble(c.dx + delta.dx, c.dy + delta.dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-c.dx, -c.dy, 0, 1);
    context.pushTransform(needsCompositing, offset, m, super.paint);
  }

  Rect? _relative() {
    final a = anchor?.currentContext?.findRenderObject();
    if (a is! RenderBox || !a.attached || !a.hasSize) return null;
    try {
      return localToGlobal(Offset.zero, ancestor: a) & size;
    } catch (_) {
      return null; // not an ancestor (being moved between layouts)
    }
  }

  /// How much of the glide's offset is left: 1 at its start, 0 at rest.
  double get _gLeft {
    if (_gOff == Offset.zero && _gLs == 0) return 0;
    if (_gWaiting) return 1;
    return 1 - Curves.easeOutCubic.transform(_glide.value.clamp(0.0, 1.0));
  }

  void _paintGliding(PaintingContext context, Offset offset) {
    final now = _relative();
    // Minimised or not laid out: keep the last place, change nothing.
    if (now == null || size.isEmpty || screen.isEmpty || now.isEmpty) {
      super.paint(context, offset);
      return;
    }
    final target = _gTarget;
    if (_gWaiting && _glide.status == AnimationStatus.forward) _gWaiting = false;
    if (target == null) {
      _gTarget = now;
      _gScreen = screen;
    } else if (now != target) {
      final dT = math.max(1.0, math.min(target.width, target.height));
      final dN = math.max(1.0, math.min(now.width, now.height));
      // What the window itself changed by since the last frame: a globe
      // change within that is the drag, followed directly.
      final win = (screen.width - _gScreen.width).abs() + (screen.height - _gScreen.height).abs();
      final jump = (now.center - target.center).distance > win + 24 || (dN - dT).abs() > win + 24;
      if (jump) {
        final left = _gLeft;
        final shownC = target.center + _gOff * left;
        final shownD = dT * math.exp(_gLs * left);
        _gOff = shownC - now.center;
        _gLs = math.log(shownD / dN);
        _gWaiting = true;
        startGlide();
      }
      _gTarget = now;
    }
    _gScreen = screen;
    final left = _gLeft;
    if (left <= 0.0005) {
      _gOff = Offset.zero;
      _gLs = 0;
      super.paint(context, offset);
      return;
    }
    final scale = math.exp(_gLs * left);
    final delta = _gOff * left;
    final c = size.center(Offset.zero);
    final m = Matrix4.identity()
      ..translateByDouble(c.dx + delta.dx, c.dy + delta.dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-c.dx, -c.dy, 0, 1);
    context.pushTransform(needsCompositing, offset, m, super.paint);
  }

  static Rect _mapped(Rect r, Size from, Size to) {
    if (from.isEmpty || to.isEmpty || from == to) return r;
    final sx = to.width / from.width, sy = to.height / from.height;
    final k = math.min(sx, sy);
    return Rect.fromCenter(center: Offset(r.center.dx * sx, r.center.dy * sy), width: r.width * k, height: r.height * k);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      // While moving the child is not where it is laid out; ignore touches.
      _from != null ? false : super.hitTestChildren(result, position: position);
}
