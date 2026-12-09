import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/capsule/popup.dart' as capsule;
import 'package:mimox/ui/profile_panels.dart';
import 'package:mimox/ui/profile_picker.dart';
import 'package:mimox/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

class _BusyState extends ChangeNotifier implements AppState {
  @override
  bool busy = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pump(
  WidgetTester t, {
  bool enabled = true,
  Size size = const Size(360, 640),
  double scale = 1,
  WidgetBuilder? panelBuilder,
  Widget? control,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPadding);
  addTearDown(t.view.resetViewPadding);
  await t.pumpWidget(
    MaterialApp(
      theme: buildMimoTheme(Brightness.dark),
      localizationsDelegates: const [MimoUiLocalizationsDelegate()],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: PrismBridge(child: child!),
      ),
      home: Scaffold(
        body: SafeArea(
          child: Align(
            alignment: Alignment.topRight,
            child:
                control ??
                ProfilePanelButton(
                  enabled: enabled,
                  label: tr('查看节点'),
                  icon: Icons.expand_more_rounded,
                  popupBuilder:
                      panelBuilder ??
                      (_) => ProfilePanelFrame(
                        title: tr('节点'),
                        child: ListView.builder(
                          itemCount: 500,
                          itemBuilder: (_, i) => Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text('Node $i'),
                          ),
                        ),
                      ),
                ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  testWidgets('panel glass hands off the same material on opening and return', (
    t,
  ) async {
    await _pump(t);
    await t.tap(find.text(tr('查看节点')));
    await t.pump(const Duration(milliseconds: 120));
    final frame = find.byType(ProfilePanelFrame);
    final pane = find.descendant(
      of: frame,
      matching: find.byType(capsule.PopupMenuCard),
    );
    expect(pane, findsOneWidget);
    expect(t.widget<capsule.PopupMenuCard>(pane).bare, isTrue);
    final opening = t.widget<capsule.PopupMenuCard>(pane);
    await t.pumpAndSettle();
    final settled = t.widget<capsule.PopupMenuCard>(pane);
    expect(settled.bare, isFalse);
    expect(settled.glass, opening.glass);
    expect(settled.rim, isNotNull);
    expect(settled.shadows, isNotEmpty);
    final context = t.element(frame);
    Navigator.of(context).pop();
    await t.pump();
    final returning = t.widget<capsule.PopupMenuCard>(pane);
    expect(returning.bare, isTrue);
    expect(returning.glass, settled.glass);
    await t.pumpAndSettle();
    expect(frame, findsNothing);
    expect(find.text(tr('查看节点')).hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('node control starts the real popup on pointer down', (t) async {
    await _pump(t);
    expect(find.byType(capsule.PopupAnchor), findsOneWidget);
    final gesture = await t.startGesture(t.getCenter(find.text(tr('查看节点'))));
    await t.pump();
    expect(find.byType(ProfilePanelFrame), findsOneWidget);
    await gesture.up();
    await t.pumpAndSettle();
    expect(find.text('Node 0'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('disabled node control never opens its press target', (t) async {
    await _pump(t, enabled: false);
    final gesture = await t.startGesture(t.getCenter(find.text(tr('查看节点'))));
    await t.pump();
    expect(find.byType(ProfilePanelFrame), findsNothing);
    await gesture.up();
    await t.pumpAndSettle();
    await t.tap(find.text(tr('查看节点')));
    await t.pumpAndSettle();
    expect(find.byType(ProfilePanelFrame), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('busy current-profile arrow has a disabled underlying button', (
    t,
  ) async {
    final state = _BusyState();
    await _pump(
      t,
      control: ProviderScope(
        overrides: [appStateProvider.overrideWith((ref) => state)],
        child: const ProfilePickerButton(),
      ),
    );
    final button = t.widget<prism.IconButton>(find.byType(prism.IconButton));
    expect(button.onPressed, isNull);
    final gesture = await t.startGesture(
      t.getCenter(find.byIcon(Icons.unfold_more_rounded)),
    );
    await t.pump();
    expect(find.byType(ProfilePanelFrame), findsNothing);
    await gesture.up();
    await t.pumpAndSettle();
    expect(find.byType(ProfilePanelFrame), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('panel action waits until the source has re-formed once', (
    t,
  ) async {
    var calls = 0;
    await _pump(
      t,
      panelBuilder: (_) => Builder(
        builder: (context) => ProfilePanelFrame(
          title: tr('节点'),
          footer: prism.FilledButton(
            onPressed: () => closeProfilePanel(context, () => calls++),
            child: const Text('Open editor'),
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
    await t.tap(find.text(tr('查看节点')));
    await t.pumpAndSettle();
    await t.tap(find.text('Open editor'));
    expect(calls, 0);
    await t.pump(const Duration(milliseconds: 200));
    expect(calls, 0);
    await t.pumpAndSettle();
    expect(calls, 1);
    expect(find.byType(ProfilePanelFrame), findsNothing);
    expect(find.text(tr('查看节点')).hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('outside dismissal and back restore the same source', (t) async {
    await _pump(t);
    await t.tap(find.text(tr('查看节点')));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(4, 630));
    await t.pumpAndSettle();
    expect(find.byType(ProfilePanelFrame), findsNothing);
    await t.tap(find.text(tr('查看节点')));
    await t.pumpAndSettle();
    expect(find.byType(ProfilePanelFrame), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(ProfilePanelFrame), findsNothing);
    expect(find.text(tr('查看节点')).hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), const Size(568, 320)]) {
    testWidgets('English 2x panel remains bounded and lazy at $size', (
      t,
    ) async {
      L10n.english = true;
      addTearDown(() => L10n.english = false);
      final built = <int>{};
      await _pump(
        t,
        size: size,
        scale: 2,
        panelBuilder: (_) => ProfilePanelFrame(
          title: tr('挑选节点到节点库'),
          footer: prism.FilledButton(
            onPressed: () {},
            child: Text(tr('保存（{0}）', [500])),
          ),
          child: ListView.builder(
            itemCount: 500,
            itemBuilder: (_, index) {
              built.add(index);
              return Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Node $index'),
              );
            },
          ),
        ),
      );
      await t.tap(find.text(tr('查看节点')));
      await t.pumpAndSettle();
      final panel = t.getRect(find.byType(ProfilePanelFrame));
      expect(panel.left, greaterThanOrEqualTo(16));
      expect(panel.right, lessThanOrEqualTo(size.width - 16));
      expect(panel.top, greaterThanOrEqualTo(24));
      expect(panel.bottom, lessThanOrEqualTo(size.height - 24));
      expect(built.length, lessThan(100));
      final list = find.descendant(
        of: find.byType(ProfilePanelFrame),
        matching: find.byType(ListView),
      );
      final nodeContext = t.element(find.text('Node 0'));
      expect(
        DefaultTextStyle.of(nodeContext).style.fontSize,
        Theme.of(nodeContext).textTheme.bodyMedium!.fontSize,
      );
      final scrollable = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      final scrollState = t.state<ScrollableState>(scrollable);
      expect(scrollState.position.viewportDimension, greaterThan(0));
      expect(scrollState.position.maxScrollExtent, greaterThan(0));
      await t.drag(list, const Offset(0, -350));
      await t.pumpAndSettle();
      expect(scrollState.position.pixels, greaterThan(0));
      expect(built.any((index) => index > 2), isTrue);
      await t.scrollUntilVisible(
        find.text('Node 10'),
        150,
        scrollable: scrollable,
      );
      await t.pumpAndSettle();
      expect(find.text('Node 10').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
