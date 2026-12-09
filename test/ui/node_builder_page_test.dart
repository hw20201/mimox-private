import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/adaptive.dart';
import 'package:mimox/ui/capsule/popup.dart' as capsule;
import 'package:mimox/ui/node_builder_page.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

class _Core extends CoreController {
  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => false;
  @override
  Future<bool> start(StartRequest req) async => false;
  @override
  Future<void> stop({String? traceId}) async {}
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
}

const _shotKey = ValueKey('builder-review');

Future<AppState> _open(WidgetTester t, {double scale = 1}) async {
  final dir = Directory.systemTemp.createTempSync('mimox-builder-ui-');
  SharedPreferences.setMockInitialValues({'ui.lang': 'zh'});
  L10n.english = false;
  late AppState state;
  await t.runAsync(() async {
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: _Core(),
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
  });
  t.view.physicalSize = const Size(393, 852);
  t.view.devicePixelRatio = 1;
  t.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPadding);
  addTearDown(() async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => state.db.close());
    dir.deleteSync(recursive: true);
    L10n.english = false;
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [appStateProvider.overrideWith((ref) => state)],
      child: RepaintBoundary(
        key: _shotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildMimoTheme(Brightness.dark, space: true),
          localizationsDelegates: const [MimoUiLocalizationsDelegate()],
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: PrismBridge(child: child!),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const NodeBuilderPage(),
                  ),
                ),
                child: const Text('Open builder'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.text('Open builder'));
  await t.runAsync(() => state.repo.availableDialerTargets());
  await t.pumpAndSettle();
  return state;
}

Finder _field(String label) => find.descendant(
  of: find.ancestor(of: find.text(label), matching: find.byType(Column)).first,
  matching: find.byType(prism.TextField),
);

Future<void> _fill(WidgetTester t, String label, String value) async {
  final target = _field(label);
  await t.ensureVisible(target);
  await t.enterText(target, value);
  await t.pump();
}

String _diagnostic(WidgetTester t, AppState state) =>
    'busy=${state.busy}, lastError=${state.lastError}, '
    'visibleText=${t.widgetList<Text>(find.byType(Text).hitTestable()).map((w) => w.data).join(" | ")}';

Future<void> _selectSecurity(WidgetTester t, String label) async {
  final option = find.descendant(
    of: find.byType(prism.SegmentedControl<NodeSec>),
    matching: find.text(label),
  );
  expect(option, findsOneWidget);
  await Scrollable.ensureVisible(t.element(option), alignment: .5);
  await t.pumpAndSettle();
  expect(option.hitTestable(), findsOneWidget);
  await t.tap(option);
  await t.pumpAndSettle();
  expect(
    t
        .widget<prism.SegmentedControl<NodeSec>>(
          find.byType(prism.SegmentedControl<NodeSec>),
        )
        .value,
    label == 'TLS' ? NodeSec.tls : NodeSec.none,
  );
}

Future<void> _save(WidgetTester t, AppState state) async {
  // Observe the actual command lifecycle. An idle state before the button's
  // press animation dispatches its callback is not a save acknowledgement.
  var started = false;
  void observe() {
    if (state.busy) started = true;
  }

  state.addListener(observe);
  try {
    final button = find.widgetWithText(prism.TextButton, '添加节点');
    await t.tap(button);
    for (var i = 0; i < 300 && (!started || state.busy); i++) {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(
      started,
      isTrue,
      reason: 'Save never reached AppState: ${_diagnostic(t, state)}',
    );
    expect(state.busy, isFalse, reason: _diagnostic(t, state));
    await t.pumpAndSettle();
  } finally {
    state.removeListener(observe);
  }
}

Future<void> _capture(WidgetTester t, String name) async {
  final root = Platform.environment['MIMOX_REVIEW_ARTIFACTS'];
  if (root == null) return;
  await t.runAsync(() async {
    final boundary = t.renderObject<RenderRepaintBoundary>(
      find.byKey(_shotKey),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(root).create(recursive: true);
      await File('$root/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  setUpAll(() async {
    final icons = File(
      '/home/museops/dsh-workspace/flutter-sdk-3.50.1/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (Platform.environment['MIMOX_REVIEW_ARTIFACTS'] != null &&
        await icons.exists()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(icons.readAsBytes().then(ByteData.sublistView));
      await loader.load();
    }
    final font = Platform.environment['MIMOX_REVIEW_FONT'];
    if (font != null) {
      final loader = FontLoader('Roboto')
        ..addFont(File(font).readAsBytes().then(ByteData.sublistView));
      await loader.load();
    }
  });

  testWidgets('glass protocol menu saves directly into library once', (
    t,
  ) async {
    final state = await _open(t);
    expect(find.text('仅导入'), findsNothing);
    expect(find.text('导入并加入节点库'), findsNothing);
    await _capture(t, 'node-builder');
    await t.tap(find.text('VLESS'));
    await t.pumpAndSettle();
    expect(find.byType(capsule.PopupMenu), findsOneWidget);
    final trojan = find.descendant(
      of: find.byType(capsule.PopupMenu),
      matching: find.text('Trojan'),
    );
    await t.ensureVisible(trojan);
    await t.tap(trojan);
    await t.pumpAndSettle();
    await _fill(t, '名称（可不填）', 'Review node');
    await _fill(t, '服务器地址', 'synthetic.example');
    await _fill(t, '密码', 'synthetic-password');
    await _selectSecurity(t, 'TLS');
    await _save(t, state);
    expect(
      find.byType(NodeBuilderPage),
      findsNothing,
      reason: _diagnostic(t, state),
    );
    final nodes = await t.runAsync(() => state.repo.nodesOf(state.libraryId!));
    expect(nodes, hasLength(1));
    expect(nodes!.single.type, 'trojan');
    expect(await t.runAsync(state.repo.libraryPickIds), [nodes.single.id]);
    expect(t.takeException(), isNull);
  });

  testWidgets('write failure keeps form input and retry creates one member', (
    t,
  ) async {
    final state = await _open(t);
    await _fill(t, '名称（可不填）', 'Retry node');
    await _fill(t, '服务器地址', 'synthetic.example');
    await _fill(t, 'UUID', '00000000-0000-4000-8000-000000000001');
    await _selectSecurity(t, '无');
    await t.runAsync(
      () => state.db.customStatement(
        "CREATE TRIGGER reject_builder BEFORE INSERT ON nodes BEGIN SELECT RAISE(ABORT, 'synthetic builder rejected'); END",
      ),
    );
    await _save(t, state);
    expect(find.byType(NodeBuilderPage), findsOneWidget);
    expect(find.text('添加节点失败，请重试'), findsOneWidget);
    expect(state.lastError, contains('synthetic builder rejected'));
    expect(find.textContaining('synthetic builder rejected'), findsNothing);
    expect(find.textContaining('INSERT INTO'), findsNothing);
    expect(find.textContaining('SqliteException'), findsNothing);
    // The original credential remains in its editable input, but must never
    // be repeated in the error message or other rendered labels.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            (widget.data ?? '').contains(
              '00000000-0000-4000-8000-000000000001',
            ),
      ),
      findsNothing,
    );
    expect(
      t.widget<prism.TextField>(_field('服务器地址')).controller!.text,
      'synthetic.example',
    );
    expect(await t.runAsync(state.repo.libraryPickIds), isEmpty);
    expect(
      await t.runAsync(() => state.repo.nodesOf(state.libraryId!)),
      isEmpty,
      reason: 'Rejected write must not leave a partially persisted node',
    );
    await _capture(t, 'node-builder-save-error');
    await t.runAsync(
      () => state.db.customStatement('DROP TRIGGER reject_builder'),
    );
    await _save(t, state);
    expect(
      find.byType(NodeBuilderPage),
      findsNothing,
      reason: _diagnostic(t, state),
    );
    final retried = await t.runAsync(
      () => state.repo.nodesOf(state.libraryId!),
    );
    expect(retried, hasLength(1));
    expect(retried!.single.upstreamName, 'Retry node');
    expect(retried.single.type, 'vless');
    expect(await t.runAsync(state.repo.libraryPickIds), [retried.single.id]);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'large text keeps first field and final action reachable with keyboard',
    (t) async {
      await _open(t, scale: 2);
      await _fill(t, '服务器地址', 'synthetic.example');
      final first = _field('服务器地址');
      await Scrollable.ensureVisible(t.element(first), alignment: .5);
      await t.pumpAndSettle();
      expect(first.hitTestable(), findsOneWidget);
      expect(
        t.widget<prism.TextField>(first).controller!.text,
        'synthetic.example',
      );
      t.view.viewInsets = const FakeViewPadding(bottom: 260);
      addTearDown(t.view.resetViewInsets);
      await t.pumpAndSettle();
      final scroll = find.descendant(
        of: find.byType(AdaptiveListView),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              axisDirectionToAxis(widget.axisDirection) == Axis.vertical,
        ),
      );
      expect(scroll, findsOneWidget);
      // Android Concord has no desktop engine selector. Its final editable
      // field is the chain target, which must clear the keyboard and footer.
      // Start with the lazy-safe label finder; _field needs its ancestor to
      // exist and is resolved only after the list has built this section.
      await t.scrollUntilVisible(
        find.text('前置节点或策略组（可不填）'),
        200,
        scrollable: scroll,
        maxScrolls: 60,
      );
      final last = _field('前置节点或策略组（可不填）');
      await Scrollable.ensureVisible(t.element(last), alignment: .5);
      await t.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      final viewport = t.getRect(find.byType(AdaptiveListView));
      expect(t.getRect(last).bottom, lessThanOrEqualTo(viewport.bottom));
      await _capture(t, 'node-builder-large-text-keyboard');
      expect(find.text('添加节点').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
