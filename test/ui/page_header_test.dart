import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/theme.dart';
import 'package:mimox/ui/widgets.dart';

Widget _host(Widget child) => MaterialApp(
  theme: buildMimoTheme(Brightness.dark, space: true),
  home: Scaffold(
    body: Align(alignment: Alignment.topLeft, child: child),
  ),
);

void main() {
  testWidgets('title row keeps one geometry with or without actions', (
    t,
  ) async {
    await t.pumpWidget(_host(const PageHeader('配置')));
    final plain = t.getSize(find.byType(PageHeader));
    final plainTitle = t.getTopLeft(find.text('配置'));
    await t.pumpWidget(
      _host(PageHeader('配置', actions: [SizedBox(width: 44, height: 44)])),
    );
    final withAction = t.getSize(find.byType(PageHeader));
    expect(withAction.height, plain.height);
    expect(t.getTopLeft(find.text('配置')), plainTitle);
  });

  testWidgets('wide layout uses the shared 28/22 inset', (t) async {
    late EdgeInsets narrow;
    late EdgeInsets wide;
    await t.pumpWidget(
      _host(
        Builder(
          builder: (context) {
            narrow = pageHeaderPadding(context);
            return const SizedBox();
          },
        ),
      ),
    );
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      _host(
        Builder(
          builder: (context) {
            wide = pageHeaderPadding(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(narrow, const EdgeInsets.fromLTRB(20, 12, 16, 8));
    expect(wide, const EdgeInsets.fromLTRB(28, 22, 16, 8));
  });
}
