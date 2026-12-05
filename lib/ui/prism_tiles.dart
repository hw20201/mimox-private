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
            color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.10),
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

/// [PrismTile] with a switch on the trailing edge.
class PrismSwitchTile extends StatelessWidget {
  const PrismSwitchTile({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final Widget? leading, subtitle;
  final Widget title;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final row = prism.ListRow(
      leading: leading,
      title: title,
      subtitle: subtitle,
      trailing: prism.Switch(value: value, onChanged: onChanged),
    );
    // Material's SwitchListTile toggles from anywhere on the row; prism's
    // switch is only the control it draws, so the row carries the tap.
    final toggle = onChanged;
    return toggle == null
        ? row
        : prism.PressRegion(
            onTap: () => toggle(!value),
            child: row,
          );
  }
}
