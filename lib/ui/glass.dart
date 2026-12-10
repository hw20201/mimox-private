import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'dock/navigation_dock.dart' as dock;
import 'prism_bridge.dart';
import 'glass_style.dart';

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

/// Adapts mode values to the same control used by the navigation dock.
class GlassSegments<T> extends StatelessWidget {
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
  final Color? accent;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    if (segments.isEmpty) return const SizedBox.shrink();
    final enabled = onChanged != null;
    final index = segments.indexWhere((segment) => segment.value == selected);
    return Semantics(
      enabled: enabled,
      child: ExcludeFocus(
        excluding: !enabled,
        child: IgnorePointer(
          ignoring: !enabled,
          // A mode apply temporarily blocks input; keep the same lens and ink
          // while its in-flight spring lands instead of dimming or remounting it.
          child: SizedBox(
            height: height,
            child: dock.FloatingNavigationBar(
              destinations: [
                for (final segment in segments)
                  dock.NavigationDockDestination.text(
                    label: segment.label,
                    icon: segment.icon,
                  ),
              ],
              selectedIndex: index < 0 ? 0 : index,
              labelSize: fontSize,
              onSelected: (index) {
                final value = segments[index].value;
                if (value != selected) onChanged?.call(value);
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _ControlGlass extends StatelessWidget {
  const _ControlGlass({
    required this.child,
    this.lens = false,
    this.pressed = false,
  });
  final Widget child;
  final bool lens;
  final bool pressed;

  @override
  Widget build(BuildContext context) {
    final scheme = prismSchemeOf(context);
    if (!prism.LiquidGlassScope.of(context)) {
      return GlassSurface(
        radius: 40,
        onDark: Theme.of(context).brightness == Brightness.dark,
        pressed: pressed,
        child: child,
      );
    }
    return prism.LiquidGlass(
      style: lens
          ? prism.LiquidGlassStyle.lens(scheme)
          : glassPill(scheme),
      pressed: pressed,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: lens
              ? scheme.onSurface.withValues(alpha: 0.10)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(40),
        ),
        child: child,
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

/// A glass track beneath Flutter's native two-state switch. Material still owns
/// thumb dragging, gesture cancellation, keyboard actions and switch semantics;
/// the decorative pane never adds an input target or a semantic node.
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
    final colors = Theme.of(context).colorScheme;
    final on = accent ?? colors.primary;
    final off = onDark ? const Color(0xFF494949) : const Color(0xFFE0E0E0);
    return Stack(
      alignment: Alignment.center,
      children: [
        ExcludeSemantics(
          child: IgnorePointer(
            child: Opacity(
              opacity: onChanged == null ? .38 : 1,
              child: _ControlGlass(
                child: const SizedBox(width: 52, height: 32),
              ),
            ),
          ),
        ),
        Switch(
          value: value,
          onChanged: onChanged,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          trackColor: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            final color = selected ? on : off;
            return color.withValues(
              alpha: states.contains(WidgetState.disabled)
                  ? .24
                  : (selected ? .68 : .40),
            );
          }),
          thumbColor: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            final color = selected
                ? colors.onPrimary
                : (onDark ? const Color(0xFFCACACA) : const Color(0xFF737373));
            return states.contains(WidgetState.disabled)
                ? color.withValues(alpha: .38)
                : color;
          }),
          trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
      ],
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

  @override
  void didUpdateWidget(covariant GlassSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onChanged == null) _dragging = false;
  }

  double _snap(double v) {
    if (widget.max <= widget.min) return widget.min;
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

        final enabled = widget.onChanged != null && span > 0;
        final steps = (widget.divisions ?? 0) > 0 ? widget.divisions! : 100;
        return Semantics(
          enabled: enabled,
          label: widget.label,
          value: widget.value.toStringAsFixed(1),
          increasedValue: enabled
              ? _snap(widget.value + span / steps).toStringAsFixed(1)
              : null,
          decreasedValue: enabled
              ? _snap(widget.value - span / steps).toStringAsFixed(1)
              : null,
          onIncrease: enabled
              ? () => widget.onChanged!(_snap(widget.value + span / steps))
              : null,
          onDecrease: enabled
              ? () => widget.onChanged!(_snap(widget.value - span / steps))
              : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: enabled
                ? (_) => setState(() => _dragging = true)
                : null,
            onHorizontalDragUpdate: enabled
                ? (d) {
                    if (d.delta.dx != 0) update(d.localPosition);
                  }
                : null,
            onHorizontalDragEnd: enabled
                ? (_) => setState(() => _dragging = false)
                : null,
            onHorizontalDragCancel: enabled
                ? () => setState(() => _dragging = false)
                : null,
            onTapUp: enabled ? (d) => update(d.localPosition) : null,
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
                        color: _dragging ? Colors.transparent : Colors.white,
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
                      child: _dragging
                          ? const _ControlGlass(
                              lens: true,
                              pressed: true,
                              child: SizedBox.expand(),
                            )
                          : null,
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
          ),
        );
      },
    );
  }
}
