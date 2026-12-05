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
  });

  final Widget? leading, subtitle, trailing;
  final Widget title;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final row = prism.ListRow(
      leading: leading,
      title: title,
      subtitle: subtitle,
      trailing: trailing,
    );
    return onTap == null ? row : prism.PressRegion(onTap: onTap, child: row);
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
  Widget build(BuildContext context) => prism.ListRow(
    leading: leading,
    title: title,
    subtitle: subtitle,
    trailing: prism.Switch(value: value, onChanged: onChanged),
  );
}
