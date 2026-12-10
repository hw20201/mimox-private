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
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/clash_profile.dart' show tryLoadYamlMap;
import 'package:mimox/domain/overrides.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/advanced_settings_page.dart';
import 'package:mimox/ui/borrow_page.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/prism_tiles.dart';
import 'package:mimox/ui/rules_page.dart';
import 'package:mimox/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Core extends CoreController {
  Completer<void>? gate;
  bool failPreview = false;
  int previewReads = 0;

  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => false;
  @override
  Future<bool> start(StartRequest request) async => false;
  @override
  Future<void> stop({String? traceId}) async {}
  @override
  Future<String?> validate(String yaml) async => null;
  @override
  Future<String?> reload(String yaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  Future<bool> isEmbedded() async {
    previewReads++;
    await gate?.future;
    if (failPreview) throw StateError('Fixture preview unavailable');
    return false;
  }
}

class _Fixture {
  const _Fixture(this.state, this.core);
  final AppState state;
  final _Core core;
}

const _localYaml = '''
unified-delay: true
tcp-concurrent: false
dns:
  enable: false
  ipv6: false
  respect-rules: true
  use-system-hosts: false
sniffer:
  enable: false
  parse-pure-ip: false
profile:
  store-selected: false
proxies:
  - {name: Local fixture, type: trojan, server: local.example.invalid, port: 443, password: test}
proxy-groups:
  - {name: Fixture proxy, type: select, proxies: [Local fixture]}
rules:
  - MATCH,Fixture proxy
''';

Finder _row(String path) => find.byKey(ValueKey('advanced-$path'));
Finder _switch(String path) =>
    find.descendant(of: _row(path), matching: find.byType(Switch));

bool _hasSwitch(String path) => _switch(path).evaluate().isNotEmpty;

Future<void> _wait(WidgetTester t, bool Function() ready) async {
  await t.pump();
  for (var i = 0; i < 1000 && !ready(); i++) {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(ready(), isTrue, reason: 'The advanced settings state did not load');
  await t.pumpAndSettle();
}

Future<void> _show(WidgetTester t, String path) async {
  await t.scrollUntilVisible(
    _row(path),
    350,
    scrollable: find.byType(Scrollable).first,
    maxScrolls: 40,
  );
  await Scrollable.ensureVisible(t.element(_row(path)), alignment: .5);
  await t.pumpAndSettle();
  expect(_row(path).hitTestable(), findsOneWidget);
}

Switch _control(WidgetTester t, String path) => t.widget<Switch>(_switch(path));

Color _track(WidgetTester t, String path) {
  final control = _control(t, path);
  return control.trackColor!.resolve({
    if (control.value) WidgetState.selected,
    if (control.onChanged == null) WidgetState.disabled,
  })!;
}

Future<_Fixture> _pump(
  WidgetTester t, {
  String? localYaml,
  Map<String, Object> preferences = const {},
  Map<String, bool> advanced = const {},
  bool mergeOverride = false,
  Completer<void>? gate,
}) async {
  final dir = Directory.systemTemp.createTempSync('mimox-advanced-ui-');
  SharedPreferences.setMockInitialValues({'ui.lang': 'zh', ...preferences});
  L10n.english = false;
  final core = _Core();
  late AppState state;
  await t.runAsync(() async {
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    if (localYaml != null) {
      final id = await state.repo.createLocalProfile(
        'Local settings',
        localYaml,
      );
      await state.repo.setActive(id);
    } else {
      await state.repo.addToLibrary([
        {
          'name': 'Library fixture',
          'type': 'trojan',
          'server': 'library.example.invalid',
          'port': 443,
          'password': 'test',
        },
      ]);
    }
    for (final entry in advanced.entries) {
      await state.settings.setAdvanced(entry.key, entry.value);
    }
    if (mergeOverride) {
      await state.repo.saveOverride(
        name: 'Force unified delay',
        kind: OverrideKind.merge,
        content: 'unified-delay: true',
      );
    }
    await state.refreshProfiles();
    await state.loadOfflineGroups();
  });
  core.gate = gate;
  t.view.physicalSize = const Size(420, 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(() async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => state.db.close());
    dir.deleteSync(recursive: true);
    L10n.english = false;
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [appStateProvider.overrideWith((ref) => state)],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildMimoTheme(Brightness.dark, space: true),
        localizationsDelegates: const [MimoUiLocalizationsDelegate()],
        home: const AdvancedSettingsPage(),
      ),
    ),
  );
  if (gate == null) {
    await _wait(t, () => _hasSwitch('unified-delay'));
  } else {
    await t.pump();
  }
  return _Fixture(state, core);
}

void main() {
  testWidgets('advanced flag taps and drags stay boolean after the third tap', (
    t,
  ) async {
    final f = await _pump(t);
    final settings = f.state.settings;
    await _show(t, 'unified-delay');
    expect(t.widget(_row('unified-delay')), isA<PrismSwitchTile>());
    expect(settings.advancedAt('unified-delay'), isNull);
    expect(_control(t, 'unified-delay').value, isFalse);

    for (final expected in [true, false, true]) {
      await t.tap(
        find.descendant(
          of: _row('unified-delay'),
          matching: find.text(tr('统一延迟')),
        ),
      );
      await _wait(t, () => settings.advancedAt('unified-delay') == expected);
      expect(_control(t, 'unified-delay').value, expected);
    }
    await t.drag(_switch('unified-delay'), const Offset(-60, 0));
    await _wait(t, () => settings.advancedAt('unified-delay') == false);
    expect(_control(t, 'unified-delay').value, isFalse);
    await t.drag(_switch('unified-delay'), const Offset(60, 0));
    await _wait(t, () => settings.advancedAt('unified-delay') == true);
    expect(_control(t, 'unified-delay').value, isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'explicit off and inherited off share the ordinary switch colour',
    (t) async {
      final f = await _pump(t, advanced: {'unified-delay': false});
      await _show(t, 'unified-delay');
      final explicitOff = _track(t, 'unified-delay');
      await _show(t, 'tcp-concurrent');
      // The inherited row's switch is built once its settings state loads;
      // wait for it instead of assuming it is already in the tree.
      await _wait(t, () => _hasSwitch('tcp-concurrent'));
      expect(f.state.settings.advancedAt('tcp-concurrent'), isNull);
      expect(_control(t, 'tcp-concurrent').value, isFalse);
      final inheritedOff = _track(t, 'tcp-concurrent');
      expect(inheritedOff, explicitOff);
      expect(inheritedOff.r, inheritedOff.g);
      expect(inheritedOff.g, inheritedOff.b);
      expect(_control(t, 'tcp-concurrent').onChanged, isNotNull);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('unset flags use generated DNS, sniffer and managed defaults', (
    t,
  ) async {
    final f = await _pump(t, preferences: {'net.ipv6': false});
    final out = await t.runAsync(() => f.state.preview());
    expect(out?.ok, isTrue);
    final config = tryLoadYamlMap(out!.gen!.yaml!)!;
    final expected = <String, bool>{
      'dns.enable': (config['dns'] as Map)['enable'] as bool,
      'dns.ipv6': (config['dns'] as Map)['ipv6'] as bool,
      'dns.respect-rules': (config['dns'] as Map)['respect-rules'] as bool,
      'sniffer.enable': (config['sniffer'] as Map)['enable'] as bool,
      'sniffer.parse-pure-ip':
          (config['sniffer'] as Map)['parse-pure-ip'] as bool,
      'profile.store-selected': true,
      'profile.store-fake-ip': true,
    };
    for (final entry in expected.entries) {
      await _show(t, entry.key);
      expect(_control(t, entry.key).value, entry.value, reason: entry.key);
      expect(f.state.settings.advancedAt(entry.key), isNull);
    }
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'local YAML supplies inherited true and false without overrides',
    (t) async {
      final f = await _pump(t, localYaml: _localYaml);
      for (final entry in {
        'unified-delay': true,
        'tcp-concurrent': false,
        'dns.enable': false,
        'dns.respect-rules': true,
        'dns.use-system-hosts': false,
        'sniffer.enable': false,
        'sniffer.parse-pure-ip': false,
        // The managed layer intentionally owns profile defaults even when the
        // original local YAML asks the kernel not to save selections.
        'profile.store-selected': true,
      }.entries) {
        await _show(t, entry.key);
        expect(_control(t, entry.key).value, entry.value, reason: entry.key);
        expect(f.state.settings.advancedAt(entry.key), isNull);
      }
      expect(
        await t.runAsync(() => f.state.repo.rawText(f.state.active!.id)),
        _localYaml,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'long press removes only that override and restores inheritance',
    (t) async {
      final f = await _pump(
        t,
        localYaml: _localYaml,
        advanced: {'unified-delay': false, 'tcp-concurrent': true},
      );
      await _show(t, 'unified-delay');
      expect(_control(t, 'unified-delay').value, isFalse);
      await t.longPress(
        find.descendant(
          of: _row('unified-delay'),
          matching: find.text(tr('统一延迟')),
        ),
      );
      await _wait(
        t,
        () =>
            f.state.settings.advancedAt('unified-delay') == null &&
            _hasSwitch('unified-delay'),
      );
      expect(_control(t, 'unified-delay').value, isTrue);
      expect(f.state.settings.advancedAt('tcp-concurrent'), isTrue);
      expect(
        await t.runAsync(() => f.state.repo.rawText(f.state.active!.id)),
        _localYaml,
      );
      await t.tap(
        find.descendant(
          of: _row('unified-delay'),
          matching: find.text(tr('统一延迟')),
        ),
      );
      await _wait(
        t,
        () => f.state.settings.advancedAt('unified-delay') == false,
      );
      expect(_control(t, 'unified-delay').value, isFalse);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'unset flag reflects a YAML override without changing its source',
    (t) async {
      final f = await _pump(t, mergeOverride: true);
      await _show(t, 'unified-delay');
      expect(f.state.settings.advancedAt('unified-delay'), isNull);
      expect(_control(t, 'unified-delay').value, isTrue);
      expect(await t.runAsync(() => f.state.repo.allOverrides()), hasLength(1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'loading and failed previews never invent an inherited off value',
    (t) async {
      final gate = Completer<void>();
      final f = await _pump(t, gate: gate, advanced: {'tcp-concurrent': true});
      await _show(t, 'unified-delay');
      expect(_switch('unified-delay'), findsNothing);
      expect(
        find.descendant(
          of: _row('unified-delay'),
          matching: find.text(tr('读取中')),
        ),
        findsOneWidget,
      );
      expect(_control(t, 'tcp-concurrent').value, isTrue);
      f.core.failPreview = true;
      gate.complete();
      await _wait(
        t,
        () => find
            .descendant(
              of: _row('unified-delay'),
              matching: find.text(tr('未读取')),
            )
            .evaluate()
            .isNotEmpty,
      );
      expect(_switch('unified-delay'), findsNothing);
      expect(
        find.descendant(
          of: _row('unified-delay'),
          matching: find.text(tr('未读取')),
        ),
        findsOneWidget,
      );
      f.core.failPreview = false;
      f.core.gate = null;
      await t.scrollUntilVisible(
        find.text(tr('重试')),
        -300,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        t.element(find.text(tr('重试'))),
        alignment: .5,
      );
      await t.pumpAndSettle();
      expect(find.text(tr('重试')).hitTestable(), findsOneWidget);
      await t.tap(find.text(tr('重试')));
      await _wait(t, () => _hasSwitch('unified-delay'));
      expect(_control(t, 'unified-delay').value, isFalse);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('traffic display updates do not rebuild the inherited config', (
    t,
  ) async {
    final f = await _pump(t);
    final reads = f.core.previewReads;
    for (var i = 0; i < 5; i++) {
      f.state.displayChanged();
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pumpAndSettle();
    expect(f.core.previewReads, reads);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'custom rules entry opens rules and the explicit library routing page',
    (t) async {
      final f = await _pump(t, localYaml: _localYaml);
      await t.tap(find.text(tr('自定义规则')));
      await _wait(
        t,
        () => find.textContaining('还没有自己的规则').evaluate().isNotEmpty,
      );
      expect(find.byType(RulesPage), findsOneWidget);
      expect(find.text(tr('我的规则')), findsOneWidget);
      expect(find.text(tr('生效规则')), findsOneWidget);
      await t.tap(find.text(tr('节点库分流')));
      for (
        var i = 0;
        i < 1000 && find.text(tr('应用内置分流')).evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(
        t.widget<BorrowPage>(find.byType(BorrowPage)).profileId,
        f.state.libraryId,
      );
      expect(f.state.active!.kind, 'local_yaml');
      expect(find.text(tr('应用内置分流')), findsOneWidget);
      expect(find.text(tr('绕过大陆')), findsNothing);
      expect(find.text(tr('精细分流（DustinWin）')), findsNothing);
      expect(find.text(tr('全局代理')), findsNothing);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
  );
}
