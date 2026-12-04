import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// One choice of [SlidingSegments].
class Segment<T> {
  const Segment(this.value, this.label, {this.icon, this.tooltip, this.live = false});
  final T value;
  final String label;
  final IconData? icon;
  final String? tooltip;

  /// Shows a small dot: this choice is really in effect right now.
  final bool live;
}

/// A segmented control whose highlight slides to the chosen segment (rule
/// mode, takeover, UI mode…), the labels fading between muted and white.
/// [selected] null: nothing chosen, the highlight fades out where it was.
class SlidingSegments<T> extends StatefulWidget {
  const SlidingSegments({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.height = 40,
    this.radius = 14,
    this.fontSize = 13,
    this.onDark = false,
    this.outlined = false,
    this.plainHighlight = false,
  });
  final List<Segment<T>> segments;

  /// The choice is made but not in effect yet (the takeover while
  /// disconnected): the highlight is an outline; filled means running.
  final bool outlined;

  /// A neutral highlight instead of the brand gradient: a soft white pill on
  /// dark surfaces, the panel colour on light ones.
  final bool plainHighlight;
  final T? selected;

  /// Null disables the control.
  final ValueChanged<T>? onChanged;
  final double height, radius, fontSize;

  /// Drawn over space (the earth page): glassy track.
  final bool onDark;

  @override
  State<SlidingSegments<T>> createState() => _SlidingSegmentsState<T>();
}

class _SlidingSegmentsState<T> extends State<SlidingSegments<T>> {
  /// Where the highlight last was, so it fades out in place when nothing is
  /// chosen.
  int _last = 0;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final dark = widget.onDark || Theme.of(context).brightness == Brightness.dark;
    final n = widget.segments.length;
    final i = widget.segments.indexWhere((x) => x.value == widget.selected);
    if (i >= 0) _last = i;
    const d = Duration(milliseconds: 320);
    final pad = widget.height >= 48 ? 4.0 : 3.0;
    return LayoutBuilder(builder: (context, c) {
      final icons = c.maxWidth / n >= 96;
      return Container(
        height: widget.height,
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(
          color: widget.onDark ? Colors.white.withValues(alpha: 0.06) : (dark ? Colors.white.withValues(alpha: 0.05) : m.panelHigh),
          borderRadius: BorderRadius.circular(widget.radius),
          border: Border.all(color: widget.onDark ? Colors.white.withValues(alpha: 0.10) : m.border),
        ),
        child: Stack(children: [
          AnimatedAlign(
            duration: d,
            curve: Curves.easeOutCubic,
            alignment: Alignment(n <= 1 ? 0 : -1 + 2 * _last / (n - 1), 0),
            child: FractionallySizedBox(
              widthFactor: 1 / n,
              heightFactor: 1,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                opacity: i >= 0 ? 1 : 0,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  decoration: widget.outlined
                      ? BoxDecoration(
                          color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(widget.radius - pad),
                          border: Border.all(color: Theme.of(context).colorScheme.primary, width: 1.5),
                        )
                      : widget.plainHighlight
                      ? BoxDecoration(
                          color: dark
                              ? Colors.white.withValues(alpha: 0.10)
                              : m.panelHigh,
                          borderRadius: BorderRadius.circular(widget.radius - pad),
                          border: Border.all(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.10)
                                : m.border,
                          ),
                        )
                      : BoxDecoration(
                          gradient: m.accent,
                          borderRadius: BorderRadius.circular(widget.radius - pad),
                          border: Border.all(color: Colors.transparent, width: 1.5),
                          boxShadow: [BoxShadow(color: m.glow.withValues(alpha: 0.25), blurRadius: 10)],
                        ),
                ),
              ),
            ),
          ),
          Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (k, x) in widget.segments.indexed)
              Expanded(
                child: _maybeTip(
                  x.tooltip,
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onChanged == null ? null : () => widget.onChanged!(x.value),
                    child: MouseRegion(
                      cursor: widget.onChanged == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
                      child: TweenAnimationBuilder<Color?>(
                        tween: ColorTween(
                          end: k == i ? (widget.outlined ? Theme.of(context).colorScheme.primary : Colors.white) : m.muted,
                        ),
                        duration: d,
                        curve: Curves.easeOutCubic,
                        builder: (context, color, _) => Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          if (x.icon != null && icons) ...[
                            Icon(x.icon, size: widget.fontSize + 2, color: color),
                            const SizedBox(width: 5),
                          ],
                          Flexible(
                            child: Text(
                              x.label,
                              maxLines: 1,
                              overflow: TextOverflow.fade,
                              softWrap: false,
                              style: TextStyle(fontSize: widget.fontSize, fontWeight: FontWeight.w700, color: color),
                            ),
                          ),
                          if (x.live) ...[
                            const SizedBox(width: 5),
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(color: k == i ? Colors.white : m.good, shape: BoxShape.circle),
                            ),
                          ],
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ]),
      );
    });
  }

  static Widget _maybeTip(String? tip, Widget child) =>
      tip == null ? child : Tooltip(message: tip, waitDuration: const Duration(milliseconds: 600), child: child);
}
