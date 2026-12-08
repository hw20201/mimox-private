import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

/// Settings rows on prism_ui's list, while the pages migrate: the same
/// arguments as Material's [ListTile] and [SwitchListTile], so swapping one
/// for the other is a rename. The look lives here, not in every page.
///
/// prism splits the two apart: [prism.ListRow] draws the row, and press
/// feedback comes from wrapping it in a [prism.PressRegion].
class PrismTile extends StatelessWidget {
  const PrismTile({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.selected = false,
  });

  final Widget? leading, subtitle, trailing;
  final Widget title;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Marks the row as the current choice, as a list does on iOS.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final row = prism.ListRow(
      leading: leading,
      title: title,
      subtitle: subtitle,
      trailing: trailing,
    );
    final marked = selected
        ? ColoredBox(
            color: Theme.of(context).colorScheme.primary
                .withValues(alpha: 0.10),
            child: row,
          )
        : row;
    var row2 = onTap == null
        ? marked
        : prism.PressRegion(onTap: onTap, child: marked);
    // prism's press region has no long press; the gesture arena lets the
    // long press win over the tap once it fires.
    if (onLongPress != null) {
      row2 = GestureDetector(onLongPress: onLongPress, child: row2);
    }
    return row2;
  }
}

/// The app's two-state control, shared by settings and inline rule toggles.
/// Only the boolean value decides whether its track has the accent colour.
class MimoSwitch extends StatelessWidget {
  const MimoSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    // The space palette's surface colours carry a blue tint; off stays neutral.
    final offTrack = dark ? const Color(0xFF494949) : const Color(0xFFE0E0E0);
    final offThumb = dark ? const Color(0xFFCACACA) : const Color(0xFF737373);
    return Switch(
      value: value,
      onChanged: onChanged,
      trackColor: WidgetStateProperty.resolveWith((states) {
        final color = states.contains(WidgetState.selected)
            ? colors.primary
            : offTrack;
        return states.contains(WidgetState.disabled)
            ? color.withValues(alpha: 0.38)
            : color;
      }),
      thumbColor: WidgetStateProperty.resolveWith((states) {
        final color = states.contains(WidgetState.selected)
            ? colors.onPrimary
            : offThumb;
        return states.contains(WidgetState.disabled)
            ? color.withValues(alpha: 0.38)
            : color;
      }),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    );
  }
}

/// [PrismTile] with a switch on the trailing edge.
class PrismSwitchTile extends StatelessWidget {
  const PrismSwitchTile({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.onLongPress,
  });

  final Widget? leading, subtitle;
  final Widget title;
  final bool value;
  final ValueChanged<bool>? onChanged;

  /// Reset an explicit advanced override separately from the two-state toggle.
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final toggle = onChanged;
    final row = prism.ListRow(
      leading: leading,
      title: title,
      subtitle: subtitle,
      trailing: ExcludeFocus(
        child: MimoSwitch(value: value, onChanged: toggle),
      ),
    );
    Widget interactive = toggle == null
        ? row
        : prism.PressRegion(
            onTap: () => toggle(!value),
            overlay: prism.PressRegion.focusOverlay,
            child: row,
          );
    if (toggle != null && onLongPress != null) {
      interactive = GestureDetector(
        onLongPress: onLongPress,
        child: interactive,
      );
    }
    // Like SwitchListTile: one labelled semantic control and one tab stop.
    // The switch's own gesture wins over the row tap, including thumb drags.
    return MergeSemantics(
      child: Semantics(enabled: toggle != null, child: interactive),
    );
  }
}
