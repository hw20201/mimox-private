import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'prism_tiles.dart';

/// One choice in a [showOptionSheet].
class OptionItem<T> {
  const OptionItem(this.value, this.label, {this.leading});
  final T value;
  final String label;
  final Widget? leading;
}

/// A sheet of mutually exclusive options (a bottom sheet on phones, a side
/// sheet on desktop); resolves to the picked value, or null when dismissed.
Future<T?> showOptionSheet<T>(
  BuildContext context, {
  required String title,
  String? caption,
  required List<OptionItem<T>> options,
  T? selected,
}) {
  return prism.showSheet<T>(
    context: context,
    builder: (c) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          prism.ListHeader(title: title, caption: caption),
          for (final o in options)
            PrismTile(
              leading: o.leading,
              title: Text(o.label),
              trailing: o.value == selected ? const Icon(Icons.check_rounded) : null,
              onTap: () => Navigator.pop(c, o.value),
            ),
        ],
      ),
    ),
  );
}
