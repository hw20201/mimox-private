// M2-ENG-01 (data contract DATA-05; D3): backend capability, the user's
// engine choice and the reasons a backend cannot run something, from the
// real entries (ProfileRepo → generateConfig → ConfigApplier.apply → core).
// The core is a fake that keeps the Go contract (core/engine
// availability_test.go): a config with Xray nodes and no plugin gets
// "[plugin_missing] ...", only after the config itself passed. No real Xray
// runs here; TestXrayAcceptance is that check, recorded separately.
import 'dart:convert';

import 'package:drift/drift.dart' show OrderingTerm;

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/auto_engine.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/xray.dart';
import 'package:mimox/domain/clash_profile.dart' show tryLoadYamlMap;

import 'support/m1_fakes.dart';

/// [ScriptedCore] whose check knows whether the Xray plugin is installed.
class PluginCore extends ScriptedCore {
  PluginCore(super.mihomo);
  bool plugin = true;
  final checked = <String>[];

  @override
  Future<String?> validate(String configYaml) async {
    checked.add(configYaml);
    if (!plugin && configYaml.contains(xrayPluginKey)) {
      return '[plugin_missing] xray plugin: xray plugin is not installed';
    }
    return null;
  }
}

const trojanTcp = 'trojan://pw@m.example.com:443?sni=m.example.com&type=tcp#M-trojan';
const vlessXhttp =
    'vless://b831381d-6324-4d53-ad4f-8cda48b30811@x.example.com:443?encryption=none&security=tls&sni=x.example.com&type=xhttp&path=%2Fx&mode=auto#X-xhttp';
const vlessKcp = 'vless://b831381d-6324-4d53-ad4f-8cda48b30811@k.example.com:2053?encryption=none&type=kcp#K-kcp';
const realityTcp =
    'vless://b831381d-6324-4d53-ad4f-8cda48b30811@r.example.com:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=6ba85179e30d4fc2&type=tcp#R-reality';

/// A node both engines can run, as an import stores it.
NodeInput dual(String link, {String engine = engineAuto}) =>
    NodeInput(parseShareLink(link), xray: xrayOutboundFromLink(link), engine: engine);

/// A node only Xray runs (mihomo has no mKCP): no mihomo spec.
NodeInput xrayOnly(String link, {String engine = engineAuto}) {
  final out = xrayOutboundFromLink(link);
  return NodeInput(
    xraySummary(out, name: 'K-kcp'),
    xray: out,
    xrayOnly: true,
    engine: engine,
  );
}

/// A node only mihomo runs (MimoX never puts socks5 on Xray).
NodeInput mihomoOnly() => NodeInput({'name': 'M-socks', 'type': 'socks5', 'server': 's.example.com', 'port': 1080});

Map<String, Object?> configOf(String yaml) => Map<String, Object?>.from(tryLoadYamlMap(yaml)!);

List<String> proxyNames(String yaml) => [for (final p in (configOf(yaml)['proxies'] as List)) '${(p as Map)['name']}'];

Map<String, Object?> proxyNamed(String yaml, String name) =>
    Map<String, Object?>.from((configOf(yaml)['proxies'] as List).cast<Map>().singleWhere((p) => p['name'] == name));

/// Everything in the catalog a failed attempt must leave as it was.
Future<String> catalogSnapshot(AppDb db) async => jsonEncode({
  'nodes': [
    for (final n in await (db.select(db.nodes)..orderBy([(n) => OrderingTerm.asc(n.id)])).get())
      [n.id, n.engine, n.mihomoSpec, n.xrayOutbound, n.userPatch, n.sortOrder],
  ],
  'selections': [for (final s in await db.select(db.selections).get()) s.toJson()],
  'picks': [for (final p in await db.select(db.libraryPicks).get()) p.toJson()],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late M1Fixture f;
  late PluginCore core;
  late ProfileRepo repo;
  late ConfigApplier applier;
  late int lib;

  /// A serving: the old config a failed attempt must leave running.
  Future<void> serveA() async {
    await f.state.setActive(f.ids['A']!);
    await f.state.connect();
    expect(f.state.running, isTrue);
    expect(tagOf(core.loaded!), 'A');
    core.targets.clear();
    core.checked.clear();
  }

  Future<List<int>> library(List<NodeInput> nodes) => repo.addNodesToLibrary(nodes);

  setUp(() async {
    f = await openM1(makeCore: PluginCore.new);
    core = f.core as PluginCore;
    repo = f.state.repo;
    applier = f.state.applier;
    lib = await repo.libraryId();
  });

  group('DATA-05: which engine runs a node', () {
    test('a mihomo native node runs on mihomo, an Xray-only node on the plugin', () async {
      final [m, k] = await library([mihomoOnly(), xrayOnly(vlessKcp)]);
      await serveA();
      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isTrue, reason: '${out.error}');
      final yaml = core.loaded!;
      expect(proxyNamed(yaml, 'M-socks')['type'], 'socks5');
      expect(proxyNamed(yaml, 'K-kcp')['type'], 'socks5', reason: 'mihomo reaches the plugin through socks');
      expect(proxyNamed(yaml, 'K-kcp')['server'], '127.0.0.1');
      final plugin = configOf(yaml)[xrayPluginKey] as Map;
      expect((plugin['outbounds'] as List).single['protocol'], 'vless');
      expect(engineRun((await repo.node(m))!), isA<OnMihomo>());
      expect(engineRun((await repo.node(k))!), isA<OnXray>());
    });

    test('auto, both engines able: Xray for its own transport (XHTTP), mihomo otherwise', () async {
      final [x, r] = await library([dual(vlessXhttp), dual(realityTcp)]);
      expect(engineRun((await repo.node(x))!), isA<OnXray>());
      expect(engineRun((await repo.node(r))!), isA<OnMihomo>());
      await serveA();
      expect((await applier.apply(lib, managed: f.state.settings.managed)).ok, isTrue);
      expect(proxyNamed(core.loaded!, 'X-xhttp')['server'], '127.0.0.1');
      expect(proxyNamed(core.loaded!, 'R-reality')['type'], 'vless');
    });

    test('locked to Xray, edited into what Xray cannot run: refused by field, never run on mihomo', () async {
      final sub = await repo.createSubscription(url: 'https://sub.example.com/s', name: 'S');
      await repo.applySubscriptionContent(sub, FetchResult(body: base64.encode(utf8.encode('$realityTcp\n'))));
      final node = (await repo.nodesOf(sub)).single;
      await repo.setEngine(node.id, 'xray');
      await repo.saveNodeSpec(node.id, {...repo.effectiveSpec(node), 'dialer-proxy': 'DIRECT'});
      final edited = (await repo.node(node.id))!;
      expect(edited.xrayOutbound, node.xrayOutbound, reason: 'the stored outbound stays');

      final run = engineRun(edited);
      expect(run, isA<EngineBlocked>());
      final issue = (run as EngineBlocked).issue;
      expect(issue.backend, Backend.xray);
      expect(issue.code, EngineIssueCode.engineUnsupported);
      expect(issue.stage, EngineStage.static);
      expect(issue.nodeId, node.id);
      expect(issue.field, 'dialer-proxy');
      expect(issue.describe('R'), contains('dialer-proxy'));

      await serveA();
      final before = await catalogSnapshot(f.state.db);
      final out = await applier.apply(sub, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      expect(out.layer, isNot('应用'), reason: 'refused before the core is touched');
      expect(out.issues.single.field, 'dialer-proxy');
      expect(core.targets, isEmpty, reason: 'nothing reloaded: A keeps serving');
      expect(tagOf(core.loaded!), 'A');
      expect(await catalogSnapshot(f.state.db), before);
      expect((await repo.node(node.id))!.engine, 'xray', reason: 'the choice stays the user\'s');
    });

    test('locked to mihomo, a node only Xray runs: refused, never moved to the plugin', () async {
      final [k] = await library([xrayOnly(vlessKcp, engine: 'mihomo')]);
      final run = engineRun((await repo.node(k))!);
      expect(run, isA<EngineBlocked>());
      expect((run as EngineBlocked).issue.backend, Backend.mihomo);
      expect(run.issue.code, EngineIssueCode.engineUnsupported);

      await serveA();
      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      expect(out.issues.single.nodeId, k);
      expect(core.checked, isEmpty, reason: 'refused before the core check');
      expect(tagOf(core.loaded!), 'A');
    });

    test('the single-peer WireGuard prototype never takes a node; WireGuard stays on mihomo', () async {
      expect(Backend.wireguardSinglePeer.experimental, isTrue);
      expect(
        [
          for (final b in Backend.values)
            if (!b.experimental) b,
        ],
        [Backend.mihomo, Backend.xray],
      );
      expect(Backend.xray.routes, isFalse, reason: 'the plugin runs outbounds only');
      final [w] = await library([
        NodeInput({
          'name': 'W-wg',
          'type': 'wireguard',
          'server': 'w.example.com',
          'port': 51820,
          'ip': '10.0.0.2',
          'private-key': 'eCtXsJZ27+4PbhDkHnB923tkUn2Gj59wZw5wFA75MnU=',
          'public-key': 'Cr8hWlKvtDt7nrvf+f0brNQQzabAqrjfBvas9pmowjo=',
        }),
      ]);
      expect(engineRun((await repo.node(w))!), isA<OnMihomo>());
      await serveA();
      expect((await applier.apply(lib, managed: f.state.settings.managed)).ok, isTrue);
      expect(proxyNamed(core.loaded!, 'W-wg')['type'], 'wireguard', reason: 'mihomo\'s own WireGuard');
    });
  });

  group('DATA-05: the Xray plugin is missing', () {
    test('a config without Xray nodes is not affected', () async {
      await library([mihomoOnly()]);
      core.plugin = false;
      await serveA();
      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isTrue, reason: '${out.error}');
      expect(applier.xrayPluginMissing, isFalse, reason: 'nothing asked for it');
    });

    test('an Xray-only node fails the preflight by name; A keeps serving; the catalog is unchanged', () async {
      final [_, k] = await library([mihomoOnly(), xrayOnly(vlessKcp)]);
      await repo.saveSelection(lib, 'Proxy', NodeRef(k), fixed: true);
      core.plugin = false;
      await serveA();
      final before = await catalogSnapshot(f.state.db);

      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      final issue = out.issues.single;
      expect(issue.code, EngineIssueCode.pluginMissing);
      expect(issue.stage, EngineStage.preflight);
      expect(issue.nodeId, k);
      expect(out.error, contains('K-kcp'));
      expect(applier.xrayPluginMissing, isTrue);
      expect(core.targets, isEmpty, reason: 'never started, never reloaded');
      expect(tagOf(core.loaded!), 'A');
      expect(await catalogSnapshot(f.state.db), before);
      // Not quietly a direct connection, nor a mihomo node, anywhere.
      for (final yaml in core.checked) {
        expect(configOf(yaml)[xrayPluginKey], isNotNull, reason: 'the only config checked still asks for Xray');
      }
    });

    test('auto engine, mihomo able: runs on mihomo; the auto engine stops moving nodes to Xray', () async {
      final [x] = await library([dual(vlessXhttp)]);
      core.plugin = false;
      await serveA();
      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isTrue, reason: '${out.error}');
      expect(configOf(core.loaded!)[xrayPluginKey], isNull);
      expect(proxyNamed(core.loaded!, 'X-xhttp')['type'], 'vless', reason: 'mihomo runs it');
      expect((await repo.node(x))!.engine, engineAuto, reason: 'the preference is not rewritten');
      expect(applier.xrayPluginMissing, isTrue);
    });

    test('locked to Xray: refused, not moved to mihomo', () async {
      final [x] = await library([dual(vlessXhttp, engine: 'xray')]);
      core.plugin = false;
      await serveA();
      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      expect(out.issues.single.code, EngineIssueCode.pluginMissing);
      expect(out.issues.single.nodeId, x);
      expect(tagOf(core.loaded!), 'A');
    });
  });

  group('DATA-05: the plugin cannot listen on its port', () {
    Future<(int, int)> xrayNodeWithPort() async {
      final [k] = await library([xrayOnly(vlessKcp)]);
      final port = (await applier.xrayPorts.forNodes([k]))[k]!.port;
      // The library's config has no A/B tag: the fake keys its errors by '?'.
      core.reloadErrors['?'] =
          '[local_port_unavailable 127.0.0.1:$port] xray plugin: xray inbound 127.0.0.1:$port cannot listen: in use';
      return (k, port);
    }

    test('the port and its node are named; A is restored and serves', () async {
      final (k, port) = await xrayNodeWithPort();
      await serveA();
      final before = await catalogSnapshot(f.state.db);
      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      final issue = out.issues.single;
      expect(issue.code, EngineIssueCode.localPortUnavailable);
      expect(issue.stage, EngineStage.start);
      expect(issue.resource, '127.0.0.1:$port');
      expect(issue.nodeId, k);
      expect(issue.retryable, isTrue);
      expect(out.recovery!.restored, isTrue);
      expect(tagOf(core.loaded!), 'A');
      expect(applier.serving?.profileId, f.ids['A']);
      expect(await catalogSnapshot(f.state.db), before);
      expect(applier.xrayPorts.nodeAt(port), isNull, reason: 'a new port next time');
    });

    test('the restore fails too: both failures are visible, nothing claims A serves', () async {
      await xrayNodeWithPort();
      await serveA();
      core.reloadErrors['A'] = 'restore failed: core refused A';
      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      expect(out.issues.single.code, EngineIssueCode.localPortUnavailable);
      expect(out.error, startsWith('[local_port_unavailable '));
      expect(out.recovery!.restored, isFalse);
      expect(out.recovery!.error, contains('core refused A'));
      expect(applier.serving, isNull);
    });
  });

  group('DATA-05: the auto engine', () {
    test('needs the plugin: with it missing no node is moved to Xray', () async {
      final [r] = await library([dual(realityTcp)]);
      final byName = {'R-reality': (await repo.node(r))!};
      expect(xrayRetryCandidates(['R-reality'], byName, {}).keys, ['R-reality']);
      expect(xrayRetryCandidates(['R-reality'], byName, {}, xrayPluginMissing: true), isEmpty);
    });

    test('a failed rollback is reported with the failure, never dropped', () async {
      final [r] = await library([dual(realityTcp)]);
      final cands = {'R-reality': (await repo.node(r))!};
      Object? thrown;
      try {
        await tryOnXray(
          cands,
          setEngine: repo.setEngine,
          reapply: () async => throw StateError('core gone'),
          delay: (_) async => null,
        );
      } catch (e) {
        thrown = e;
      }
      expect(thrown, isA<AutoEngineRollbackError>());
      final err = thrown as AutoEngineRollbackError;
      expect('${err.cause}', contains('core gone'));
      expect(err.rollback.single, isA<StateError>());
      expect((await repo.node(r))!.engine, engineAuto, reason: 'the node is back on the auto engine');
    });
  });

  group('DATA-05: reasons', () {
    test('every code says what failed and what to do, with no placeholder left', () {
      for (final code in EngineIssueCode.values) {
        for (final backend in [Backend.mihomo, Backend.xray]) {
          for (final field in [null, 'dialer-proxy']) {
            final i = EngineIssue(
              backend: backend,
              stage: EngineStage.static,
              code: code,
              nodeId: 3,
              resource: '127.0.0.1:1',
              field: field,
            );
            for (final text in [i.describe('N'), i.describe(), i.action]) {
              expect(text, isNot(contains('{')), reason: '$i');
              expect(text.trim(), isNotEmpty);
            }
          }
        }
      }
    });

    test('the core\'s code is read from its prefix only', () {
      expect(CoreFailure.parse('[plugin_missing] xray plugin: not installed')?.code, EngineIssueCode.pluginMissing);
      final port = CoreFailure.parse('[local_port_unavailable 127.0.0.1:2] x')!;
      expect((port.code, port.resource), (EngineIssueCode.localPortUnavailable, '127.0.0.1:2'));
      expect(CoreFailure.parse('mihomo: [plugin_missing] quoted'), isNull);
      expect(CoreFailure.parse('[no_such_code] x'), isNull);
      expect(CoreFailure.parse(null), isNull);
    });

    test('a new node keeps the engine the user chose when its parameters stop fitting it', () {
      final d = NodeDraft()
        ..proto = NodeProto.vmess
        ..server = 'v.example.com'
        ..port = 443
        ..uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811'
        ..sec = NodeSec.tls
        ..normalize();
      expect(d.problemFor('mihomo'), isNull);
      expect(d.engineToSave('mihomo'), 'auto', reason: 'the recommended engine stays automatic');
      expect(d.engineToSave('xray'), 'xray', reason: 'another choice is the user\'s lock');

      d
        ..net = NodeNet
            .xhttp // mihomo's VMess has no XHTTP
        ..normalize();
      expect(d.blockerFor('mihomo'), isNotNull);
      expect(d.problemFor('mihomo'), d.mihomoBlocker, reason: 'not saved as automatic, not switched');
      expect(d.problemFor('xray'), isNull);
      expect(d.problemFor(null), isNull, reason: 'no choice: MimoX picks Xray');
      expect(d.engineToSave(null), 'auto');
    });
  });
}
