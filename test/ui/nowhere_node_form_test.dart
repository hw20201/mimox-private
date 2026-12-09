import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/mimo_dropdown.dart';
import 'package:mimox/ui/capsule/popup.dart' as capsule;
import 'package:mimox/ui/node_builder_page.dart';
import 'package:mimox/ui/node_form.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/prism_tiles.dart';
import 'package:mimox/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

const _node = <String, Object?>{
  'name': 'Nowhere test',
  'type': 'nowhere',
  'server': 'nowhere.example',
  'port': 443,
  'password': '0123456789abcdef0123456789abcdef',
};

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
  Future<Map<String, Object?>> call(Map<String, Object?> request) async =>
      const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  void dispose() {}
}

Future<void> _pump(
  WidgetTester t, {
  bool builder = false,
  Map<String, Object?>? node,
}) async {
  final dir = Directory.systemTemp.createTempSync('mimox-nowhere-form-');
  SharedPreferences.setMockInitialValues({'ui.lang': 'zh'});
  L10n.english = false;
  late AppState state;
  int? nodeId;
  await t.runAsync(() async {
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: _Core(),
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    if (node != null) {
      nodeId = (await state.repo.addToLibrary([node], pick: false)).single;
    }
  });
  t.view.physicalSize = const Size(600, 2000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(() async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => state.db.close());
    // This directory is the unique test-owned directory created above.
    dir.deleteSync(recursive: true);
    L10n.english = false;
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [appStateProvider.overrideWith((ref) => state)],
      child: MaterialApp(
        theme: buildMimoTheme(Brightness.dark),
        localizationsDelegates: const [MimoUiLocalizationsDelegate()],
        home: builder ? const NodeBuilderPage() : NodeFormPage(nodeId: nodeId),
      ),
    ),
  );
  // The editor loads its map and chain candidates using real SQLite futures.
  for (var i = 0; i < 100; i++) {
    await t.runAsync(() => state.repo.availableDialerTargets());
    await t.pump();
    if (builder
        ? find.text('VLESS').evaluate().isNotEmpty
        : find.byType(MimoDropdownField<String>).evaluate().isNotEmpty) {
      break;
    }
  }
  await t.pumpAndSettle();
}

PrismSwitchTile _toggle(WidgetTester t, String label) =>
    t.widget<PrismSwitchTile>(
      find.ancestor(
        of: find.text(label),
        matching: find.byType(PrismSwitchTile),
      ),
    );

MimoDropdownField<String> _choice(WidgetTester t, String label) => t
    .widgetList<MimoDropdownField<String>>(
      find.byType(MimoDropdownField<String>),
    )
    .singleWhere((w) => w.decoration.labelText == label);

Finder _builderChoice(String label) => find.descendant(
  of: find.ancestor(of: find.text(label), matching: find.byType(Column)).first,
  matching: find.byType(capsule.PopupAnchor),
);

Future<void> _openBuilderChoice(WidgetTester t, String label) async {
  final choice = _builderChoice(label);
  await Scrollable.ensureVisible(t.element(choice), alignment: .5);
  await t.pumpAndSettle();
  expect(choice.hitTestable(), findsOneWidget);
  await t.tap(choice);
  await t.pumpAndSettle();
  expect(find.byType(capsule.PopupMenu), findsOneWidget);
}

Future<void> _pickBuilderChoice(WidgetTester t, String value) async {
  final option = find.descendant(
    of: find.byType(capsule.PopupMenu),
    matching: find.text(value),
  );
  await t.ensureVisible(option);
  await t.pumpAndSettle();
  expect(option.hitTestable(), findsOneWidget);
  await t.tap(option);
  await t.pumpAndSettle();
}

Future<void> _tapBuilderToggle(WidgetTester t, String label) async {
  final target = find.text(label);
  await Scrollable.ensureVisible(t.element(target), alignment: .5);
  await t.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<Map<String, Object?>> _yaml(WidgetTester t) async {
  t
      .widget<prism.SegmentedControl<bool>>(
        find.byType(prism.SegmentedControl<bool>),
      )
      .onChanged(true);
  await t.pumpAndSettle();
  final text = t.widget<prism.TextField>(find.byType(prism.TextField));
  return tryLoadYamlMap(text.controller!.text)!;
}

void main() {
  setUp(() {
    L10n.english = false;
  });
  tearDown(() {
    L10n.english = false;
  });

  test('Nowhere schema separates carrier and target UDP and excludes unsupported controls', () {
    expect(nodeTypes, hasLength(12));
    expect(nodeTypes, containsAll(['anytls', 'tuic', 'openvpn', 'nowhere']));
    expect(
      visibleNodeFormPaths({..._node}),
      containsAll([
        'network',
        'morph',
        'grade',
        'cipher',
        'udp',
        'sni',
        'pin',
        'tcp-prelude',
        'udp-prelude',
        'handshake-timeout',
        'setup-timeout',
      ]),
    );
    expect(
      visibleNodeFormPaths({..._node}),
      isNot(
        anyOf([
          contains('tls'),
          contains('skip-cert-verify'),
          contains('client-fingerprint'),
          contains('alpn'),
          contains('reality-opts.public-key'),
          contains('ech-opts.enable'),
          contains('dialer-proxy'),
          contains('tfo'),
        ]),
      ),
    );
    expect(nodeFormChoices({..._node}, 'network'), ['tcp', 'udp']);
    expect(nodeFormChoices({..._node}, 'grade'), ['full', 'core']);
    expect(nodeFormChoices({..._node}, 'cipher'), ['chacha', 'aes']);
    final stale = <String, Object?>{
      ..._node,
      'network': 'udp',
      'morph': false,
      'udp': false,
      'sni': 'example.com',
      'tls': false,
      'dialer-proxy': 'front',
    };
    pruneInconsistentNodeFields(stale);
    expect(stale['sni'], 'example.com');
    expect(stale['network'], 'udp');
    expect(stale['morph'], false);
    expect(stale['udp'], false);
  });

  testWidgets(
    'stored omitted UDP stays off and explicit false survives carrier changes',
    (t) async {
      await _pump(t, node: {..._node});
      expect(_toggle(t, '启用 Morph').value, true);
      expect(_toggle(t, '允许 UDP').value, false);
      expect(_choice(t, '承载网络').initialValue, 'tcp');
      expect(_choice(t, 'Morph 等级').initialValue, 'full');
      expect(_choice(t, '加密方式').initialValue, 'chacha');
      _toggle(t, '启用 Morph').onChanged!(false);
      await t.pump();
      _toggle(t, '允许 UDP').onChanged!(false);
      await t.pump();
      _choice(t, '承载网络').onChanged!('udp');
      await t.pump();
      expect(_toggle(t, '启用 Morph').value, false);
      expect(_toggle(t, '允许 UDP').value, false);
      final spec = await _yaml(t);
      expect(spec['network'], 'udp');
      expect(spec['morph'], false);
      expect(spec['udp'], false);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'new schema form offers all protocols and materializes Nowhere defaults',
    (t) async {
      await _pump(t);
      final protocol = _choice(t, '协议');
      expect(protocol.items.map((item) => item.value), nodeTypes);
      protocol.onChanged!('nowhere');
      await t.pump();
      expect(_toggle(t, '启用 Morph').value, true);
      expect(_toggle(t, '允许 UDP').value, true);
      final spec = await _yaml(t);
      expect(spec['network'], 'tcp');
      expect(spec['grade'], 'full');
      expect(spec['cipher'], 'chacha');
      expect(spec['morph'], true);
      expect(spec['udp'], true);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Android builder retains twelve protocols and false toggles across carrier changes',
    (t) async {
      await _pump(t, builder: true);
      await _openBuilderChoice(t, '节点类型');
      final protocol = t.widget<capsule.PopupMenu>(
        find.byType(capsule.PopupMenu),
      );
      expect(
        protocol.items.map((item) => item.label),
        NodeProto.values.map((p) => p.label),
      );
      expect(protocol.items, hasLength(12));
      expect(find.byType(RadioListTile<String>), findsNothing);
      await _pickBuilderChoice(t, 'Nowhere');
      expect(_toggle(t, '启用 Morph').value, true);
      expect(_toggle(t, '允许 UDP').value, true);
      expect(find.text('TLS / Reality'), findsNothing);
      expect(find.text('TCP Fast Open (fast-open)'), findsNothing);
      expect(find.text('前置节点或策略组（可不填）'), findsNothing);
      await _tapBuilderToggle(t, '启用 Morph');
      await _tapBuilderToggle(t, '允许 UDP');
      await _openBuilderChoice(t, '承载网络');
      await _pickBuilderChoice(t, 'UDP');
      expect(_toggle(t, '启用 Morph').value, false);
      expect(_toggle(t, '允许 UDP').value, false);
      expect(
        find.descendant(of: _builderChoice('承载网络'), matching: find.text('UDP')),
        findsOneWidget,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
