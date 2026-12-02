// M2-ENG-01 audit round 1, P1-02: an engine diagnosis reaches the user. A
// switch to a profile that cannot run goes through AppState into the
// dashboard's error banner: node by name, backend, stage, reason, resource,
// what to do; never the core's raw code, never a node's secrets.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/ui/dashboard_page.dart';
import 'package:mimox/ui/theme.dart';

import '../app/support/m1_fakes.dart';
import '../app/support/m2_engine_fakes.dart';

/// Secrets of the sample nodes: none may be shown.
const _secrets = ['b831381d-6324-4d53-ad4f-8cda48b30811', 'pw@'];

/// A serves; the library holds an Xray-only node, [setUp] tunes the core;
/// then the user switches to the library and the dashboard shows the result.
Future<(M1Fixture, int)> _switch(WidgetTester t, void Function(PluginCore core, int node, int port) setUp) async {
  final (f, node) = (await t.runAsync(() async {
    final f = await openM1(makeCore: PluginCore.new);
    // No live traffic or log streams: nothing of theirs is left connecting
    // when the test ends (they are not what this test is about).
    f.state.setUiBackground(true);
    final lib = await f.state.repo.libraryId();
    final [k] = await f.state.repo.addNodesToLibrary([xrayOnly(vlessKcp)]);
    final port = (await f.state.applier.xrayPorts.forNodes([k]))[k]!.port;
    await f.state.setActive(f.ids['A']!);
    await f.state.connect();
    setUp(f.core as PluginCore, k, port);
    await f.state.setActive(lib);
    return (f, k);
  }))!;
  t.view.physicalSize = const Size(1400, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  // Not disposed with the tree: the fixture owns AppState and disposes it.
  final container = ProviderContainer(overrides: [appStateProvider.overrideWith((ref) => f.state)]);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildMimoTheme(Brightness.light),
        home: const Scaffold(body: DashboardPage()),
      ),
    ),
  );
  await t.pump();
  return (f, node);
}

/// The banner's text: the whole of AppState.lastError, on screen.
String _banner(WidgetTester t, M1Fixture f) {
  final shown = find.byWidgetPredicate((w) => w is SelectableText && w.data == f.state.lastError);
  expect(shown, findsOneWidget, reason: 'the error is on the dashboard');
  final text = (t.widget(shown) as SelectableText).data!;
  expect(text, isNot(contains('[')), reason: 'no raw core code');
  for (final s in _secrets) {
    expect(text, isNot(contains(s)));
  }
  return text;
}

void main() {
  testWidgets('plugin missing: the node, why, and that only Xray runs it', (t) async {
    final (f, k) = await _switch(t, (core, _, _) => core.plugin = false);
    final text = _banner(t, f);
    expect(text, contains('节点「K-kcp」需要 Xray 插件运行，但本机没有安装'));
    expect(text, contains('后端：Xray　阶段：启动前检查'));
    expect(text, contains('建议：安装带 Xray 插件的版本：只有 Xray 能运行这个节点'));
    expect(text, contains('仍在使用原来的配置'));
    final issue = f.state.lastIssues.single;
    expect((issue.code, issue.nodeId), (EngineIssueCode.pluginMissing, k));
  });

  testWidgets('port taken: the node by name, the port, retry', (t) async {
    late int port;
    final (f, k) = await _switch(t, (core, _, p) {
      port = p;
      core.reloadErrors['?'] =
          '[local_port_unavailable 127.0.0.1:$p] xray plugin: xray inbound 127.0.0.1:$p cannot listen: in use';
    });
    final text = _banner(t, f);
    expect(text, contains('节点「K-kcp」的 Xray 本机端口 127.0.0.1:$port 无法监听'));
    expect(text, contains('后端：Xray　阶段：启动'));
    expect(text, contains('资源：127.0.0.1:$port'));
    expect(text, contains('建议：再试一次，MimoX 会换一个端口'));
    final issue = f.state.lastIssues.single;
    expect((issue.code, issue.nodeId, issue.retryable), (EngineIssueCode.localPortUnavailable, k, true));
  });

  testWidgets('Xray rejects the config as a whole: said so, the plugin output (with a UUID) not shown', (t) async {
    final (f, _) = await _switch(
      t,
      (core, _, _) => core.xrayCheck =
          '[outbound_invalid] xray plugin: outbound: xray rejected the config: '
          'failed to parse id b831381d-6324-4d53-ad4f-8cda48b30811',
    );
    final text = _banner(t, f);
    expect(text, contains('Xray 插件检查整个 Xray 配置没有通过（Xray 没有指出是哪个节点）'));
    expect(text, contains('后端：Xray　阶段：启动前检查'));
    expect(text, contains('建议：检查 Xray 节点的参数'));
    final issue = f.state.lastIssues.single;
    expect((issue.code, issue.nodeId), (EngineIssueCode.outboundInvalid, null));
  });

  testWidgets('Xray names the outbound it rejects: the node by name, not the tag or the UUID', (t) async {
    final (f, k) = await _switch(
      t,
      (core, _, _) => core.xrayCheck =
          '[outbound_invalid out-1] xray plugin: outbound: xray rejected the config: main: failed to load config '
          'files: [stdin:] > infra/conf: failed to build outbound config with tag out-1 > '
          'failed to parse id b831381d-6324-4d53-ad4f-8cda48b30811',
    );
    final text = _banner(t, f);
    expect(text, contains('节点「K-kcp」的 Xray 出站没有通过 Xray 插件的检查'));
    expect(text, contains('建议：检查这个节点的 Xray 参数'));
    expect(text, isNot(contains('out-1')));
    final issue = f.state.lastIssues.single;
    expect((issue.code, issue.nodeId), (EngineIssueCode.outboundInvalid, k));
  });

  testWidgets('port taken and the old config cannot come back: both failures shown', (t) async {
    final (f, _) = await _switch(t, (core, _, p) {
      core.reloadErrors['?'] = '[local_port_unavailable 127.0.0.1:$p] xray plugin: in use';
      core.reloadErrors['A'] = 'core refused A';
    });
    final text = _banner(t, f);
    expect(text, contains('资源：127.0.0.1:'));
    expect(text, contains('恢复原来的配置也失败：'));
    expect(text, contains('core refused A'));
    expect(f.state.lastRecovery?.restored, isFalse);
  });
}
