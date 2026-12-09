import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/capsule/popup.dart' as capsule;
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/import_page.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/profile_import_button.dart';
import 'package:mimox/ui/theme.dart';

Future<void> pumpImportButton(
  WidgetTester t, {
  Size size = const Size(393, 852),
  double textScale = 1,
  Brightness brightness = Brightness.dark,
  bool enabled = true,
  bool supportsCamera = true,
  bool inHeader = false,
  ValueChanged<ImportStart>? onSelected,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  if (inHeader) {
    t.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(t.view.resetPadding);
    addTearDown(t.view.resetViewPadding);
  }
  final button = ProfileImportButton(
    enabled: enabled,
    supportsCamera: supportsCamera,
    onSelected: onSelected ?? (_) {},
  );
  await t.pumpWidget(
    MaterialApp(
      theme: buildMimoTheme(brightness),
      localizationsDelegates: const [MimoUiLocalizationsDelegate()],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: PrismBridge(child: child!),
      ),
      home: Scaffold(
        appBar: inHeader ? AppBar(actions: [button]) : null,
        body: const SizedBox.expand(),
        floatingActionButton: inHeader ? null : button,
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  for (final (size, scale, english) in [
    (const Size(360, 640), 1.0, false),
    (const Size(320, 568), 2.0, true),
  ]) {
    testWidgets('header import keeps all sources reachable at $size / $scale', (
      t,
    ) async {
      L10n.english = english;
      addTearDown(() => L10n.english = false);
      final selected = <ImportStart>[];
      await pumpImportButton(
        t,
        size: size,
        textScale: scale,
        inHeader: true,
        onSelected: selected.add,
      );
      await t.tap(find.byIcon(Icons.add_rounded));
      await t.pumpAndSettle();
      final scrollable = find.descendant(
        of: find.byType(capsule.PopupMenu),
        matching: find.byType(Scrollable),
      );
      final viewport = t.getRect(scrollable);
      expect(viewport.top, greaterThanOrEqualTo(24));
      expect(viewport.bottom, lessThanOrEqualTo(size.height - 24));
      await t.scrollUntilVisible(
        find.text(tr('填写节点参数')),
        120,
        scrollable: scrollable,
      );
      await t.tap(find.text(tr('填写节点参数')));
      await t.pumpAndSettle();
      expect(selected, [ImportStart.form]);
      expect(find.byType(capsule.PopupMenu), findsNothing);
      expect(find.byIcon(Icons.add_rounded).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('pressing the plus starts unfolding before release', (t) async {
    await pumpImportButton(t);
    final gesture = await t.startGesture(
      t.getCenter(find.byIcon(Icons.add_rounded)),
    );
    await t.pump();
    final openedOnDown = find.byType(capsule.PopupMenu).evaluate().length;
    await gesture.up();
    await t.pumpAndSettle();
    expect(openedOnDown, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('all six sources fit on a normal phone without scrolling', (
    t,
  ) async {
    await pumpImportButton(t);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    final scroll = t.state<ScrollableState>(
      find.descendant(
        of: find.byType(capsule.PopupMenu),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scroll.position.maxScrollExtent, 0);
    expect(find.text('扫描二维码'), findsOneWidget);
    expect(find.text('填写节点参数'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('selection waits for the return and dispatches once', (t) async {
    final selected = <ImportStart>[];
    await pumpImportButton(t, onSelected: selected.add);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    await t.tap(find.text('从剪贴板导入'));
    expect(selected, isEmpty);
    await t.pumpAndSettle();
    expect(selected, [ImportStart.clipboard]);
    expect(find.byType(capsule.PopupMenu), findsNothing);
    expect(find.byIcon(Icons.add_rounded).hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('holding and sliding to a source selects it once', (t) async {
    final selected = <ImportStart>[];
    await pumpImportButton(t, onSelected: selected.add);
    final gesture = await t.startGesture(
      t.getCenter(find.byIcon(Icons.add_rounded)),
    );
    await t.pumpAndSettle();
    await gesture.moveTo(t.getCenter(find.text('从文件导入')));
    await t.pump();
    await gesture.up();
    await t.pumpAndSettle();
    expect(selected, [ImportStart.file]);
    expect(find.byType(capsule.PopupMenu), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('outside dismissal and back restore a reusable button', (
    t,
  ) async {
    await pumpImportButton(t);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(12, 60));
    await t.pumpAndSettle();
    expect(find.byType(capsule.PopupMenu), findsNothing);
    expect(find.byIcon(Icons.add_rounded).hitTestable(), findsOneWidget);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    expect(find.byType(capsule.PopupMenu), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(capsule.PopupMenu), findsNothing);
    expect(find.byIcon(Icons.add_rounded).hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('back during opening returns to a working button', (t) async {
    await pumpImportButton(t);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pump();
    await t.pump(const Duration(milliseconds: 120));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(capsule.PopupMenu), findsNothing);
    expect(find.byIcon(Icons.add_rounded).hitTestable(), findsOneWidget);
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    expect(find.byType(capsule.PopupMenu), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('disabled import cannot open by pressing or tapping', (t) async {
    await pumpImportButton(t, enabled: false);
    final gesture = await t.startGesture(
      t.getCenter(find.byIcon(Icons.add_rounded)),
    );
    await t.pump();
    expect(find.byType(capsule.PopupMenu), findsNothing);
    await gesture.up();
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.add_rounded));
    await t.pumpAndSettle();
    expect(find.byType(capsule.PopupMenu), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), const Size(568, 320)]) {
    testWidgets('large text can scroll to the last source at $size', (t) async {
      final selected = <ImportStart>[];
      await pumpImportButton(
        t,
        size: size,
        textScale: 2,
        onSelected: selected.add,
      );
      await t.tap(find.byIcon(Icons.add_rounded));
      await t.pumpAndSettle();
      final scrollable = find.descendant(
        of: find.byType(capsule.PopupMenu),
        matching: find.byType(Scrollable),
      );
      final viewport = t.getRect(scrollable);
      expect(viewport.left, greaterThanOrEqualTo(16));
      expect(viewport.top, greaterThanOrEqualTo(16));
      expect(viewport.right, lessThanOrEqualTo(size.width - 16));
      expect(viewport.bottom, lessThanOrEqualTo(size.height - 16));
      await t.scrollUntilVisible(
        find.text('填写节点参数'),
        120,
        scrollable: scrollable,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('填写节点参数'));
      await t.pumpAndSettle();
      expect(selected, [ImportStart.form]);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('light English desktop menu retains its four available sources', (
    t,
  ) async {
    L10n.english = true;
    addTearDown(() => L10n.english = false);
    final selected = <ImportStart>[];
    await pumpImportButton(
      t,
      brightness: Brightness.light,
      size: const Size(960, 720),
      supportsCamera: false,
      onSelected: selected.add,
    );
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.byType(capsule.PopupMenu), findsOneWidget);
    final menu = t.widget<capsule.PopupMenu>(find.byType(capsule.PopupMenu));
    expect(menu.items, hasLength(4));
    final manual = find.text(tr('手动输入'));
    expect(manual, findsOneWidget);
    await t.tap(manual);
    await t.pumpAndSettle();
    expect(selected, [ImportStart.manual]);
    expect(t.takeException(), isNull);
  });
}
