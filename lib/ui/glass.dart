import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// A frosted pane: blurs what lies behind it, lays a soft white tint over it
/// and draws a rim of light, with an optional accent glow underneath.
///
/// Only for small, mostly static surfaces (buttons, pills, a segmented track):
/// a pane re-samples its backdrop whenever anything behind it moves, so it
/// stays out of scrolling list rows and off full-page backgrounds.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = 14,
    this.blur = 16,
    this.onDark = true,
    this.pressed = false,
    this.glow,
    this.padding,
    this.tint,
  });

  final Widget child;
  final double radius;
  final double blur;

  /// Over the space background (white rim, dark tint) or a light page.
  final bool onDark;
  final bool pressed;

  /// Accent light under the pane, e.g. while connected.
  final Color? glow;
  final EdgeInsetsGeometry? padding;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final base = onDark ? Colors.white : Colors.black;
    final fill =
        tint ??
        (onDark
            ? Colors.white.withValues(alpha: pressed ? 0.16 : 0.08)
            : Colors.white.withValues(alpha: pressed ? 0.85 : 0.62));
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: [
          if (glow != null)
            BoxShadow(
              color: glow!.withValues(alpha: 0.35),
              blurRadius: 26,
              spreadRadius: 2,
            ),
          BoxShadow(
            color: Colors.black.withValues(alpha: onDark ? 0.22 : 0.07),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: r,
              color: fill,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: onDark
                    ? [
                        Colors.white.withValues(alpha: 0.10),
                        Colors.white.withValues(alpha: 0.01),
                      ]
                    : [
                        Colors.white.withValues(alpha: 0.90),
                        Colors.white.withValues(alpha: 0.55),
                      ],
              ),
              border: Border.all(
                color: base.withValues(alpha: onDark ? 0.20 : 0.10),
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// One choice of [GlassSegments].
class GlassSegment<T> {
  const GlassSegment(this.value, this.label, {this.icon});
  final T value;
  final String label;
  final IconData? icon;
}

/// A segmented control made of one frosted track and a lens that springs to
/// the chosen segment: the labels fade between muted and lit, and the lens
/// overshoots a hair before settling.
class GlassSegments<T> extends StatefulWidget {
  const GlassSegments({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.height = 40,
    this.onDark = true,
    this.accent,
    this.fontSize = 13,
  });

  final List<GlassSegment<T>> segments;
  final T? selected;
  final ValueChanged<T>? onChanged;
  final double height;
  final bool onDark;

  /// The lens colour when the choice is live; a neutral pane otherwise.
  final Color? accent;
  final double fontSize;

  @override
  State<GlassSegments<T>> createState() => _GlassSegmentsState<T>();
}

class _GlassSegmentsState<T> extends State<GlassSegments<T>> {
  int _last = 0;

  @override
  Widget build(BuildContext context) {
    final n = widget.segments.length;
    final i = widget.segments.indexWhere((x) => x.value == widget.selected);
    if (i >= 0) _last = i;
    final pad = widget.height >= 48 ? 4.0 : 3.0;
    final r = BorderRadius.circular(widget.height / 2);
    return SizedBox(
      height: widget.height,
      child: GlassSurface(
        radius: widget.height / 2,
        onDark: widget.onDark,
        blur: 20,
        padding: EdgeInsets.all(pad),
        child: Stack(
          children: [
            AnimatedAlign(
              duration: const Duration(milliseconds: 340),
              curve: Curves.easeOutBack,
              alignment: Alignment(n <= 1 ? 0 : -1 + 2 * _last / (n - 1), 0),
              child: FractionallySizedBox(
                widthFactor: 1 / n,
                heightFactor: 1,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 180),
                  opacity: i >= 0 ? 1 : 0,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOut,
                    decoration: BoxDecoration(
                      borderRadius: r,
                      color: widget.onDark
                          ? Colors.white.withValues(alpha: 0.14)
                          : Colors.white.withValues(alpha: 0.85),
                      border: Border.all(
                        color: (widget.accent ?? Colors.white).withValues(
                          alpha: widget.onDark ? 0.35 : 0.25,
                        ),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: (widget.accent ?? Mimo.violet).withValues(
                            alpha: 0.25,
                          ),
                          blurRadius: 12,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (k, x) in widget.segments.indexed)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onChanged == null
                          ? null
                          : () => widget.onChanged!(x.value),
                      child: TweenAnimationBuilder<Color?>(
                        tween: ColorTween(
                          end: k == i
                              ? (widget.onDark ? Colors.white : Colors.black)
                              : (widget.onDark
                                    ? Colors.white.withValues(alpha: 0.45)
                                    : Colors.black.withValues(alpha: 0.45)),
                        ),
                        duration: const Duration(milliseconds: 240),
                        curve: Curves.easeOut,
                        builder: (context, color, _) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (x.icon != null) ...[
                              Icon(
                                x.icon,
                                size: widget.fontSize + 2,
                                color: color,
                              ),
                              const SizedBox(width: 5),
                            ],
                            Flexible(
                              child: Text(
                                x.label,
                                maxLines: 1,
                                overflow: TextOverflow.fade,
                                softWrap: false,
                                style: TextStyle(
                                  fontSize: widget.fontSize,
                                  fontWeight: FontWeight.w700,
                                  color: color,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A small round glass button that dips under the finger and springs back.
class GlassIconButton extends StatefulWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.size = 40,
    this.tooltip,
    this.onDark = true,
    this.accent,
    this.busy = false,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final String? tooltip;
  final bool onDark;
  final Color? accent;
  final bool busy;

  @override
  State<GlassIconButton> createState() => _GlassIconButtonState();
}

class _GlassIconButtonState extends State<GlassIconButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final enabled = widget.onTap != null;
    final button = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => setState(() => _down = true) : null,
      onTapCancel: enabled ? () => setState(() => _down = false) : null,
      onTapUp: enabled
          ? (_) {
              setState(() => _down = false);
              widget.onTap!();
            }
          : null,
      child: AnimatedScale(
        scale: _down ? 0.90 : 1,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        child: SizedBox.square(
          dimension: widget.size,
          child: GlassSurface(
            radius: widget.size / 2,
            onDark: widget.onDark,
            pressed: _down,
            blur: 14,
            glow: widget.accent,
            child: Center(
              child: widget.busy
                  ? SizedBox(
                      width: widget.size * 0.4,
                      height: widget.size * 0.4,
                      child: const CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      widget.icon,
                      size: widget.size * 0.46,
                      color: enabled
                          ? (widget.accent ??
                                (widget.onDark ? Colors.white : m.panel))
                          : m.muted,
                    ),
            ),
          ),
        ),
      ),
    );
    if (widget.tooltip == null) return button;
    return Tooltip(message: widget.tooltip!, child: button);
  }
}

/// A frosted toggle: the track stays a thin pane, the knob springs across and
/// the track warms to the accent when on.
class GlassSwitch extends StatelessWidget {
  const GlassSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.onDark = false,
    this.accent,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool onDark;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final on = accent ?? cs.primary;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        width: 46,
        height: 28,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: value ? on.withValues(alpha: onDark ? 0.75 : 0.90) : null,
          border: Border.all(
            color: value
                ? on.withValues(alpha: 0.6)
                : (onDark ? Colors.white : Colors.black).withValues(
                    alpha: 0.18,
                  ),
          ),
        ),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutBack,
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: (value ? on : Colors.black).withValues(alpha: 0.25),
                  blurRadius: 6,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A frosted slider: a thin track with a lit fill and a glass knob that grows
/// while dragged and settles with a spring.
class GlassSlider extends StatefulWidget {
  const GlassSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
    this.label,
    this.onDark = false,
    this.accent,
  });

  final double value;
  final double min;
  final double max;
  final ValueChanged<double>? onChanged;
  final int? divisions;
  final String? label;
  final bool onDark;
  final Color? accent;

  @override
  State<GlassSlider> createState() => _GlassSliderState();
}

class _GlassSliderState extends State<GlassSlider> {
  bool _dragging = false;

  double _snap(double v) {
    final t = (v - widget.min).clamp(0.0, widget.max - widget.min);
    final d = widget.divisions;
    if (d == null || d <= 0) return widget.min + t;
    return widget.min +
        (t * d / (widget.max - widget.min)).round() *
            (widget.max - widget.min) /
            d;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = widget.accent ?? cs.primary;
    final m = Mimo.of(context);
    final span = widget.max - widget.min;
    final frac = span <= 0
        ? 0.0
        : ((widget.value - widget.min) / span).clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final knob = _dragging ? 24.0 : 18.0;
        void update(Offset pos) {
          if (widget.onChanged == null) return;
          final v = widget.min + (pos.dx / w).clamp(0.0, 1.0) * span;
          widget.onChanged!(_snap(v));
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => setState(() => _dragging = true),
          onHorizontalDragUpdate: (d) => update(d.localPosition),
          onHorizontalDragEnd: (_) => setState(() => _dragging = false),
          onTapDown: (d) => update(d.localPosition),
          child: SizedBox(
            height: 40,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Container(
                  height: 6,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(3),
                    color: (widget.onDark ? Colors.white : Colors.black)
                        .withValues(alpha: 0.10),
                  ),
                ),
                FractionallySizedBox(
                  widthFactor: frac,
                  child: Container(
                    height: 6,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(3),
                      gradient: LinearGradient(
                        colors: [accent.withValues(alpha: 0.55), accent],
                      ),
                    ),
                  ),
                ),
                AnimatedPositioned(
                  duration: _dragging
                      ? Duration.zero
                      : const Duration(milliseconds: 260),
                  curve: Curves.easeOutBack,
                  left: (w - knob) * frac,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: knob,
                    height: knob,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.onDark ? Colors.white : Colors.white,
                      border: Border.all(
                        color: accent.withValues(alpha: 0.5),
                        width: 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: accent.withValues(
                            alpha: _dragging ? 0.45 : 0.25,
                          ),
                          blurRadius: _dragging ? 16 : 8,
                        ),
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.20),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
                if (widget.label != null)
                  Positioned(
                    right: 0,
                    child: Text(
                      widget.label!,
                      style: TextStyle(
                        color: m.muted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
