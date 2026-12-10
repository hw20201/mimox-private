import 'package:material_ui/material_ui.dart';

import 'common.dart' show SectionTitle;
import 'page_chrome.dart';
import 'widgets.dart' show SettingsGroup;

/// From this width, pages of setting groups lay out in two columns (a phone
/// on its side, tablets, desktop windows).
const kTwoColumnWidth = 820.0;

/// Single-column pages (no groups to split) keep this width when wide.
const kReadableWidth = 760.0;

/// True when the space given is wide enough for two columns.
bool twoColumns(double width) => width >= kTwoColumnWidth;

/// Marks the start of a section for [AdaptiveListView] (groups,
/// [SettingsGroup], [SectionTitle] and radio groups already are).
class AdaptiveSection extends StatelessWidget {
  const AdaptiveSection({super.key, required this.child, this.weight = 3});
  final Widget child;

  /// Rough height in list rows, for balancing the two columns.
  final double weight;
  @override
  Widget build(BuildContext context) => child;
}

/// A drop-in for `ListView(children: …)` on pages made of setting groups.
/// Narrow: the same list. Wide: the sections (a group plus the notes right
/// after it) split into two columns in reading order, the split chosen so
/// both columns are about as long; a page without groups is centred at a
/// readable width instead of stretching.
class AdaptiveListView extends StatelessWidget {
  const AdaptiveListView({
    super.key,
    required this.children,
    this.padding,
    this.controller,
  });
  final List<Widget> children;
  final EdgeInsetsGeometry? padding;
  final ScrollController? controller;

  static bool _starts(Widget w) =>
      w is SettingsGroup ||
      w is SectionTitle ||
      w is RadioGroup ||
      w is AdaptiveSection;

  static double _weight(Widget w) => switch (w) {
    SettingsGroup g => 1.5 + g.children.length,
    RadioGroup r when r.child is SettingsGroup =>
      1.5 + (r.child as SettingsGroup).children.length,
    AdaptiveSection a => a.weight,
    _ => 1,
  };

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final two = twoColumns(c.maxWidth);
        return LayoutSwitchFade(
          layout: two ? 'two' : 'one',
          child: _build(context, c, two),
        );
      },
    );
  }

  Widget _build(BuildContext context, BoxConstraints c, bool two) {
    {
      final original =
          padding ??
          EdgeInsets.only(
            top: MediaQuery.paddingOf(context).top,
            bottom: MediaQuery.paddingOf(context).bottom,
          );
      final pad = MimoPageInsets.padding(context, original);
      if (!two) {
        return ListView(
          controller: controller,
          padding: pad,
          children: children,
        );
      }
      final sections = <List<Widget>>[];
      final weights = <double>[];
      for (final w in children) {
        if (sections.isEmpty || _starts(w)) {
          sections.add([]);
          weights.add(0);
        }
        sections.last.add(w);
        weights[weights.length - 1] += _weight(w);
      }
      final starts = sections.where((s) => _starts(s.first)).length;
      if (starts < 2) {
        final extra = ((c.maxWidth - kReadableWidth) / 2).clamp(
          0.0,
          double.infinity,
        );
        return ListView(
          controller: controller,
          padding: pad.copyWith(
            left: pad.left + extra,
            right: pad.right + extra,
          ),
          children: children,
        );
      }
      // The split with the most even columns, in reading order.
      final total = weights.fold(0.0, (a, b) => a + b);
      var best = 1;
      var bestDiff = double.infinity;
      var left = 0.0;
      for (var k = 1; k < sections.length; k++) {
        left += weights[k - 1];
        final d = (2 * left - total).abs();
        if (d < bestDiff) {
          bestDiff = d;
          best = k;
        }
      }
      // Very wide windows: the columns stop growing.
      final extra = ((c.maxWidth - 1400) / 2).clamp(0.0, double.infinity);
      Widget col(Iterable<List<Widget>> s) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final x in s) ...x],
      );
      return SingleChildScrollView(
        controller: controller,
        padding: pad.copyWith(
          left: pad.left + 8 + extra,
          right: pad.right + 8 + extra,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: col(sections.take(best))),
            Expanded(child: col(sections.skip(best))),
          ],
        ),
      );
    }
  }
}

/// Wraps a layout that changes with the width (one / two columns, side by
/// side / stacked): when [layout] changes, the new arrangement settles in
/// (fade, a slight zoom and rise) instead of snapping. Still on first show.
class LayoutSwitchFade extends StatefulWidget {
  const LayoutSwitchFade({
    super.key,
    required this.layout,
    required this.child,
  });
  final Object layout;
  final Widget child;
  @override
  State<LayoutSwitchFade> createState() => _LayoutSwitchFadeState();
}

class _LayoutSwitchFadeState extends State<LayoutSwitchFade> {
  int _switches = 0;

  @override
  void didUpdateWidget(LayoutSwitchFade old) {
    super.didUpdateWidget(old);
    if (old.layout != widget.layout) _switches++;
  }

  @override
  Widget build(BuildContext context) {
    if (_switches == 0) return widget.child;
    return TweenAnimationBuilder<double>(
      key: ValueKey(_switches),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - t)),
          child: Transform.scale(scale: 0.985 + 0.015 * t, child: child),
        ),
      ),
      child: widget.child,
    );
  }
}
