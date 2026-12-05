import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'prism_bridge.dart';
import 'theme.dart';

/// A page's top bar in prism's typography: the back chevron iOS puts first,
/// the title, then the page's own actions.
///
/// It is a drop-in for the Material [AppBar] in a [Scaffold]'s `appBar` slot:
/// like the AppBar it leaves the status bar's height to the bar itself, so the
/// body starts below it.
PreferredSizeWidget mimoBar(
  BuildContext context,
  String title, {
  List<Widget> actions = const [],
  Widget? leading,
  PreferredSizeWidget? bottom,
  bool centerTitle = false,
  Color? background,
}) {
  return _MimoBar(
    title: title,
    actions: actions,
    leading: leading,
    bottom: bottom,
    centerTitle: centerTitle,
    background: background,
  );
}

const double _barHeight = 52;

class _MimoBar extends StatelessWidget implements PreferredSizeWidget {
  const _MimoBar({
    required this.title,
    required this.actions,
    this.leading,
    this.bottom,
    this.centerTitle = false,
    this.background,
  });

  final String title;
  final List<Widget> actions;
  final Widget? leading;
  final PreferredSizeWidget? bottom;
  final bool centerTitle;
  final Color? background;

  @override
  Size get preferredSize =>
      Size.fromHeight(_barHeight + 1 + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final top = MediaQuery.paddingOf(context).top;
    final canPop = Navigator.of(context).canPop();
    final titleText = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: prism.AppTextStyle.pageTitle.of(context),
    );
    return ColoredBox(
      color: background ?? Colors.transparent,
      child: Padding(
        padding: EdgeInsets.only(top: top),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: _barHeight,
              child: Row(
                children: [
                  if (leading != null)
                    leading!
                  else if (canPop)
                    PrismBridge(
                      child: prism.IconButton(
                        onPressed: () => Navigator.maybePop(context),
                        icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                        iconSize: 18,
                        tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                      ),
                    )
                  else
                    const SizedBox(width: 12),
                  const SizedBox(width: 4),
                  Expanded(
                    child: PrismBridge(
                      child: Align(
                        alignment: centerTitle
                            ? Alignment.center
                            : AlignmentDirectional.centerStart,
                        child: titleText,
                      ),
                    ),
                  ),
                  ...actions,
                  const SizedBox(width: 8),
                ],
              ),
            ),
            ?bottom,
            Divider(height: 1, thickness: 1, color: m.border),
          ],
        ),
      ),
    );
  }
}
