import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:mimox/ui/prism_bar.dart';
import 'package:mimox/ui/theme.dart';

class _BarPage extends StatelessWidget {
  const _BarPage({this.actions = const []});
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: mimoBar(context, '地球与节点', actions: actions),
    body: const SizedBox.expand(),
  );
}

void main() {
  testWidgets('the bar lays out its title and actions at phone width', (
    t,
  ) async {
    t.view.physicalSize = const Size(720, 1280);
    t.view.devicePixelRatio = 2;
    t.view.padding = const FakeViewPadding(top: 48);
    await t.pumpWidget(
      MaterialApp(
        theme: buildMimoTheme(Brightness.dark, space: true),
        home: const _BarPage(
          actions: [
            IconButton(onPressed: null, icon: Icon(Icons.refresh_rounded)),
            IconButton(onPressed: null, icon: Icon(Icons.more_horiz_rounded)),
          ],
        ),
      ),
    );
    expect(t.takeException(), isNull);
    expect(find.text('地球与节点'), findsOneWidget);
    // A root route has nothing to go back to.
    expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsNothing);
  });

  testWidgets('a pushed page gets the back chevron', (t) async {
    t.view.physicalSize = const Size(720, 1280);
    t.view.devicePixelRatio = 2;
    t.view.padding = const FakeViewPadding(top: 48);
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: buildMimoTheme(Brightness.dark, space: true),
        home: const SizedBox.expand(),
      ),
    );
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const _BarPage()),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsOneWidget);
    expect(find.byType(Divider), findsNothing);
    expect(find.byType(prism.LiquidGlass), findsOneWidget);
    final back = find.byType(prism.IconButton);
    expect(t.widget<prism.IconButton>(back).tooltip, isNotEmpty);
    await t.tap(back);
    await t.pumpAndSettle();
    expect(nav.currentState!.canPop(), isFalse);
    expect(find.byType(_BarPage), findsNothing);
  });
}
