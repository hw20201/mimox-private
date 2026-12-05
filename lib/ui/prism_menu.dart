import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'prism_bridge.dart';

/// An icon button that opens a prism menu, the iOS counterpart of the
/// Material [PopupMenuButton].
///
/// The menu's route is pushed on the navigator, above the page that owns the
/// button: it relies on the app-level [PrismBridge] in `main.dart` for its
/// theme, as every dialog does.
class PrismMenuButton extends StatelessWidget {
  const PrismMenuButton({
    super.key,
    required this.icon,
    required this.items,
    this.tooltip,
    this.maxVisibleItems,
  });

  final Widget icon;

  /// Rows of the menu, built when the button is pressed so they can read the
  /// state of the page.
  final List<prism.PopupMenuItem> Function() items;

  final String? tooltip;
  final int? maxVisibleItems;

  @override
  Widget build(BuildContext context) {
    return PrismBridge(
      child: prism.PopupAnchor(
        targetBuilder: (open) => prism.IconButton(
          icon: icon,
          onPressed: open,
          tooltip: tooltip,
        ),
        popupBuilder: (context) =>
            prism.PopupMenu(items: items(), maxVisibleItems: maxVisibleItems),
      ),
    );
  }
}

/// A menu row for a choice among [options], with the current one checked, as
/// [PopupMenuButton] does with `initialValue`.
List<prism.PopupMenuItem> choiceItems<T>({
  required Iterable<(T, String)> options,
  required T? value,
  required ValueChanged<T> onSelected,
}) =>
    [
      for (final (v, label) in options)
        prism.PopupMenuItem(
          label: label,
          checked: value == v,
          keepsOpen: false,
          onPressed: () => onSelected(v),
        ),
    ];
