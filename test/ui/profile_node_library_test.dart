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
import 'package:mimox/data/db.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/prism_menu.dart';
import 'package:mimox/ui/prism_tiles.dart';
import 'package:mimox/ui/profiles_page.dart';
import 'package:mimox/ui/profile_panels.dart';
import 'package:mimox/ui/theme.dart';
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
Finder _inLibrary(Finder finder) =>
    find.descendant(of: _library, matching: finder);
Finder _row(String name) => find.ancestor(
  of: _inLibrary(find.text(name)),
  matching: find.byType(PrismTile),
);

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
        expect(_inLibrary(find.text(name)), findsOneWidget);
      }
      expect(_inLibrary(find.text(tr('自建节点'))), findsNWidgets(2));
      expect(find.text(tr('自建节点')), findsNWidgets(2));
      expect(_inLibrary(find.text(tr('订阅挑选'))), findsNWidgets(2));
      expect(_inLibrary(find.text(tr('不在库中'))), findsOneWidget);
      expect(_inLibrary(find.text(tr('添加'))), findsOneWidget);
      expect(_inLibrary(find.text(tr('挑选节点'))), findsOneWidget);
      final picks = await t.runAsync(() => f.state.repo.libraryPickIds());
      expect(picks, [f.sub[0].id, f.own[0], f.sub[1].id]);
      expect(f.state.active?.kind, 'subscription');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'own row selects a single node and library title restores the collection',
    (t) async {
      final f = await _pump(t);
      await t.ensureVisible(_row('Own only'));
      await _change(
        t,
        f.state,
        () => t.tap(_inLibrary(find.text('Own only'))),
        () => !f.state.busy && f.state.active?.soloNode == f.own[1],
      );
      expect(t.widget<PrismTile>(_row('Own only')).selected, isTrue);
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
    await t.ensureVisible(_row('Sub B'));
    final from = t.getCenter(_inLibrary(find.text('Sub B')));
    final to = t.getCenter(_inLibrary(find.text('Sub A')));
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
    expect(_inLibrary(find.text('Own only')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('removing own membership keeps the node visible and editable', (
    t,
  ) async {
    final f = await _pump(t);
    await t.ensureVisible(_row('Own included'));
    await t.tap(
      find.descendant(
        of: _row('Own included'),
        matching: find.byType(PrismMenuButton),
      ),
    );
    await t.pumpAndSettle();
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
    expect(_inLibrary(find.text('Own included')), findsOneWidget);
    expect(_inLibrary(find.text(tr('不在库中'))), findsNWidgets(2));
    expect(t.takeException(), isNull);
  });

  testWidgets('holding an unpicked own node in place never adds membership', (
    t,
  ) async {
    final f = await _pump(t);
    await t.ensureVisible(_row('Own only'));
    final gesture = await t.startGesture(
      t.getCenter(_inLibrary(find.text('Own only'))),
    );
    await t.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture.up();
    await _pumpInfo(t, f.state);
    expect(await t.runAsync(() => f.state.repo.libraryPickIds()), [
      f.sub[0].id,
      f.own[0],
      f.sub[1].id,
    ]);
    expect(_inLibrary(find.text(tr('不在库中'))), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'library popup keeps a long mixed collection lazy and scrollable',
    (t) async {
      final f = await _pump(t, extraNodes: 140);
      final view = _inLibrary(find.text(tr('查看节点')));
      await t.ensureVisible(view);
      await t.tap(view);
      await _pumpInfo(t, f.state);
      final panel = find.byType(ProfilePanelFrame);
      expect(panel, findsOneWidget);
      final rows = find.descendant(of: panel, matching: find.byType(PrismTile));
      expect(rows.evaluate().length, lessThan(40));
      expect(
        find.descendant(of: panel, matching: find.text('Own included')),
        findsOneWidget,
      );
      final scroll = find
          .descendant(of: panel, matching: find.byType(Scrollable))
          .first;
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
      expect(_inLibrary(find.text(tr('自建节点'))), findsNWidgets(2));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'empty library keeps add and subscription pick controls together',
    (t) async {
      await _pump(t, empty: true);
      expect(_inLibrary(find.text(tr('添加自建节点，或从订阅中挑选节点。'))), findsOneWidget);
      expect(_inLibrary(find.text(tr('添加'))), findsOneWidget);
      expect(_inLibrary(find.text(tr('挑选节点'))), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
