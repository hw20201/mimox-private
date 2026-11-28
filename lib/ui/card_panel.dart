import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// A small card that unfolds out of the button that opened it (the 节点库
/// picker, 选择程序, the program picker): the button's own shape grows into
/// the card, anchored where the button is (down from a button near the top,
/// up from one near the bottom), the content appearing once it has room;
/// closing folds it back into the button. [from] is the button's context.
Future<T?> showCardPanel<T>(
  BuildContext from, {
  required Widget Function(BuildContext context) builder,
  double width = 520,
  double maxHeight = 640,
}) {
  final box = from.findRenderObject() as RenderBox?;
  Rect? origin;
  if (box != null && box.attached && box.hasSize) {
    origin = box.localToGlobal(Offset.zero) & box.size;
  }
  return showGeneralDialog<T>(
    context: from,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(from).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.36),
    transitionDuration: const Duration(milliseconds: 440),
    pageBuilder: (context, anim, _) {
      final m = Mimo.of(context);
      final sz = MediaQuery.sizeOf(context);
      final pad = MediaQuery.paddingOf(context);
      final btn = origin ?? Rect.fromCenter(center: sz.center(Offset.zero), width: 40, height: 40);
      final curve = CurvedAnimation(parent: anim, curve: Curves.easeInOutCubic, reverseCurve: Curves.easeInOutCubic);
      return AnimatedBuilder(
        animation: curve,
        builder: (context, child) => _Unfold(
          button: btn,
          t: curve.value,
          content: Curves.easeOut.transform(((anim.value - 0.4) / 0.6).clamp(0.0, 1.0)),
          maxSize: Size(
            math.min(width, sz.width - 24),
            (sz.height - pad.vertical - 24).clamp(200.0, maxHeight),
          ),
          safe: pad,
          from: m.panelHigh,
          to: m.panel,
          border: m.border,
          child: child,
        ),
        child: Material(type: MaterialType.transparency, child: builder(context)),
      );
    },
    transitionBuilder: (context, a, _, child) => child,
  );
}

class _Unfold extends SingleChildRenderObjectWidget {
  const _Unfold({
    required this.button,
    required this.t,
    required this.content,
    required this.maxSize,
    required this.safe,
    required this.from,
    required this.to,
    required this.border,
    super.child,
  });
  final Rect button;
  final double t, content;
  final Size maxSize;
  final EdgeInsets safe;
  final Color from, to, border;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderUnfold()..update(this);

  @override
  void updateRenderObject(BuildContext context, _RenderUnfold r) => r.update(this);
}

class _RenderUnfold extends RenderShiftedBox {
  _RenderUnfold() : super(null);

  Rect _button = Rect.zero;
  double _t = 0, _content = 0;
  Size _max = Size.zero;
  EdgeInsets _safe = EdgeInsets.zero;
  Color _from = Colors.black, _to = Colors.black, _border = Colors.white;

  /// Where the open card sits (this box's coordinates).
  Rect _card = Rect.zero;

  void update(_Unfold w) {
    final relayout = w.button != _button || w.maxSize != _max || w.safe != _safe;
    _button = w.button;
    _t = w.t;
    _content = w.content;
    _max = w.maxSize;
    _safe = w.safe;
    _from = w.from;
    _to = w.to;
    _border = w.border;
    if (relayout) {
      markNeedsLayout();
    } else {
      markNeedsPaint();
    }
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final c = child;
    if (c == null) return;
    c.layout(BoxConstraints(maxWidth: _max.width, maxHeight: _max.height), parentUsesSize: true);
    final s = c.size;
    const edge = 12.0;
    final b = _button;
    // Grows from the button's side of the window: its near edges line up
    // with the button's, so the button seems to open up.
    var left = b.center.dx > size.width / 2 ? b.right - s.width : b.left;
    var top = b.center.dy > size.height * 0.55 ? b.bottom - s.height : b.top;
    left = left.clamp(edge, math.max(edge, size.width - edge - s.width));
    top = top.clamp(_safe.top + edge, math.max(_safe.top + edge, size.height - _safe.bottom - edge - s.height));
    _card = Offset(left, top) & s;
    (c.parentData! as BoxParentData).offset = _card.topLeft;
  }

  RRect get _shape {
    final r = Rect.lerp(_button, _card, _t)!;
    final rFrom = math.min(_button.shortestSide / 2, 20.0);
    return RRect.fromRectAndRadius(r, Radius.circular(lerpDouble(rFrom, 24, _t)!));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    if (c == null) return;
    final shape = _shape.shift(offset);
    final canvas = context.canvas;
    if (_t > 0.01) {
      canvas.drawShadow(Path()..addRRect(shape), Colors.black, 14 * _t, true);
    }
    canvas.drawRRect(shape, Paint()..color = Color.lerp(_from, _to, _t)!);
    if (_content > 0) {
      context.pushClipRRect(needsCompositing, offset, shape.outerRect.shift(-offset), shape.shift(-offset), (ctx, o) {
        if (_content >= 1) {
          ctx.paintChild(c, o + (c.parentData! as BoxParentData).offset);
        } else {
          ctx.pushOpacity(o, (_content * 255).round(), (ctx2, o2) {
            ctx2.paintChild(c, o2 + (c.parentData! as BoxParentData).offset);
          });
        }
      });
    }
    context.canvas.drawRRect(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = _border,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final c = child;
    if (c == null || _t < 0.98 || !_card.contains(position)) return false;
    final off = (c.parentData! as BoxParentData).offset;
    return result.addWithPaintOffset(offset: off, position: position, hitTest: (r, p) => c.hitTest(r, position: p));
  }

  /// Taps on the card while it unfolds stay on it (no dismiss).
  @override
  bool hitTestSelf(Offset position) => _card.contains(position);
}
