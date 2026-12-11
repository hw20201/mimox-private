import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/local_profile_page.dart';
import 'package:mimox/ui/capsule/popup.dart' as capsule;
import 'package:mimox/ui/import_page.dart';
import 'package:mimox/ui/profile_picker.dart';
import 'package:mimox/ui/node_form.dart';
import 'package:mimox/ui/node_page.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/prism_menu.dart';
import 'package:mimox/ui/prism_tiles.dart';
import 'package:mimox/ui/profiles_page.dart';
import 'package:mimox/ui/profile_panels.dart';
import 'package:mimox/ui/theme.dart';
import 'package:mimox/ui/widgets.dart';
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
  Future<Map<String, Object?>> call(Map<String, Object?> request) async =>
      const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  void dispose() {}
}

final _library = find.byKey(const ValueKey('profile-node-library'));
final _panel = find.byType(ProfilePanelFrame);
Finder _inLibrary(Finder finder) =>
    find.descendant(of: _library, matching: finder);
Finder _inPanel(Finder finder) => find.descendant(of: _panel, matching: finder);
Finder _row(String name) => find.ancestor(
  of: _inPanel(find.text(name)),
  matching: find.byType(PrismTile),
);

Future<void> _openLibrary(WidgetTester t, AppState state) async {
  final view = _inLibrary(find.text(tr('查看节点')));
  await t.ensureVisible(view);
  await t.tap(view);
  await _pumpInfo(t, state);
  expect(_panel, findsOneWidget);
}

Future<void> _openSource(WidgetTester t, AppState state, int id) async {
  final source = find.byKey(ValueKey('profile-source-$id'));
  final view = find.descendant(of: source, matching: find.text(tr('查看节点')));
  await t.ensureVisible(view);
  await t.tap(view);
  await _pumpInfo(t, state);
  expect(_panel, findsOneWidget);
}

Future<void> _closePanel(WidgetTester t, AppState state) async {
  await t.tap(_inPanel(find.byIcon(Icons.close_rounded)));
  await _pumpInfo(t, state);
  expect(_panel, findsNothing);
}

Future<void> _openNodeMenu(WidgetTester t, String name) async {
  await t.ensureVisible(_row(name));
  await t.tap(
    find.descendant(of: _row(name), matching: find.byType(PrismMenuButton)),
  );
  await t.pumpAndSettle();
}

class _Fixture {
  _Fixture(this.state, this.own, this.sub);
  final AppState state;
  final List<int> own;
  final List<Node> sub;
}

Future<_Fixture> _pump(
  WidgetTester t, {
  Size size = const Size(420, 1000),
  bool english = false,
  double scale = 1,
  bool empty = false,
  int extraNodes = 0,
}) async {
  final dir = Directory.systemTemp.createTempSync('mimox-library-ui-');
  SharedPreferences.setMockInitialValues({'ui.lang': english ? 'en' : 'zh'});
  L10n.english = english;
  late AppState state;
  var own = <int>[];
  var sub = <Node>[];
  await t.runAsync(() async {
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: _Core(),
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    if (!empty) {
      own = await state.repo.addToLibrary([
        {
          'name': 'Own included',
          'type': 'trojan',
          'server': 'one.example',
          'port': 443,
          'password': 'test',
        },
        {
          'name': 'Own only',
          'type': 'trojan',
          'server': 'two.example',
          'port': 443,
          'password': 'test',
        },
      ], pick: false);
      final id = await state.repo.createSubscription(
        url: 'https://sub.example/test',
        name: 'Test subscription',
      );
      await state.repo.applySubscriptionContent(
        id,
        const FetchResult(
          body: '''
proxies:
  - {name: Sub A, type: trojan, server: a.example, port: 443, password: test}
  - {name: Sub B, type: trojan, server: b.example, port: 443, password: test}
''',
        ),
      );
      sub = await state.repo.nodesOf(id);
      // The own node deliberately sits between subscription members.
      final extras = await state.repo.addToLibrary([
        for (var i = 0; i < extraNodes; i++)
          {
            'name': 'Extra $i',
            'type': 'trojan',
            'server': 'extra-$i.example',
            'port': 443,
            'password': 'test',
          },
      ], pick: false);
      await state.repo.setLibraryPicks([
        sub[0].id,
        own[0],
        sub[1].id,
        ...extras,
      ]);
      await state.repo.setActive(id);
      await state.refreshProfiles();
    }
  });
  t.view.physicalSize = size;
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
        theme: buildMimoTheme(Brightness.dark),
        localizationsDelegates: const [MimoUiLocalizationsDelegate()],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const ProfilesPage(),
      ),
    ),
  );
  // Drain the page's real SQLite reads before asking the fake clock to settle.
  await _pumpInfo(t, state);
  return _Fixture(state, own, sub);
}

Future<void> _pumpInfo(WidgetTester t, AppState state) async {
  await t.pump();
  final builders = t.widgetList<FutureBuilder>(
    find.byWidgetPredicate((w) => w is FutureBuilder),
  );
  var loaded = false;
  Future.wait([
    for (final b in builders)
      if (b.future != null) b.future!,
  ]).then((_) => loaded = true);
  for (var i = 0; i < 1000 && !loaded; i++) {
    // Yield one real event-loop turn for SQLite, then advance UI microtasks.
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(
    loaded,
    isTrue,
    reason: 'The visible node data did not finish loading',
  );
  await t.pumpAndSettle();
}

/// Yields a few real event-loop turns so background isolate work
/// (loadOfflineGroups / config generation via compute()) finishes before a
/// runAsync DB read. A read issued while a compute() isolate is still
/// starting can stall the drift query in the test environment.
Future<void> _settleBackground(WidgetTester t) async {
  for (var i = 0; i < 5; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _change(
  WidgetTester t,
  AppState state,
  Future<void> Function() trigger,
  bool Function() ready,
) async {
  await trigger();
  for (var i = 0; i < 1000 && !ready(); i++) {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(
    ready(),
    isTrue,
    reason:
        'State change did not complete: busy=${state.busy}, active=${state.active?.id}, solo=${state.active?.soloNode}, error=${state.lastError}',
  );
  await _pumpInfo(t, state);
}

void main() {
  testWidgets(
    'one library contains own nodes and picked references without changing saved membership',
    (t) async {
      final f = await _pump(t);
      expect(_library, findsOneWidget);
      for (final name in ['Own included', 'Own only', 'Sub A', 'Sub B']) {
        expect(find.text(name), findsNothing);
      }
      expect(_inLibrary(find.text(tr('添加'))), findsOneWidget);
      expect(_inLibrary(find.text(tr('挑选节点'))), findsOneWidget);
      expect(_inLibrary(find.text(tr('查看节点'))), findsOneWidget);
      expect(_inLibrary(find.byType(PrismMenuButton)), findsNothing);
      expect(_inLibrary(find.textContaining(tr('应用内置分流'))), findsOneWidget);
      expect(find.text(tr('规则来源')), findsNothing);
      await _openLibrary(t, f.state);
      for (final name in ['Own included', 'Own only', 'Sub A', 'Sub B']) {
        expect(_inPanel(find.text(name)), findsOneWidget);
        expect(_inLibrary(find.text(name)), findsNothing);
      }
      expect(_inPanel(find.text(tr('自建节点'))), findsNWidgets(2));
      expect(_inPanel(find.text(tr('订阅挑选'))), findsNWidgets(2));
      expect(_inPanel(find.text(tr('不在库中'))), findsOneWidget);
      expect(_inPanel(find.text(tr('查看节点'))), findsNothing);
      expect(_inPanel(find.text(tr('收起'))), findsNothing);
      expect(_inPanel(find.text(tr('全部自建节点'))), findsNothing);
      expect(_inPanel(find.text(tr('拖到这里加入节点库'))), findsNothing);
      await _closePanel(t, f.state);
      expect(find.text('Own only'), findsNothing);
      final picks = await t.runAsync(() => f.state.repo.libraryPickIds());
      expect(picks, [f.sub[0].id, f.own[0], f.sub[1].id]);
      expect(f.state.active?.kind, 'subscription');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('picker save updates library after popup returns', (t) async {
    final f = await _pump(t);
    final picker = _inLibrary(find.text(tr('挑选节点')));
    await t.ensureVisible(picker);
    await t.tap(picker);
    await t.pumpAndSettle();
    final subA = _inPanel(find.text('Sub A'));
    for (var i = 0; i < 100 && subA.evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump();
    }
    expect(subA, findsOneWidget);
    await t.tap(subA);
    await t.pump();
    final save = _inPanel(find.text(tr('保存（{0}）', [2])));
    expect(save, findsOneWidget);
    await t.tap(save);

    List<int> picks = const [];
    for (var i = 0; i < 100; i++) {
      await t.runAsync(() async {
        picks = await f.state.repo.libraryPickIds();
      });
      if (picks.length == 2 && !f.state.busy) break;
      await t.pump(const Duration(milliseconds: 16));
    }
    await _pumpInfo(t, f.state);
    expect(_panel, findsNothing);
    expect(picks, [f.own.first, f.sub[1].id]);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'own row selects a single node and library title restores the collection',
    (t) async {
      final f = await _pump(t);
      await _openLibrary(t, f.state);
      await t.ensureVisible(_row('Own only'));
      await _change(
        t,
        f.state,
        () => t.tap(_inPanel(find.text('Own only'))),
        () => !f.state.busy && f.state.active?.soloNode == f.own[1],
      );
      expect(_panel, findsNothing);
      expect(_inLibrary(find.text('Own only')), findsNothing);
      await _openLibrary(t, f.state);
      expect(t.widget<PrismTile>(_row('Own only')).selected, isTrue);
      await _closePanel(t, f.state);
      await t.ensureVisible(_inLibrary(find.text(tr('节点库'))));
      await _change(
        t,
        f.state,
        () => t.tap(_inLibrary(find.text(tr('节点库')))),
        () =>
            !f.state.busy &&
            f.state.active?.kind == 'library' &&
            f.state.active?.soloNode == null,
      );
      await _openLibrary(t, f.state);
      expect(t.widget<PrismTile>(_row('Own only')).selected, isFalse);
      expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
        f.sub[0].id,
        f.own[0],
        f.sub[1].id,
      ]);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('mixed library members remain freely reorderable', (t) async {
    final f = await _pump(t);
    await _openLibrary(t, f.state);
    await t.ensureVisible(_row('Sub B'));
    final from = t.getCenter(_inPanel(find.text('Sub B')));
    final to = t.getCenter(_inPanel(find.text('Sub A')));
    final revision = f.state.dataRevision;
    await _change(t, f.state, () async {
      final gesture = await t.startGesture(from);
      await t.pump(kLongPressTimeout + const Duration(milliseconds: 100));
      await gesture.moveTo(to);
      await t.pump();
      await gesture.up();
    }, () => f.state.dataRevision > revision);
    expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
      f.sub[1].id,
      f.sub[0].id,
      f.own[0],
    ]);
    expect(_inPanel(find.text('Own only')), findsOneWidget);
    expect(_inLibrary(find.text('Sub B')), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('removing own membership keeps the node visible and editable', (
    t,
  ) async {
    final f = await _pump(t);
    await _openLibrary(t, f.state);
    await _openNodeMenu(t, 'Own included');
    expect(find.text(tr('修改参数')), findsOneWidget);
    expect(find.text(tr('删除')), findsOneWidget);
    final revision = f.state.dataRevision;
    await _change(
      t,
      f.state,
      () => t.tap(find.text(tr('移出节点库'))),
      () => f.state.dataRevision > revision,
    );
    expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
      f.sub[0].id,
      f.sub[1].id,
    ]);
    expect(_panel, findsNothing);
    expect(_inLibrary(find.text('Own included')), findsNothing);
    await _openLibrary(t, f.state);
    expect(_inPanel(find.text('Own included')), findsOneWidget);
    expect(_inPanel(find.text(tr('不在库中'))), findsNWidgets(2));
    await _openNodeMenu(t, 'Own included');
    await t.tap(find.text(tr('修改参数')));
    for (
      var i = 0;
      i < 100 && find.byType(NodeFormPage).evaluate().isEmpty;
      i++
    ) {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump(const Duration(milliseconds: 32));
    }
    expect(find.byType(NodeFormPage), findsOneWidget);
    expect(_panel, findsNothing);
    expect(await t.runAsync(() => f.state.repo.node(f.own[0])), isNotNull);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'library search keeps stored membership and hides unrelated nodes',
    (t) async {
      final f = await _pump(t);
      final before = await t.runAsync(() => f.state.repo.libraryPickIds());
      final semantics = t.ensureSemantics();
      await _openLibrary(t, f.state);
      try {
        expect(
          t.getSemantics(_inPanel(find.byType(EditableText))).label,
          tr('搜索节点'),
        );
      } finally {
        semantics.dispose();
      }
      await t.enterText(_inPanel(find.byType(EditableText)), 'Own only');
      await t.pumpAndSettle();
      expect(_row('Own only'), findsOneWidget);
      expect(_row('Sub A'), findsNothing);
      expect(await t.runAsync(() => f.state.repo.libraryPickIds()), before);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'subscription drop accepts a new member once and cancellation keeps picks',
    (t) async {
      final f = await _pump(t);
      await t.runAsync(() => f.state.repo.setLibraryPicks([f.own.first]));
      await t.runAsync(() => f.state.refreshProfiles());
      await _pumpInfo(t, f.state);
      await _openSource(t, f.state, f.sub.first.ownerProfile);
      expect(_inPanel(find.text(tr('拖到这里加入节点库'))), findsOneWidget);
      Future<void> drag({required bool drop}) async {
        final gesture = await t.startGesture(
          t.getCenter(_inPanel(find.text('Sub A'))),
        );
        await t.pump(kLongPressTimeout + const Duration(milliseconds: 100));
        if (drop) {
          await gesture.moveTo(
            t.getCenter(_inPanel(find.text(tr('拖到这里加入节点库')))),
          );
          await t.pump();
        }
        await gesture.up();
      }

      await drag(drop: false);
      await _pumpInfo(t, f.state);
      expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
        f.own.first,
      ]);
      final revision = f.state.dataRevision;
      await _change(
        t,
        f.state,
        () => drag(drop: true),
        () => f.state.dataRevision > revision && !f.state.busy,
      );
      expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
        f.own.first,
        f.sub.first.id,
      ]);
      await drag(drop: true);
      await _pumpInfo(t, f.state);
      expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
        f.own.first,
        f.sub.first.id,
      ]);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('holding an unpicked own node in place never adds membership', (
    t,
  ) async {
    final f = await _pump(t);
    await _openLibrary(t, f.state);
    await t.ensureVisible(_row('Own only'));
    final gesture = await t.startGesture(
      t.getCenter(_inPanel(find.text('Own only'))),
    );
    await t.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture.up();
    await _pumpInfo(t, f.state);
    expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
      f.sub[0].id,
      f.own[0],
      f.sub[1].id,
    ]);
    expect(_inPanel(find.text(tr('不在库中'))), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'library popup keeps a long mixed collection lazy and scrollable',
    (t) async {
      final f = await _pump(t, extraNodes: 140);
      await _openLibrary(t, f.state);
      final panel = find.byType(ProfilePanelFrame);
      expect(panel, findsOneWidget);
      final rows = find.descendant(of: panel, matching: find.byType(PrismTile));
      expect(rows.evaluate().length, lessThan(40));
      expect(
        find.descendant(of: panel, matching: find.text('Own included')),
        findsOneWidget,
      );
      // The search field also owns a horizontal Scrollable. Target the
      // node viewport so the gesture actually traverses the lazy sliver list.
      final scroll = find.descendant(
        of: find.descendant(of: panel, matching: find.byType(CustomScrollView)),
        matching: find.byType(Scrollable),
      );
      expect(scroll, findsOneWidget);
      await t.scrollUntilVisible(
        find.descendant(of: panel, matching: find.text('Extra 139')),
        400,
        scrollable: scroll,
        maxScrolls: 100,
      );
      expect(
        find
            .descendant(of: panel, matching: find.text('Extra 139'))
            .hitTestable(),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'subscription nodes only appear in their popup and retain details',
    (t) async {
      final f = await _pump(t);
      expect(find.text('Sub A'), findsNothing);
      await _openSource(t, f.state, f.sub.first.ownerProfile);
      expect(_inPanel(find.text('Sub A')), findsOneWidget);
      expect(_inPanel(find.text('Sub B')), findsOneWidget);
      expect(_inPanel(find.text(tr('显示全部 {0} 个节点', [2]))), findsNothing);
      await _closePanel(t, f.state);
      expect(find.text('Sub A'), findsNothing);
      await _openSource(t, f.state, f.sub.first.ownerProfile);
      await t.tap(_inPanel(find.text('Sub A')));
      for (
        var i = 0;
        i < 100 && find.byType(NodePage).evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump(const Duration(milliseconds: 32));
      }
      expect(find.byType(NodePage), findsOneWidget);
      expect(_panel, findsNothing);
      expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
        f.sub[0].id,
        f.own[0],
        f.sub[1].id,
      ]);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'ordinary import confirms directly into library without ownership choice',
    (t) async {
      final f = await _pump(t, empty: true);
      Navigator.of(t.element(find.byType(ProfilesPage))).push(
        MaterialPageRoute<void>(
          builder: (_) => const ImportPage(
            initialText: 'trojan://synthetic@import.example:443#Imported node',
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text(tr('仅导入')), findsNothing);
      expect(find.text(tr('导入并加入节点库')), findsNothing);
      final revision = f.state.dataRevision;
      await _change(
        t,
        f.state,
        () => t.tap(find.text(tr('确认导入（{0}）', [1]))),
        () => f.state.dataRevision > revision && !f.state.busy,
      );
      expect(find.byType(ImportPage), findsNothing);
      await _settleBackground(t);
      final own = await t.runAsync(
        () => f.state.repo.nodesOf(f.state.libraryId!),
      );
      expect(own!.single.upstreamName, 'Imported node');
      expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
        own.single.id,
      ]);
      await _openLibrary(t, f.state);
      expect(_inPanel(find.text('Imported node')), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'old local source remains selectable under library with its full rules',
    (t) async {
      final f = await _pump(t);
      late int id;
      await t.runAsync(() async {
        id = await f.state.repo.createLocalProfile('Selectable local', '''
proxies:
  - {name: Local select, type: trojan, server: local.example, port: 443, password: synthetic}
proxy-groups:
  - {name: Local exit, type: select, proxies: [Local select, DIRECT]}
rules:
  - MATCH,Local exit
''');
        await f.state.refreshProfiles();
      });
      await _pumpInfo(t, f.state);
      final origin = t.element(find.byType(ProfilesPage));
      showProfilePicker(origin, showManageAction: false);
      await _pumpInfo(t, f.state);
      expect(find.text(tr('订阅与本地配置')), findsNothing);
      expect(find.text(tr('本地来源')), findsWidgets);
      await _change(
        t,
        f.state,
        () => t.tap(find.text('Selectable local')),
        () => f.state.active?.id == id && !f.state.busy,
      );
      expect(f.state.active?.kind, 'local_yaml');
      await _settleBackground(t);
      expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
        f.sub[0].id,
        f.own[0],
        f.sub[1].id,
      ]);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('local source editing is reached inside its nodes popup', (
    t,
  ) async {
    final f = await _pump(t);
    late int id;
    const yaml = '''
proxies:
  - {name: Local node, type: trojan, server: local.example, port: 443, password: test}
''';
    await t.runAsync(() async {
      id = await f.state.repo.createLocalProfile('Test local', yaml);
      await f.state.refreshProfiles();
    });
    await _pumpInfo(t, f.state);
    final source = find.byKey(ValueKey('profile-source-$id'));
    expect(
      find.descendant(of: source, matching: find.text(tr('编辑原文'))),
      findsNothing,
    );
    expect(
      source,
      findsNothing,
      reason: 'Local YAML is not a subscription card',
    );
    expect(find.text('Local node'), findsNothing);
    final picks = await t.runAsync(() => f.state.repo.libraryPickIds());
    await _openLibrary(t, f.state);
    expect(_inPanel(find.text('Local node')), findsOneWidget);
    expect(_inPanel(find.text(tr('本地来源：{0}', ['Test local']))), findsOneWidget);
    await _closePanel(t, f.state);
    expect(
      await t.runAsync(() => f.state.repo.libraryPickIds()),
      picks,
      reason: 'Viewing old local nodes does not change the active library',
    );
    await t.tap(_inLibrary(find.text(tr('本地来源'))));
    await _pumpInfo(t, f.state);
    final localSource = find.byKey(ValueKey('profile-local-source-$id'));
    expect(localSource, findsOneWidget);
    await t.tap(
      find.descendant(of: localSource, matching: find.byType(PrismMenuButton)),
    );
    await t.pumpAndSettle();
    await t.tap(
      find
          .descendant(
            of: find.byType(capsule.PopupMenu),
            matching: find.text(tr('查看节点')),
          )
          .hitTestable(),
    );
    await _pumpInfo(t, f.state);
    expect(_inPanel(find.text('Local node')), findsOneWidget);
    expect(_inPanel(find.text(tr('拖到这里加入节点库'))), findsNothing);
    await t.tap(_inPanel(find.text(tr('编辑原文'))));
    for (
      var i = 0;
      i < 100 && find.byType(LocalProfilePage).evaluate().isEmpty;
      i++
    ) {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump(const Duration(milliseconds: 32));
    }
    expect(find.byType(LocalProfilePage), findsOneWidget);
    expect(_panel, findsNothing);
    expect(await t.runAsync(() => f.state.repo.rawText(id)), yaml);
    expect(t.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), const Size(1100, 700)]) {
    testWidgets('unified node card fits English at 2x text in $size', (
      t,
    ) async {
      final f = await _pump(t, size: size, english: true, scale: 2);
      await t.scrollUntilVisible(
        _library,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await _pumpInfo(t, f.state);
      await t.ensureVisible(_inLibrary(find.text(tr('添加'))));
      await t.pumpAndSettle();
      expect(_inLibrary(find.text('Own only')), findsNothing);
      final controls = [
        _inLibrary(find.text(tr('添加'))),
        _inLibrary(find.text(tr('挑选节点'))),
        _inLibrary(find.text(tr('查看节点'))),
      ];
      final buttons = [
        for (final control in controls)
          t.getRect(
            find.ancestor(
              of: control,
              matching: find.byType(ProfilePanelButton),
            ),
          ),
      ];
      expect(buttons[0].top, closeTo(buttons[1].top, .1));
      expect(buttons[1].top, closeTo(buttons[2].top, .1));
      expect(buttons[0].right, lessThan(buttons[1].left));
      expect(buttons[1].right, lessThan(buttons[2].left));
      expect(buttons.last.right, lessThanOrEqualTo(t.getRect(_library).right));
      await _openLibrary(t, f.state);
      await t.scrollUntilVisible(
        _inPanel(find.text('Own only')),
        180,
        scrollable: find
            .descendant(
              of: find.descendant(
                of: _panel,
                matching: find.byType(CustomScrollView),
              ),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 20,
      );
      await t.pumpAndSettle();
      expect(_inPanel(find.text('Own only')).hitTestable(), findsOneWidget);
      expect(_inPanel(find.text(tr('自建节点'))), findsWidgets);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('traffic-only notifications do not rebuild the profiles page', (
    t,
  ) async {
    final f = await _pump(t);
    final before = t.widget(find.byType(PageHeader));
    // displayChanged() notifies exactly like a traffic tick: no revision bump.
    f.state.displayChanged();
    await t.pump();
    expect(identical(before, t.widget(find.byType(PageHeader))), isTrue);
    // A real data change still reaches the page.
    f.state.dataRevision++;
    f.state.displayChanged();
    await t.pump();
    expect(identical(before, t.widget(find.byType(PageHeader))), isFalse);
    await _pumpInfo(t, f.state);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'empty library keeps add and subscription pick controls together',
    (t) async {
      final f = await _pump(t, empty: true);
      expect(_inLibrary(find.text(tr('添加自建节点，或从订阅中挑选节点。'))), findsNothing);
      expect(_inLibrary(find.text(tr('添加'))), findsOneWidget);
      expect(_inLibrary(find.text(tr('挑选节点'))), findsOneWidget);
      expect(_inLibrary(find.text(tr('查看节点'))), findsOneWidget);
      expect(_inLibrary(find.byType(PrismMenuButton)), findsNothing);
      expect(_inLibrary(find.textContaining(tr('应用内置分流'))), findsOneWidget);
      expect(find.text(tr('规则来源')), findsNothing);
      await _openLibrary(t, f.state);
      expect(_inPanel(find.text(tr('添加自建节点，或从订阅中挑选节点。'))), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
