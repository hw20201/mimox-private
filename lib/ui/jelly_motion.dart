import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// Lets a surface yield to a drag, then spring back without changing its layout.
///
/// The child keeps its own hit shape, tap, keyboard and semantics behavior. A pan
/// competes with those taps in the gesture arena, so releasing a drag cannot
/// activate the child. [enabled] controls the motion, not the child's actions.
/// Reduced motion keeps that gesture arbitration but leaves the surface still.
class JellyMotion extends StatefulWidget {
  const JellyMotion({
    super.key,
    required this.child,
    this.enabled = true,
    this.maxOffset = 12,
    this.maxStretch = 0.14,
    this.hitTestBehavior = HitTestBehavior.deferToChild,
  }) : assert(maxOffset >= 0 && maxOffset < double.infinity),
       assert(maxStretch >= 0 && maxStretch < 1);

  final Widget child;
  final bool enabled;

  /// Use [HitTestBehavior.opaque] to let a panel's blank space accept drags.
  final HitTestBehavior hitTestBehavior;

  /// Maximum distance, in logical pixels, from the resting center.
  final double maxOffset;

  /// Maximum directional stretch at the edge of [maxOffset].
  final double maxStretch;

  @override
  State<JellyMotion> createState() => _JellyMotionState();
}

class _JellyMotionState extends State<JellyMotion>
    with SingleTickerProviderStateMixin {
  static const _spring = SpringDescription(
    mass: 1,
    stiffness: 260,
    damping: 19,
  );

  late final AnimationController _recoil =
      AnimationController.unbounded(vsync: this)
        ..addListener(_tick)
        ..addStatusListener(_settled);

  // Keep the raw pull while following the pointer and apply resistance only at
  // paint time. Re-grabbing a returning surface then starts exactly where it is.
  Offset _pull = Offset.zero;
  Offset _releaseFrom = Offset.zero;
  Offset _grabPull = Offset.zero;
  Offset? _pointerOrigin;
  bool _reduceMotion = false;

  bool get _still => _reduceMotion || widget.maxOffset == 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion == reduceMotion) return;
    _reduceMotion = reduceMotion;
    if (_reduceMotion) _reset();
  }

  @override
  void didUpdateWidget(covariant JellyMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || widget.maxOffset == 0) _reset();
  }

  void _reset() {
    _recoil.stop();
    _pull = _releaseFrom = _grabPull = Offset.zero;
    _pointerOrigin = null;
  }

  void _tick() {
    setState(() => _pull = _releaseFrom * _recoil.value);
  }

  void _settled(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    setState(() => _pull = _releaseFrom = Offset.zero);
  }

  void _grab(DragDownDetails details) {
    _recoil.stop();
    _pointerOrigin = details.globalPosition;
    _grabPull = _pull;
  }

  void _drag(DragUpdateDetails details) {
    final origin = _pointerOrigin;
    if (origin == null || !widget.enabled || _still) return;
    // Global positions are stable even while the child itself is transformed.
    final pull = _grabPull + (details.globalPosition - origin) * 0.55;
    setState(() => _pull = pull);
  }

  void _returnHome([Offset velocity = Offset.zero]) {
    _pointerOrigin = null;
    if (_pull == Offset.zero) return;
    if (!widget.enabled || _still) {
      _recoil.stop();
      setState(() => _pull = _releaseFrom = Offset.zero);
      return;
    }
    _releaseFrom = _pull;
    final speed =
        ((velocity.dx * _pull.dx + velocity.dy * _pull.dy) *
                0.55 /
                _pull.distanceSquared)
            .clamp(-3.0, 3.0)
            .toDouble();
    // This is the only ticker run: pointer following and resting need none.
    _recoil.animateWith(SpringSimulation(_spring, 1, 0, speed));
  }

  @override
  void dispose() {
    _recoil.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final distance = _pull.distance;
    final limit = widget.maxOffset;
    final offset = _still || !widget.enabled || distance == 0
        ? Offset.zero
        : _pull * (limit / (limit + distance));
    final amount = limit == 0 ? 0.0 : offset.distance / limit;
    final stretch = 1 + amount * widget.maxStretch;
    final angle = offset == Offset.zero
        ? 0.0
        : math.atan2(offset.dy, offset.dx);
    final transform = Matrix4.identity()
      ..translateByDouble(offset.dx, offset.dy, 0, 1)
      ..rotateZ(angle)
      ..scaleByDouble(stretch, 1 / stretch, 1, 1)
      ..rotateZ(-angle);
    return GestureDetector(
      behavior: widget.hitTestBehavior,
      excludeFromSemantics: true,
      dragStartBehavior: DragStartBehavior.down,
      onPanDown: widget.enabled ? _grab : null,
      onPanUpdate: widget.enabled ? _drag : null,
      onPanEnd: widget.enabled
          ? (details) => _returnHome(details.velocity.pixelsPerSecond)
          : null,
      onPanCancel: widget.enabled ? _returnHome : null,
      child: Transform(
        alignment: Alignment.center,
        transform: transform,
        child: widget.child,
      ),
    );
  }
}
