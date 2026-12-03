// M2-ENG-01 audit round 1, P1-03: the node page shows where a node runs
// (engineRun: mihomo, Xray, or not at all and why) apart from the engine the
// user chose, and a choice that cannot run can always be changed. Opening
// the page never changes the stored choice.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/engine_policy.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/ui/node_page.dart';
import 'package:mimox/ui/theme.dart';

import '../app/support/m1_fakes.dart';
import '../app/support/m2_engine_fakes.dart';

/// Opens the page of the node [make] stores (the core is not started), with
/// what the core said about the Xray plugin ([plugin]; null: not asked yet).
Future<(M1Fixture, int)> _open(
  WidgetTester t,
  Future<int> Function(ProfileRepo repo) make, {
  bool? plugin = true,
}) async {
  final (f, id) = (await t.runAsync(() async {
    final f = await openM1(makeCore: PluginCore.new);
    f.state.applier.xrayPluginFound = plugin;
    return (f, await make(f.state.repo));
  }))!;
  t.view.physicalSize = const Size(900, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final container = ProviderContainer(overrides: [appStateProvider.overrideWith((ref) => f.state)]);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildMimoTheme(Brightness.light),
        home: NodePage(nodeId: id),
      ),
    ),
  );
  await _settle(t);
  return (f, id);
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await t.pump();
}

Finder _segment(String label) => find.descendant(of: find.byType(SegmentedButton<String>), matching: find.text(label));

Future<String> _engine(WidgetTester t, M1Fixture f, int id) async =>
    (await t.runAsync(() => f.state.repo.node(id)))!.engine;

Future<void> _choose(WidgetTester t, String label) async {
  await t.ensureVisible(_segment(label));
  await t.tap(_segment(label));
  await _settle(t);
  await _settle(t);
}

void main() {
  testWidgets('locked to Xray, then edited into what Xray cannot run: not shown as mihomo; mihomo offered', (t) async {
    final (f, id) = await _open(t, (repo) async {
      final sub = await repo.createSubscription(url: 'https://sub.example.com/s', name: 'S');
      await repo.applySubscriptionContent(sub, FetchResult(body: base64.encode(utf8.encode('$realityTcp\n'))));
      final n = (await repo.nodesOf(sub)).single;
      await repo.setEngine(n.id, 'xray');
      await repo.saveNodeSpec(n.id, {...repo.effectiveSpec(n), 'dialer-proxy': 'DIRECT'});
      return n.id;
    });
    expect(find.text('现在不能运行'), findsOneWidget);
    expect(find.textContaining('当前由'), findsNothing, reason: 'no engine claimed to run it');
    expect(find.textContaining('Xray 不能运行它当前的参数（dialer-proxy）'), findsOneWidget);
    expect(find.textContaining('建议：把节点改为 mihomo 或自动运行'), findsOneWidget);
    expect(await _engine(t, f, id), 'xray', reason: 'opening the page changes nothing');

    await _choose(t, 'mihomo');
    expect(await _engine(t, f, id), 'mihomo');
    expect(find.text('当前由 mihomo 运行'), findsOneWidget);
  });

  testWidgets('locked to Xray without an Xray outbound: the choice stays visible and can be taken back', (t) async {
    final (f, id) = await _open(t, (repo) async {
      final [id] = await repo.addNodesToLibrary([mihomoOnly()]);
      await repo.setEngine(id, 'xray');
      return id;
    });
    expect(find.text('现在不能运行'), findsOneWidget);
    expect(find.textContaining('没有可用的 Xray 出站'), findsOneWidget);
    expect(_segment('自动'), findsOneWidget);
    expect(await _engine(t, f, id), 'xray');

    await _choose(t, '自动');
    expect(await _engine(t, f, id), engineAuto);
    expect(find.text('现在不能运行'), findsNothing);
  });

  testWidgets('an Xray-only node locked to mihomo: not shown as running on Xray; Xray and auto offered', (t) async {
    final (f, id) = await _open(
      t,
      (repo) async => (await repo.addNodesToLibrary([xrayOnly(vlessKcp, engine: 'mihomo')])).single,
    );
    expect(find.text('现在不能运行'), findsOneWidget);
    expect(find.text('当前由 Xray 运行'), findsNothing);
    expect(find.textContaining('建议：把节点改为 Xray 或自动运行'), findsOneWidget);
    expect(await _engine(t, f, id), 'mihomo');

    await _choose(t, 'Xray');
    expect(await _engine(t, f, id), 'xray');
    expect(find.text('当前由 Xray 运行'), findsOneWidget);
  });

  testWidgets('an Xray-only node with the plugin missing: cannot run, only the plugin helps', (t) async {
    final (f, id) = await _open(t, (repo) async => (await repo.addNodesToLibrary([xrayOnly(vlessKcp)])).single);
    expect(find.text('当前由 Xray 运行'), findsOneWidget);

    f.state.applier.xrayPluginFound = false;
    f.state.notifyListeners();
    await _settle(t);
    expect(find.text('现在不能运行'), findsOneWidget);
    expect(find.textContaining('建议：安装带 Xray 插件的版本：只有 Xray 能运行这个节点'), findsOneWidget);
    expect(await _engine(t, f, id), engineAuto);
  });

  group('audit round 2, P2-02: auto:xray is explained by where it runs', () {
    Future<int> autoXray(ProfileRepo repo, NodeInput node) async {
      final [id] = await repo.addNodesToLibrary([node]);
      await repo.setEngine(id, engineAutoXray);
      return id;
    }

    testWidgets('the plugin is there: on Xray, and why', (t) async {
      final (f, id) = await _open(t, (repo) => autoXray(repo, dual(realityTcp)));
      expect(find.text('当前由 Xray 运行'), findsOneWidget);
      expect(find.text('自动：mihomo 连不上这个节点，Xray 可以，所以改由 Xray 运行。'), findsOneWidget);
      expect(find.textContaining('mihomo 运行'), findsNothing);
      expect(await _engine(t, f, id), engineAutoXray);
    });

    testWidgets('the plugin is missing and mihomo can run it: on mihomo, said so, the choice kept', (t) async {
      final (f, id) = await _open(t, (repo) => autoXray(repo, dual(realityTcp)), plugin: false);
      expect(find.text('当前由 mihomo 运行'), findsOneWidget);
      expect(find.text('自动：之前因为 mihomo 连不上改由 Xray 运行；本机现在没有 Xray 插件，暂时由 mihomo 运行。'), findsOneWidget);
      expect(find.textContaining('改由 Xray 运行。'), findsNothing, reason: 'never said to run on Xray');
      expect(find.text('当前由 Xray 运行'), findsNothing);
      expect(await _engine(t, f, id), engineAutoXray, reason: 'nothing changes the stored choice');
    });

    testWidgets('the plugin is missing and only Xray could run it: cannot run, why and what to do', (t) async {
      final (f, id) = await _open(t, (repo) => autoXray(repo, xrayOnly(vlessKcp)), plugin: false);
      expect(find.text('现在不能运行'), findsOneWidget);
      expect(find.textContaining('当前由'), findsNothing);
      expect(find.textContaining('节点「K-kcp」需要 Xray 插件运行，但本机没有安装'), findsOneWidget);
      expect(find.textContaining('建议：安装带 Xray 插件的版本：只有 Xray 能运行这个节点'), findsOneWidget);
      expect(find.textContaining('自动：'), findsNothing, reason: 'no explanation of an engine that does not run it');
      expect(await _engine(t, f, id), engineAutoXray);
    });

    testWidgets('the plugin not checked yet: meant for Xray, not claimed to run there', (t) async {
      final (f, id) = await _open(t, (repo) => autoXray(repo, dual(realityTcp)), plugin: null);
      expect(find.text('计划由 Xray 运行'), findsOneWidget);
      expect(find.text('还没有确认本机有 Xray 插件：连接或应用配置时会检查'), findsOneWidget);
      expect(find.textContaining('当前由'), findsNothing);
      expect(await _engine(t, f, id), engineAutoXray);
    });
  });
}
