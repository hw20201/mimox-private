// M2-ENG-01 (data contract DATA-05; D3): backend capability, the user's
// engine choice and the reasons a backend cannot run something, from the
// real entries (ProfileRepo → generateConfig → ConfigApplier.apply → core).
// The core is a fake that keeps the Go contract (core/engine
// availability_test.go): a config with Xray nodes and no plugin gets
// "[plugin_missing] ...", only after the config itself passed. No real Xray
// runs here; TestXrayAcceptance is that check, recorded separately.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/auto_engine.dart';
import 'package:mimox/app/dns_guard.dart' show DnsAdvisory, DnsProbeResult;
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/app/runtime_facts.dart' show DeployPhase, Deployment;
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart' show Node;
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/engine_policy.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/domain/engine_issue_presenter.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/overrides.dart' show OverrideKind;
import 'package:mimox/domain/xray.dart' show xrayOutboundFromLink, xraySummary;

import 'support/m1_fakes.dart';
import 'support/m2_engine_fakes.dart';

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

    test('a WireGuard node stays on mihomo', () async {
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

  group('audit P1-04: a refresh never overrides the user\'s engine', () {
    // The same server and name: first both engines can run it (REALITY
    // over TCP), then the subscription moves it to mKCP, which only Xray runs.
    const before = realityTcp;
    final after = 'vless://b831381d-6324-4d53-ad4f-8cda48b30811@r.example.com:443?encryption=none&type=kcp#R-reality';
    String body(String link) => base64.encode(utf8.encode('$link\n'));

    Future<(int, int)> subscribed(String engine) async {
      final sub = await repo.createSubscription(url: 'https://sub.example.com/s', name: 'S');
      await repo.applySubscriptionContent(sub, FetchResult(body: body(before)));
      final n = (await repo.nodesOf(sub)).single;
      await repo.setEngine(n.id, engine);
      await repo.saveNodeSpec(n.id, {...repo.effectiveSpec(n), 'udp': false});
      return (sub, n.id);
    }

    for (final (chosen, kept) in [
      ('mihomo', 'mihomo'),
      ('xray', 'xray'),
      (engineAuto, engineAutoXray),
      (engineAutoXray, engineAutoXray),
    ]) {
      test('$chosen before an Xray-only refresh: $kept after', () async {
        final (sub, id) = await subscribed(chosen);
        final patch = (await repo.node(id))!.userPatch;
        expect(patch, isNotNull);

        await repo.applySubscriptionContent(sub, FetchResult(body: body(after)));
        final n = (await repo.nodesOf(sub)).single;
        expect(n.id, id, reason: 'the same node');
        expect(n.engine, kept);
        expect(n.userPatch, patch);
        expect(n.mihomoSpec, isNull, reason: 'mihomo cannot run mKCP');
        expect(jsonDecode(n.xrayOutbound!)['streamSettings']['network'], 'kcp');
        final run = engineRun(n);
        if (chosen == 'mihomo') {
          expect((run as EngineBlocked).issue.backend, Backend.mihomo, reason: 'refused, not moved');
          expect(run.issue.action, contains('Xray'));
        } else {
          expect(run, isA<OnXray>());
        }
      });
    }

    test('a refresh the core rejects leaves every row as it was', () async {
      final (sub, _) = await subscribed('mihomo');
      final snapshot = await catalogSnapshot(f.state.db);
      core.xrayCheck = '[outbound_invalid] xray plugin: outbound: rejected';
      await expectLater(
        repo.applySubscriptionContent(sub, FetchResult(body: body(after))),
        throwsA(isA<ProfileRejected>()),
      );
      expect(await catalogSnapshot(f.state.db), snapshot);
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

    test('a script override runs once: the plugin is asked about before it', () async {
      final [x] = await library([dual(vlessXhttp)]);
      final script = await repo.saveOverride(
        name: 'count',
        kind: OverrideKind.script,
        content: 'function main(c){return c}',
      );
      core.plugin = false;
      await serveA();
      final runs = core.scriptRuns;

      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isTrue, reason: '${out.error}');
      expect(core.scriptRuns - runs, 1, reason: 'one apply, one real script run');
      expect(out.scriptLogs[script], ['run ${core.scriptRuns}'], reason: 'its log once');
      expect(core.checked.first, xrayPluginProbe, reason: 'asked before the build');
      final deployed = configOf(core.loaded!);
      expect(deployed['rules'], contains('DOMAIN,script.example.com,DIRECT'));
      expect(deployed[xrayPluginKey], isNull);
      expect(proxyNamed(core.loaded!, 'X-xhttp')['type'], 'vless', reason: 'the auto engine fell back to mihomo');
      expect((await repo.node(x))!.engine, engineAuto);
      final shadow = (await applier.shadowSettled)!;
      expect(shadow.scriptsRecorded, 1);
      expect(shadow.agrees, isTrue, reason: '$shadow');
      expect(core.scriptRuns - runs, 1, reason: 'the shadow replayed, it did not run the script');

      // Asked once: the next apply does not ask again, nor run the script twice.
      core.checked.clear();
      expect((await applier.apply(lib, managed: f.state.settings.managed)).ok, isTrue);
      expect(core.checked, isNot(contains(xrayPluginProbe)));
      expect(core.scriptRuns - runs, 2);
    });

    test('the probe is the one the core keeps passing (core/engine TestPluginProbe)', () {
      final go = File('core/engine/availability_test.go').readAsStringSync();
      expect(go, contains('const pluginProbe = ${jsonEncode(xrayPluginProbe)}'));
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

  group('M2-5: Xray plugin version handshake', () {
    test('incompatible plugin: Xray-only node refused with version hint, A keeps serving', () async {
      final [k] = await library([xrayOnly(vlessKcp)]);
      await serveA();
      core.pluginProbeAnswer =
          '[plugin_incompatible 1.8.24] xray plugin: xray plugin version is incompatible: found 1.8.24, requires >=25.1.1 <27.0.0';

      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      expect(applier.xrayPluginStatus, XrayPluginStatus.incompatible);
      expect(applier.xrayPluginVersion, '1.8.24');
      expect(applier.xrayPluginMissing, isTrue);
      final issue = out.issues.single;
      expect(issue.code, EngineIssueCode.pluginIncompatible);
      expect(issue.resource, '1.8.24');
      expect(issue.nodeId, k);
      expect(issue.describe('K-kcp'), allOf(contains('K-kcp'), contains('1.8.24'), contains('不兼容')));
      expect(issue.action, contains('更新带兼容 Xray 插件的版本'));
      expect(tagOf(core.loaded!), 'A', reason: 'A keeps serving when candidate is refused');
    });

    test('incompatible plugin: auto dual-engine node falls back to mihomo with version warning', () async {
      final [x] = await library([dual(vlessXhttp)]);
      await serveA();
      core.pluginProbeAnswer =
          '[plugin_incompatible 1.8.24] xray plugin: xray plugin version is incompatible: found 1.8.24, requires >=25.1.1 <27.0.0';

      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isTrue, reason: '${out.error}');
      expect(applier.serving!.xrayNodeIds, isNot(contains(x)), reason: 'auto XHTTP falls back to mihomo');
      expect(out.warnings, anyElement(allOf(contains('1.8.24'), contains('不兼容'))));
    });

    test('unknown plugin version: runs Xray in compatibility path with version warning and keeps config preflight',
        () async {
      final [k] = await library([xrayOnly(vlessKcp)]);
      await serveA();
      core.pluginProbeAnswer = '[plugin_version_unknown] xray plugin: xray plugin version could not be determined';

      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isTrue, reason: 'legacy/unversioned plugin keeps compatibility path: ${out.error}');
      expect(applier.xrayPluginStatus, XrayPluginStatus.unknown);
      expect(applier.xrayPluginMissing, isFalse);
      expect(applier.serving!.xrayNodeIds, contains(k));
      expect(out.warnings, anyElement(allOf(contains('无法识别 Xray 插件版本'), contains('兼容模式'))));
      expect(core.checked.length, greaterThanOrEqualTo(2),
          reason: 'plugin probe ran AND real config preflight still ran');
    });

    test('P1-2: valid subscription updates despite incompatible local plugin; structural errors rejected; deploy still refuses',
        () async {
      const incompatErr =
          '[plugin_incompatible 1.8.24] xray plugin: xray plugin version is incompatible: found 1.8.24, requires >=25.1.1 <27.0.0';
      core.pluginProbeAnswer = incompatErr;
      core.xrayCheck = incompatErr;
      await serveA();

      final sub = await repo.createSubscription(url: 'https://sub.example.com/incompat', name: 'S-incompat');
      // 1. Valid subscription with Xray nodes updates cleanly even when local plugin is incompatible.
      final validBody = base64.encode(utf8.encode('$vlessKcp\n$vlessXhttp\n'));
      await repo.applySubscriptionContent(sub, FetchResult(body: validBody));
      final nodes = await repo.nodesOf(sub);
      expect(nodes, hasLength(2));

      // 2. Structural error in subscription content is STILL rejected despite incompatible local plugin.
      core.xrayCheck = 'mihomo parse error: invalid proxy config';
      await expectLater(
        () => repo.applySubscriptionContent(sub, FetchResult(body: validBody)),
        throwsA(isA<ProfileRejected>()),
      );

      // 3. Deploying the updated subscription still refuses Xray-only nodes due to incompatible plugin.
      core.xrayCheck = incompatErr;
      final out = await applier.apply(sub, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      expect(out.issues, anyElement(predicate<EngineIssue>((i) => i.code == EngineIssueCode.pluginIncompatible)));
      expect(tagOf(core.loaded!), 'A', reason: 'A keeps serving when deploy refuses incompatible plugin');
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

  group('M2-3: XrayPorts per-deployment bindings', () {
    Map<String, Object?> inboundOf(String yaml, int index) {
      final plugin = configOf(yaml)[xrayPluginKey] as Map;
      return Map<String, Object?>.from((plugin['inbounds'] as List)[index] as Map);
    }

    Map<String, Object?> accountOf(Map<String, Object?> inbound) {
      final settings = inbound['settings'] as Map;
      return Map<String, Object?>.from((settings['accounts'] as List).single as Map);
    }

    test('B with Xray fails and restores A with Xray: A port & SOCKS5 auth unchanged, identical re-apply needs no Xray restart',
        () async {
      // Deployment A: library with Xray node K1.
      final [k1] = await library([xrayOnly(vlessKcp)]);
      await f.state.setActive(lib);
      await f.state.connect();
      expect(f.state.running, isTrue);
      final yamlA = core.loaded!;
      final pluginA = jsonEncode(configOf(yamlA)[xrayPluginKey]);
      final inA = inboundOf(yamlA, 0);
      final portA = inA['port'] as int;
      final accA = accountOf(inA);
      final proxyA = proxyNamed(yamlA, 'K-kcp');
      expect(proxyA['port'], portA);
      expect(proxyA['username'], accA['user']);
      expect(proxyA['password'], accA['pass']);
      expect(applier.xrayPorts.nodeAt(portA), k1);

      // Candidate B adds a second Xray node K2 whose port fails to listen; B fails and rolls back to A.
      final k2Link = vlessKcp.replaceFirst('k.example.com:2053', 'k2.example.com:2053').replaceFirst('#K-kcp', '#K-kcp-2');
      final k2Out = xrayOutboundFromLink(k2Link);
      final [k2] = await library([
        NodeInput(xraySummary(k2Out, name: 'K-kcp-2'), xray: k2Out, xrayOnly: true),
      ]);
      final portB = (await applier.xrayPorts.forNodes([k2]))[k2]!.port;
      // Fail only candidate B's reload; allow the rollback reload of A to succeed.
      core.reloadErrors['?'] =
          '[local_port_unavailable 127.0.0.1:$portB] xray plugin: xray inbound 127.0.0.1:$portB cannot listen: in use';
      core.beforeReload = () async {
        // Arm the next reload (restoring A) to clear the injected error.
        core.beforeReload = () async => core.reloadErrors.clear();
      };

      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      expect(out.issues.single.nodeId, k2);
      expect(out.recovery!.restored, isTrue);
      expect(core.loaded, yamlA, reason: 'A restored verbatim');
      expect(applier.xrayPorts.nodeAt(portB), isNull, reason: 'failed candidate B port discarded');
      expect(applier.xrayPorts.nodeAt(portA), k1, reason: 'serving deployment A binding must be preserved');

      // Verify restored A still has matching SOCKS5 auth credentials between mihomo proxy and xray inbound.
      final restoredIn = inboundOf(core.loaded!, 0);
      final restoredAcc = accountOf(restoredIn);
      final restoredProxy = proxyNamed(core.loaded!, 'K-kcp');
      expect(restoredIn['port'], portA);
      expect(restoredAcc['user'], accA['user']);
      expect(restoredAcc['pass'], accA['pass']);
      expect(restoredProxy['port'], portA);
      expect(restoredProxy['username'], accA['user']);
      expect(restoredProxy['password'], accA['pass']);

      // Remove K2 and re-apply A: identical x-mimox-xray JSON means Supervisor.Apply skips Xray restart.
      core.reloadErrors.clear();
      await repo.deleteNodes([k2]);
      final reapplied = await applier.apply(lib, managed: f.state.settings.managed);
      expect(reapplied.ok, isTrue, reason: '${reapplied.error}');
      expect(jsonEncode(configOf(core.loaded!)[xrayPluginKey]), pluginA,
          reason: 'identical config keeps exact port and SOCKS5 credentials without restarting Xray');
    });

    test('post-commit rollBack restores A bindings so re-applying A keeps identical Xray config', () async {
      final [k1] = await library([xrayOnly(vlessKcp)]);
      await f.state.setActive(lib);
      await f.state.connect();
      final pluginA = jsonEncode(configOf(core.loaded!)[xrayPluginKey]);
      final portA = inboundOf(core.loaded!, 0)['port'] as int;

      // Switch to profile A (no Xray nodes) and commit B.
      final outB = await applier.apply(f.ids['A']!, managed: f.state.settings.managed);
      expect(outB.ok, isTrue);
      final attemptB = applier.lastAttempt!;
      expect(attemptB.phase, DeployPhase.committed);
      // Roll back committed B to previous deployment A (which had k1).
      final rec = await applier.rollBack(attemptB);
      expect(rec.restored, isTrue);
      expect(applier.xrayPorts.nodeAt(portA), k1, reason: 'rollbackable A binding restored to serving');

      // Re-apply lib (A): must still match pluginA byte-for-byte.
      final reapplied = await applier.apply(lib, managed: f.state.settings.managed);
      expect(reapplied.ok, isTrue);
      expect(jsonEncode(configOf(core.loaded!)[xrayPluginKey]), pluginA);
    });

    test('delete Xray node, deploy without it, then re-add gets a fresh port and credentials', () async {
      final [k1] = await library([xrayOnly(vlessKcp)]);
      await f.state.setActive(lib);
      await f.state.connect();
      final in1 = inboundOf(core.loaded!, 0);
      final port1 = in1['port'] as int;
      final acc1 = accountOf(in1);

      // Delete k1, add a mihomo-only node so lib is still valid, and deploy B (without k1).
      await repo.deleteNodes([k1]);
      await library([mihomoOnly()]);
      expect((await applier.apply(lib, managed: f.state.settings.managed)).ok, isTrue);
      expect(configOf(core.loaded!)[xrayPluginKey], isNull);

      // Re-add the same Xray node and deploy C: must get a brand new binding (port/creds not reused).
      final [k1Again] = await library([xrayOnly(vlessKcp)]);
      expect((await applier.apply(lib, managed: f.state.settings.managed)).ok, isTrue);
      final in2 = inboundOf(core.loaded!, 0);
      final port2 = in2['port'] as int;
      final acc2 = accountOf(in2);
      expect(port2, isNot(port1), reason: 'old rollbackable port must not be reused for re-added node');
      expect(acc2['user'], isNot(acc1['user']));
      expect(acc2['pass'], isNot(acc1['pass']));
      expect(applier.xrayPorts.nodeAt(port1), isNull, reason: 'old deployment A binding recycled once C committed');
      expect(applier.xrayPorts.nodeAt(port2), k1Again);
    });
  });

  // M1/M2 final audit, item 6: the frozen input carries why a node cannot
  // run (GenNode.unavailable), so the shadow compile refuses it where and
  // as the production path does, from the real ConfigApplier entry.
  group('the shadow refuses an unavailable node like production', () {
    Future<void> refusedAlike(int node, EngineIssueCode code) async {
      await serveA();
      final out = await applier.apply(lib, managed: f.state.settings.managed);
      expect(out.ok, isFalse);
      expect(out.layer, '静态检查');
      expect(out.issues.single.code, code);
      expect(out.issues.single.nodeId, node);
      final s = (await out.shadow)!;
      expect(s.error, isNull);
      expect(s.oldLayer, '静态检查');
      expect(s.newLayer, s.oldLayer, reason: 'the shadow refuses at the same stage');
      expect(s.newFailure, s.oldFailure, reason: 'with the same reason');
      expect(s.failedAlike, isTrue);
      expect(tagOf(core.loaded!), 'A');
    }

    test('locked to Xray with the plugin missing', () async {
      final [x] = await library([dual(vlessXhttp, engine: 'xray')]);
      core.plugin = false;
      await refusedAlike(x, EngineIssueCode.pluginMissing);
    });

    test('locked to Xray, edited into what Xray cannot run', () async {
      final [r] = await library([dual(realityTcp, engine: 'xray')]);
      final node = (await repo.node(r))!;
      await repo.saveNodeSpec(r, {...repo.effectiveSpec(node), 'dialer-proxy': 'DIRECT'});
      await refusedAlike(r, EngineIssueCode.engineUnsupported);
    });
  });

  group('DATA-05: the auto engine', () {
    test('needs the plugin: with it missing no node is moved to Xray', () async {
      final [r] = await library([dual(realityTcp)]);
      final byName = {'R-reality': (await repo.node(r))!};
      expect(xrayRetryCandidates(['R-reality'], byName, {}).keys, ['R-reality']);
      expect(xrayRetryCandidates(['R-reality'], byName, {}, xrayPluginMissing: true), isEmpty);
    });

    test('M2-1: xrayRetryCandidates decodes each checked node at most once per evaluation', () async {
      final lockedLink = realityTcp.replaceFirst('r.example.com:443', 'locked.example.com:443');
      final recentLink = realityTcp.replaceFirst('r.example.com:443', 'recent.example.com:443');
      final [r, x, m, locked, recent] = await library([
        dual(realityTcp),
        dual(vlessXhttp),
        mihomoOnly(),
        dual(lockedLink, engine: 'xray'),
        dual(recentLink),
      ]);
      final byName = {
        'R-reality': (await repo.node(r))!,
        'X-xhttp': (await repo.node(x))!,
        'M-socks': (await repo.node(m))!,
        'L-locked': (await repo.node(locked))!,
        'R-recent': (await repo.node(recent))!,
      };
      final now = DateTime(2026, 6, 1, 12);
      final tried = {recent: now.subtract(const Duration(minutes: 5))};
      final calls = <int, int>{};
      NodeCapability counting(Node n) {
        calls[n.id] = (calls[n.id] ?? 0) + 1;
        return capabilityOf(n);
      }

      // Include a duplicate failed name as well to ensure it is not re-evaluated.
      final cands = xrayRetryCandidates(
        ['R-reality', 'R-reality', 'X-xhttp', 'M-socks', 'L-locked', 'R-recent'],
        byName,
        tried,
        now: now,
        capability: counting,
      );
      expect(cands.keys, ['R-reality']);
      expect(calls[r], 1, reason: 'eligible auto node decoded once, even when listed twice');
      expect(calls[x], 1, reason: 'XHTTP auto node decoded once');
      expect(calls[m], 1, reason: 'mihomo-only auto node decoded once');
      expect(calls[locked], isNull, reason: 'non-auto node filtered before decoding');
      expect(calls[recent], isNull, reason: 'recently-tried node filtered before decoding');
    });

    test('M2-1: AppState._checkNodeInUse and _autoEngine evaluate each node once per pass', () async {
      final [r, m] = await library([dual(realityTcp), mihomoOnly()]);
      await f.state.setActive(lib);
      f.mihomo.delayMs['R-reality'] = 42;
      f.mihomo.delayMs.remove('M-socks');

      final calls = <int, int>{};
      f.state.capabilityOfOverride = (n) {
        calls[n.id] = (calls[n.id] ?? 0) + 1;
        return capabilityOf(n);
      };

      // Connect triggers _checkNodeInUse on the active primary node ('R-reality').
      // Because delay succeeds (42 > 0), _autoEngine does not run; _checkNodeInUse must decode R-reality once.
      await f.state.connect();
      await pumpEventQueue();
      expect(calls[r], 1, reason: '_checkNodeInUse checks capability once, not canRunOnXray + runsOnXray');

      // Failed test on an ineligible node (mihomo-only): _autoEngine rejects before _guard with a single decode.
      calls.clear();
      await f.state.testMany(['M-socks']);
      expect(calls[m], 1, reason: 'ineligible failed node decoded once before skipping _guard');

      // Failed test on an eligible node: short-circuits pre-_guard (1) and re-verifies inside _guard (1).
      calls.clear();
      f.mihomo.delayMs.remove('R-reality');
      f.mihomo.delayMs.remove('M-socks');
      f.state.capabilityOfOverride = (n) {
        calls[n.id] = (calls[n.id] ?? 0) + 1;
        return capabilityOf(n);
      };
      await f.state.testMany(['R-reality', 'M-socks']);
      expect(calls[r], 2, reason: 'once in pre-_guard check, once in post-async _guard re-verification');
      expect(calls[m], 1, reason: 'pre-_guard short-circuited on R-reality; M-socks only decoded inside _guard');
    });

    group('audit P2-03: the stored engine matches what runs', () {
      late int r;
      late Map<String, Node> cands;

      Future<String?> reapply() async {
        final out = await applier.apply(lib, managed: f.state.settings.managed);
        return reapplyResult(out.ok, out.recovery, out.error);
      }

      /// The node is stored on Xray exactly when the running config has it there.
      Future<void> matches() async {
        final engine = (await repo.node(r))!.engine;
        final onXray = proxyNamed(core.loaded!, 'R-reality')['server'] == '127.0.0.1';
        expect(onXray, engine == engineAutoXray, reason: 'stored $engine');
      }

      setUp(() async {
        [r] = await library([dual(realityTcp)]);
        cands = {'R-reality': (await repo.node(r))!};
        await serveA();
        expect((await applier.apply(lib, managed: f.state.settings.managed)).ok, isTrue);
        await matches();
      });

      test('the trial cannot be applied (the core untouched): false, back to auto', () async {
        core.xrayCheck = '[outbound_invalid] xray plugin: outbound: rejected';
        final ok = await tryOnXray(
          cands,
          setEngine: repo.setEngine,
          reapply: reapply,
          serving: () => applier.serving,
          delay: (_) async => 99,
        );
        expect(ok.onXray, isEmpty);
        expect((await repo.node(r))!.engine, engineAuto);
        await matches();
      });

      test('on Xray, the test fails, going back fails and the trial is restored: stored on Xray', () async {
        final ok = await tryOnXray(
          cands,
          setEngine: repo.setEngine,
          serving: () => applier.serving,
          reapply: reapply,
          delay: (_) async {
            core.failReloads = 1; // the reload back to mihomo; the restore works
            return null;
          },
        );
        expect(ok.onXray, isEmpty);
        expect(applier.lastAttempt?.recovery?.restored, isTrue);
        expect((await repo.node(r))!.engine, engineAutoXray, reason: 'the trial deployment runs');
        await matches();
      });

      test('going back fails and so does every restore: unknown, both failures kept, nothing guessed', () async {
        Object? thrown;
        try {
          await tryOnXray(
            cands,
            setEngine: repo.setEngine,
            serving: () => applier.serving,
            reapply: reapply,
            delay: (_) async {
              core.failReloads = 4; // back to mihomo and its restore, twice
              return null;
            },
          );
        } catch (e) {
          thrown = e;
        }
        final err = thrown as AutoEngineRollbackError;
        expect(err.cause, isA<AutoEngineUnknownState>());
        expect('${err.cause}', allOf(contains('reload 1 refused'), contains('reload 2 refused')));
        expect('$err', contains('reload 3 refused'));
        expect(applier.serving, isNull, reason: 'nothing claims to know what runs');
        expect((await repo.node(r))!.engine, engineAuto, reason: 'the user\'s choice, not a guess');
      });

      test(
        'audit round 3, P2-01: nothing deployed, or the old deployment still serves: no reload to undo it',
        () async {
          var reapplies = 0;
          Future<String?> counted() {
            reapplies++;
            return reapply();
          }

          final loaded = core.loaded;
          // The first write fails, landed or not: nothing was deployed.
          for (final landed in [false, true]) {
            reapplies = 0;
            var first = true;
            await expectLater(
              tryOnXray(
                cands,
                setEngine: (id, engine) async {
                  if (landed || !first) await repo.setEngine(id, engine);
                  if (first) {
                    first = false;
                    throw StateError('injected: write');
                  }
                },
                reapply: counted,
                serving: () => applier.serving,
                delay: (_) async => 99,
              ),
              throwsA(isA<StateError>()),
            );
            expect(reapplies, 0, reason: 'landed $landed');
            expect(core.loaded, loaded);
            expect((await repo.node(r))!.engine, engineAuto, reason: 'written back as auto, landed $landed');
          }
          // The trial is refused before the core is touched, then writing auto
          // back fails once: the old deployment serves, so no second reload.
          core.xrayCheck = '[outbound_invalid] xray plugin: outbound: rejected';
          reapplies = 0;
          var writes = 0;
          await expectLater(
            tryOnXray(
              cands,
              setEngine: (id, engine) async {
                if (writes++ == 1) throw StateError('injected: write back');
                await repo.setEngine(id, engine);
              },
              reapply: counted,
              serving: () => applier.serving,
              delay: (_) async => 99,
            ),
            throwsA(isA<StateError>()),
          );
          expect(reapplies, 1, reason: 'the trial only');
          expect(core.loaded, loaded);
          await matches();
        },
      );
    });

    group('audit round 2, P2-01: the trial was committed, then attaching to it failed', () {
      late int r;

      /// Through AppState: R-reality fails its test on mihomo and the auto
      /// engine tries it on Xray. The applier commits the trial deployment,
      /// AppState attaching to it fails, and the rollback reload is refused
      /// with the restore ([thenFailReloads] 1: the restore works; 2: it
      /// fails too). Returns what AppState reports.
      Future<String?> run({required int thenFailReloads}) async {
        [_, r] = await library([mihomoOnly(), dual(realityTcp)]);
        f.mihomo.delayMs['M-socks'] = 50; // the node in use is fine
        f.state.dnsProbeOverride = (h) async => DnsProbeResult(
          host: h,
          systemIps: const ['203.0.113.1'],
          systemError: false,
          cnDohIps: const ['203.0.113.1'],
          overseasDohIps: const ['203.0.113.1'],
          overseasDohReachable: true,
        );
        f.state.setUiBackground(true);
        await serveA();
        await f.state.setActive(lib);
        expect(proxyNamed(core.loaded!, 'R-reality')['server'], 'r.example.com', reason: 'on mihomo first');
        core
          ..failAttach = true
          ..thenFailReloads = thenFailReloads;
        await f.state.testOne('R-reality');
        expect(core.failAttach, isFalse, reason: 'the trial was committed and the attach failed');
        return f.state.lastError;
      }

      bool loadedOnXray() => proxyNamed(core.loaded!, 'R-reality')['server'] == '127.0.0.1';

      test('the restore brings the trial back: stored on Xray, as it runs', () async {
        final error = await run(thenFailReloads: 1);
        expect(error, allOf(contains('attaching to the committed deployment failed'), contains('reload 1 refused')));
        expect(applier.lastAttempt?.recovery?.restored, isTrue);
        expect(applier.serving?.yaml, core.loaded, reason: 'the applier serves what the core runs');
        expect(loadedOnXray(), isTrue);
        expect((await repo.node(r))!.engine, engineAutoXray, reason: 'not mihomo, not auto: the trial runs');
      });

      test('the restore fails too: unknown, said so, both failures kept, nothing guessed', () async {
        final error = await run(thenFailReloads: 2);
        expect(
          error,
          allOf(
            contains('attaching to the committed deployment failed'),
            contains('内核现在运行的配置无法确认'),
            contains('reload 1 refused'),
            contains('reload 2 refused'),
          ),
        );
        expect(applier.serving, isNull, reason: 'no deployment claimed');
        expect((await repo.node(r))!.engine, engineAuto, reason: "the user's choice, not mihomo, not a guess");
      });

      test('attaching works: the trial stays on Xray', () async {
        f.mihomo.delayMs['R-reality'] = 0; // mihomo fails; once on Xray it answers
        f.mihomo.afterLoad = (m) {
          if (core.loaded!.contains(xrayPluginKey)) m.delayMs['R-reality'] = 120;
        };
        [_, r] = await library([mihomoOnly(), dual(realityTcp)]);
        f.mihomo.delayMs['M-socks'] = 50;
        f.state.setUiBackground(true);
        await serveA();
        await f.state.setActive(lib);
        await f.state.testOne('R-reality');
        expect(f.state.lastError, isNull);
        expect(loadedOnXray(), isTrue);
        expect((await repo.node(r))!.engine, engineAutoXray);
        expect(applier.serving?.yaml, core.loaded);
      });
    });

    // M1/M2 final audit, item 5: the trial's write-back and notice follow
    // the backend the deployment actually gave each node.
    test('plugin unknown, found missing in the trial, mihomo answers the second test: auto, no Xray notice', () async {
      var tests = 0;
      f.mihomo.onDelay = (name) async => name != 'R-reality' ? 50 : (++tests == 1 ? null : 90);
      final [_, r] = await library([mihomoOnly(), dual(realityTcp)]);
      core.plugin = false;
      f.state.setUiBackground(true);
      await serveA();
      await f.state.setActive(lib);
      expect(applier.xrayPluginFound, isNull, reason: 'nothing ran on Xray yet: never asked');
      final notices = <String>[];
      f.state.notices.listen(notices.add);

      await f.state.testOne('R-reality');
      await Future<void>.delayed(Duration.zero);

      expect(applier.xrayPluginMissing, isTrue, reason: 'the trial found it missing');
      expect(applier.serving?.yaml, core.loaded);
      expect(proxyNamed(core.loaded!, 'R-reality')['server'], 'r.example.com', reason: 'the trial ran it on mihomo');
      expect(tests, 2, reason: 'tested again after the trial deployment');
      expect((await repo.node(r))!.engine, engineAuto, reason: 'never stored as moved to Xray');
      expect(notices.where((n) => n.contains('Xray')), isEmpty);
      expect(f.state.delays['R-reality'], 90, reason: 'mihomo reached it the second time');
    });

    // M1/M2 review, item 2: the write-back follows what the final config,
    // after the overrides, runs on each node.
    test('a script swaps the Xray SOCKS proxy back to native VLESS, the test passes: auto, no Xray notice', () async {
      var tests = 0;
      f.mihomo.onDelay = (name) async => name != 'R-reality' ? 50 : (++tests == 1 ? null : 90);
      final [_, r] = await library([mihomoOnly(), dual(realityTcp)]);
      await repo.saveOverride(name: 'native', kind: OverrideKind.script, content: 'function main(c){return c}');
      f.state.setUiBackground(true);
      await serveA();
      await f.state.setActive(lib);
      final native = proxyNamed(core.loaded!, 'R-reality');
      expect(native['type'], 'vless', reason: 'on mihomo before the trial');
      core.scriptEdits = (out) {
        final proxies = out['proxies'] as List;
        final i = proxies.indexWhere((p) => p is Map && p['name'] == 'R-reality');
        if (i >= 0) proxies[i] = Map<String, Object?>.from(native);
      };
      final notices = <String>[];
      f.state.notices.listen(notices.add);

      await f.state.testOne('R-reality');
      await Future<void>.delayed(Duration.zero);

      expect(tests, 2, reason: 'tested again on the trial deployment');
      expect(applier.serving?.yaml, core.loaded);
      expect(configOf(core.loaded!)[xrayPluginKey], isNotNull, reason: 'the generator did place it on Xray');
      expect(proxyNamed(core.loaded!, 'R-reality')['type'], 'vless', reason: 'but the script made mihomo run it');
      expect(applier.serving!.xrayNodeIds, isNot(contains(r)));
      expect((await repo.node(r))!.engine, engineAuto);
      expect(notices.where((n) => n.contains('Xray')), isEmpty);
      expect(f.state.delays['R-reality'], 90);
    });

    group('M1/M2 review, item 2: the last confirmed deployment decides', () {
      late int r, k;
      late Map<String, Node> cands;
      final engines = <int, String>{};
      Deployment dep(int row, Set<int> onXray) =>
          Deployment(rowId: row, profileId: lib, contentHash: '$row', yaml: '', xrayNodeIds: onXray);

      setUp(() async {
        [r, k] = await library([dual(realityTcp), dual(vlessXhttp)]);
        cands = {'R-reality': (await repo.node(r))!, 'X-xhttp': (await repo.node(k))!};
        engines.clear();
      });

      test('the re-apply after the trial no longer runs a kept node on Xray: auto, not an Xray result', () async {
        // Trial (row 2) runs both on Xray; K fails there and goes back; the
        // re-apply (row 3) runs R on mihomo (an override rewrote it).
        var applies = 0;
        Deployment? serving = dep(1, {});
        final t = await tryOnXray(
          cands,
          setEngine: (id, e) async => engines[id] = e,
          reapply: () async {
            serving = ++applies == 1 ? dep(2, {r, k}) : dep(3, {});
            return null;
          },
          serving: () => serving,
          delay: (name) async => name == 'R-reality' ? 70 : null,
        );
        expect(applies, 2);
        expect(t.onXray, isEmpty);
        expect(t.unknown, isEmpty);
        expect(engines, {r: engineAuto, k: engineAuto});
      });

      test('no deployment confirmed after the trial: nothing claimed, unknown, the user choice', () async {
        final t = await tryOnXray(
          cands,
          setEngine: (id, e) async => engines[id] = e,
          reapply: () async => null,
          serving: () => null,
          delay: (_) async => 80,
        );
        expect(t.onXray, isEmpty);
        expect(t.onMihomo, isEmpty);
        expect(t.unknown, {'R-reality', 'X-xhttp'});
        expect(engines, {r: engineAuto, k: engineAuto});
      });

      test('M2-2: mixed batch measured X on mihomo, then follow-up deploy moves X to Xray: mihomo sample discarded',
          () async {
        // Trial (row 2) runs R on mihomo (75ms) and K on Xray (fails);
        // re-apply (row 3) reverts K and now runs R on Xray.
        var applies = 0;
        Deployment? serving = dep(1, {});
        final t = await tryOnXray(
          cands,
          setEngine: (id, e) async => engines[id] = e,
          reapply: () async {
            serving = ++applies == 1 ? dep(2, {k}) : dep(3, {r});
            return null;
          },
          serving: () => serving,
          delay: (name) async => name == 'R-reality' ? 75 : null,
        );
        expect(applies, 2);
        expect(t.onMihomo, isEmpty, reason: 'R moved to Xray in row 3; row 2 mihomo delay must be discarded');
        expect(t.onXray, isEmpty);
      });

      test('M2-2: mixed batch where follow-up deploy fails and restores trial keeps same-deployment mihomo sample',
          () async {
        // Trial (row 2) runs R on mihomo (75ms) and K on Xray (fails);
        // re-apply to revert K fails and restores row 2.
        var applies = 0;
        Deployment? serving = dep(1, {});
        final t = await tryOnXray(
          cands,
          setEngine: (id, e) async => engines[id] = e,
          reapply: () async {
            if (++applies == 1) {
              serving = dep(2, {k});
              return null;
            }
            return 'reload failed';
          },
          serving: () => serving,
          delay: (name) async => name == 'R-reality' ? 75 : null,
        );
        expect(applies, 2);
        expect(t.onMihomo, {'R-reality': 75}, reason: 'same deployment (row 2) and same backend (mihomo) preserved');
        expect(t.onXray, isEmpty);
        expect(t.unknown, isEmpty);
      });

      test('P2-1: deployment row change retests kept Xray node on new row and keeps effective engineAutoXray',
          () async {
        // Trial (row 2) runs R (70ms) and K (fails) on Xray; deploy #2 (row 3)
        // reverts K and keeps R on Xray. Retest on row 3 returns fresh 115ms.
        var applies = 0;
        var rAsks = 0;
        Deployment? serving = dep(1, {});
        final t = await tryOnXray(
          cands,
          setEngine: (id, e) async => engines[id] = e,
          reapply: () async {
            serving = ++applies == 1 ? dep(2, {r, k}) : dep(3, {r});
            return null;
          },
          serving: () => serving,
          delay: (name) async {
            if (name != 'R-reality') return null;
            return ++rAsks == 1 ? 70 : 115;
          },
        );
        expect(applies, 2);
        expect(rAsks, 2, reason: 'R retested on row 3 instead of keeping stale row-2 sample');
        expect(t.onXray, {'R-reality': 115}, reason: 'fresh row-3 sample recorded, not old 70ms');
        expect(t.stale, isEmpty);
        expect(engines, {r: engineAutoXray, k: engineAuto});
      });

      test('P2-1: deployment row change where retest fails discards old Xray sample while keeping effective engineAutoXray',
          () async {
        var applies = 0;
        var rAsks = 0;
        Deployment? serving = dep(1, {});
        final t = await tryOnXray(
          cands,
          setEngine: (id, e) async => engines[id] = e,
          reapply: () async {
            serving = ++applies == 1 ? dep(2, {r, k}) : dep(3, {r});
            return null;
          },
          serving: () => serving,
          delay: (name) async {
            if (name != 'R-reality') return null;
            return ++rAsks == 1 ? 70 : null; // row 3 retest times out
          },
        );
        expect(applies, 2);
        expect(rAsks, 2);
        expect(t.onXray, isEmpty, reason: 'stale row-2 sample 70ms must be discarded');
        expect(t.stale, contains('R-reality'));
        expect(engines, {r: engineAutoXray, k: engineAuto},
            reason: 'effective engineAutoXray choice in row 3 is preserved');
      });
    });

    group('M2-2: delay samples bind to node, backend, and deployment in AppState', () {
      test('mixed batch: node X measured on mihomo then deployed on Xray discards stale mihomo delay', () async {
        final secondLink =
            realityTcp.replaceFirst('r.example.com:443', 'r2.example.com:443').replaceFirst('#R-reality', '#R-second');
        // Put M-socks first so _checkNodeInUse on setActive(lib) tests M-socks, not R-reality.
        final [_, r1, r2] = await library([mihomoOnly(), dual(realityTcp), dual(secondLink)]);
        await repo.saveOverride(name: 'swap-first', kind: OverrideKind.script, content: 'function main(c){return c}');
        f.state.setUiBackground(true);
        f.mihomo.delayMs['M-socks'] = 30;
        await serveA();
        await f.state.setActive(lib);
        final nativeR1 = proxyNamed(core.loaded!, 'R-reality');
        expect(nativeR1['type'], 'vless');

        // Trial deployment #1: script swaps R-reality back to native mihomo while R-second runs on Xray.
        // Follow-up deployment #2 (reverting R-second): script no longer swaps R-reality.
        var reloadNo = 0;
        core.scriptEdits = (out) {
          reloadNo++;
          if (reloadNo == 1) {
            final proxies = out['proxies'] as List;
            final i = proxies.indexWhere((p) => p is Map && p['name'] == 'R-reality');
            if (i >= 0) proxies[i] = Map<String, Object?>.from(nativeR1);
          }
        };

        var r1Tests = 0;
        f.mihomo.onDelay = (name) async {
          if (name == 'R-reality') return ++r1Tests == 1 ? null : 88;
          return null; // R-second fails on both mihomo and Xray -> triggers 2nd deploy
        };

        await f.state.testMany(['R-reality', 'R-second']);
        expect(reloadNo, 2, reason: 'trial deploy + revert deploy');
        expect(f.state.delays['R-reality'], isNull,
            reason: 'row-1 mihomo sample (88ms) must not be shown on the new deployment');
        expect(applier.serving, isNotNull);
        expect((await repo.node(r1))!.engine, engineAuto);
        expect((await repo.node(r2))!.engine, engineAuto);
      });

      test('backend change on subsequent deployment discards old mihomo delay', () async {
        final [_, r] = await library([mihomoOnly(), dual(realityTcp)]);
        f.mihomo.delayMs['M-socks'] = 30;
        f.mihomo.delayMs['R-reality'] = 77;
        await f.state.setActive(lib);
        await f.state.connect();
        expect(applier.serving!.xrayNodeIds, isNot(contains(r)), reason: 'auto TCP starts on mihomo');

        await f.state.testOne('R-reality');
        expect(f.state.delays['R-reality'], 77, reason: 'measured on mihomo');

        // Same deployment, same backend: reloadNodeIndex preserves the sample.
        await f.state.reloadNodeIndex();
        expect(f.state.delays['R-reality'], 77);

        // Subsequent deployment moves R-reality to Xray: old mihomo delay is discarded.
        await repo.setEngine(r, 'xray');
        await f.state.reapply();
        expect(applier.serving!.xrayNodeIds, contains(r), reason: 'now runs on Xray');
        expect(f.state.delays['R-reality'], isNull,
            reason: 'old mihomo delay must be discarded after backend changed to Xray');
      });

      test('failed deploy restoring original deployment A preserves A delay; unproven reload discards it', () async {
        await serveA();
        final rowA = applier.serving!.rowId;
        f.mihomo.delayMs['A-node'] = 64;
        await f.state.testOne('A-node');
        expect(f.state.delays['A-node'], 64);

        // Switch to B fails and rolls back to A (same rowA, same backend): sample preserved.
        core.failReloads = 1;
        await f.state.setActive(f.ids['B']!);
        expect(applier.serving?.rowId, rowA, reason: 'A restored');
        await f.state.reloadNodeIndex();
        expect(f.state.delays['A-node'], 64, reason: 'A is still serving: its sample is valid');

        // Switch to B fails AND restore of A also fails (serving == null, evidence insufficient):
        // reloading node index with no proven serving deployment discards the stale sample.
        core.failReloads = 2;
        await f.state.setActive(f.ids['B']!);
        expect(applier.serving, isNull, reason: 'serving deployment is now unknown');
        await f.state.reloadNodeIndex();
        expect(f.state.delays['A-node'], isNull, reason: 'insufficient evidence: stale sample discarded');
      });
    });

    group('audit round 3, P1-01: the auto engine changes what runs in its turn, on what it tested', () {
      final hkLink = realityTcp.replaceFirst('#R-reality', '#HK-01');
      late int hkA, sub, hkB;

      /// The first test of HK-01 (the one each case starts while the
      /// library, A, serves) waits for [release] and fails; later ones
      /// answer (B's node in use, the trial on Xray).
      late Completer<void> asked, release;
      var hkTests = 0;

      /// The next reload waits until the returned completer completes;
      /// [entered] completes once it is waiting.
      Completer<void> holdNextReload(Completer<void> entered) {
        final go = Completer<void>();
        core.beforeReload = () {
          entered.complete();
          return go.future;
        };
        return go;
      }

      Future<String> engineOf(int id) async => (await repo.node(id))!.engine;
      bool hkOnXray() => proxyNamed(core.loaded!, 'HK-01')['server'] == '127.0.0.1';

      setUp(() async {
        [_, hkA] = await library([mihomoOnly(), dual(hkLink)]);
        sub = await repo.createSubscription(url: 'https://sub.example.com/b', name: 'B');
        await repo.applySubscriptionContent(sub, FetchResult(body: base64.encode(utf8.encode('$hkLink\n'))));
        hkB = (await repo.nodesOf(sub)).single.id;
        asked = Completer();
        release = Completer();
        hkTests = 0;
        f.mihomo.onDelay = (name) async {
          if (name != 'HK-01') return 50;
          if (hkTests++ > 0) return 80;
          asked.complete();
          await release.future;
          return null;
        };
        f.state.dnsProbeOverride = (h) async => DnsProbeResult(
          host: h,
          systemIps: const ['203.0.113.1'],
          systemError: false,
          cnDohIps: const ['203.0.113.1'],
          overseasDohIps: const ['203.0.113.1'],
          overseasDohReachable: true,
        );
        f.state.setUiBackground(true);
        await serveA();
        await f.state.setActive(lib);
        expect(hkOnXray(), isFalse);
      });

      test('A: the user switches to B, which has its own HK-01, while A\'s test runs', () async {
        final t = f.state.testOne('HK-01');
        await asked.future;
        await f.state.setActive(sub);
        final reloads = core.targets.length;
        release.complete();
        await t;
        expect(applier.serving?.profileId, sub);
        expect(core.loaded, isNot(contains(xrayPluginKey)), reason: 'nothing deployed on B for A\'s result');
        expect(core.targets.length, reloads);
        expect(await engineOf(hkB), engineAuto, reason: 'B\'s HK-01 is not the node A tested');
        expect(await engineOf(hkA), engineAuto);
        expect(f.state.delays['HK-01'], isNull, reason: 'A\'s result is not shown as B\'s');
      });

      test('B: the user locks the node to mihomo while its test runs', () async {
        final t = f.state.testOne('HK-01');
        await asked.future;
        await f.state.setNodeEngine(hkA, 'mihomo');
        final reloads = core.targets.length;
        release.complete();
        await t;
        expect(await engineOf(hkA), 'mihomo');
        expect(core.targets.length, reloads, reason: 'no second switch');
        expect(hkOnXray(), isFalse);
      });

      test('B: the lock was refused by the core and the deployment restored: the stored choice still wins', () async {
        final t = f.state.testOne('HK-01');
        await asked.future;
        final row = applier.serving!.rowId;
        core.failReloads = 1; // the edit's reload; the restore works
        await f.state.setNodeEngine(hkA, 'mihomo');
        expect(applier.serving?.rowId, row, reason: 'the deployment the test ran on serves again');
        final reloads = core.targets.length;
        release.complete();
        await t;
        expect(await engineOf(hkA), 'mihomo', reason: 'read again in its turn, not taken from the index');
        expect(core.targets.length, reloads, reason: 'no trial');
        expect(hkOnXray(), isFalse);
      });

      test('C: the user disconnects while the test runs', () async {
        final t = f.state.testOne('HK-01');
        await asked.future;
        await f.state.disconnect();
        final targets = core.targets.length;
        release.complete();
        await t;
        expect(core.isRunning, isFalse);
        expect(f.state.api, isNull);
        expect(applier.serving, isNull, reason: 'no deployment claimed');
        expect(core.targets.length, targets, reason: 'nothing started or reloaded');
        expect(await engineOf(hkA), engineAuto);
      });

      test('D: the switch holds the turn when the result comes: the switch wins, the result is dropped', () async {
        release.complete();
        final entered = Completer<void>();
        final go = holdNextReload(entered);
        final sw = f.state.setActive(sub);
        await entered.future; // inside the core; A still serves
        final t = f.state.testOne('HK-01');
        // Written just before the auto engine queues behind the switch.
        while (f.state.delays['HK-01'] != -1) {
          await Future<void>.delayed(Duration.zero);
        }
        go.complete();
        await sw;
        final reloads = core.targets.length;
        await t;
        expect(applier.serving?.profileId, sub);
        expect(core.targets.length, reloads, reason: 'no trial on B');
        expect(core.loaded, isNot(contains(xrayPluginKey)));
        expect(await engineOf(hkB), engineAuto);
        expect(await engineOf(hkA), engineAuto);
      });

      test('D: the auto engine holds the turn when the user switches: its trial on A, then B runs', () async {
        release.complete();
        final entered = Completer<void>();
        final go = holdNextReload(entered);
        final t = f.state.testOne('HK-01');
        await entered.future; // the trial is inside the core
        final sw = f.state.setActive(sub);
        go.complete();
        await t;
        expect(await engineOf(hkA), engineAutoXray, reason: 'tried while A served, and Xray reached it');
        await sw;
        expect(f.state.lastError, isNull);
        expect(f.state.active?.id, sub, reason: 'the user\'s last choice');
        expect(applier.serving?.profileId, sub);
        expect(applier.serving?.yaml, core.loaded);
        expect(core.loaded, isNot(contains(xrayPluginKey)));
        expect(await engineOf(hkB), engineAuto);
      });

      // ---------------------------------------------------------- round 4

      /// The user edits HK-01 while its test runs; the core refuses the
      /// edit and the deployment the test ran on is restored (same row).
      Future<void> editRefusedDuringTest(Future<void> Function() edit, bool Function(Node) edited) async {
        final t = f.state.testOne('HK-01');
        await asked.future;
        final row = applier.serving!.rowId;
        core.failReloads = 1; // the edit's reload; the restore works
        await edit();
        expect(applier.serving?.rowId, row, reason: 'the deployment the test ran on serves again');
        final loaded = core.loaded;
        final reloads = core.targets.length;
        release.complete();
        await t;
        expect(core.targets.length, reloads, reason: 'no trial of the edited node on an old result');
        expect(core.loaded, loaded);
        expect(applier.serving?.rowId, row);
        final n = (await repo.node(hkA))!;
        expect(edited(n), isTrue, reason: 'the edit is kept');
        expect(n.engine, engineAuto, reason: 'not marked as reached by Xray');
      }

      test('round 4, P1-01 A: the Xray outbound is edited during the test, its deployment refused', () async {
        final out = Map<String, Object?>.from(jsonDecode((await repo.node(hkA))!.xrayOutbound!) as Map);
        out['mux'] = {'enabled': true, 'concurrency': 4};
        await editRefusedDuringTest(
          () => f.state.saveXrayOutbound(hkA, out),
          (n) => (jsonDecode(n.xrayOutbound!) as Map)['mux'] != null,
        );
      });

      test('round 4, P1-01 B: the mihomo spec is edited during the test, its deployment refused', () async {
        final spec = Map<String, Object?>.from(jsonDecode((await repo.node(hkA))!.mihomoSpec!) as Map);
        await editRefusedDuringTest(
          () => f.state.change(() => repo.saveNodeSpec(hkA, {...spec, 'port': 8443})),
          (n) => (jsonDecode(n.mihomoSpec!) as Map)['port'] == 8443 && n.xrayOutbound != null,
        );
      });

      test('round 4, P2-01: testMany stops on a switch; B is not tested for A\'s batch', () async {
        f.state.settings.testConcurrency = 1;
        hkTests = 1; // B's node in use answers; the batch's HK-01 is held below
        final held = Completer<void>(), go = Completer<void>();
        final asked = <String>[];
        f.mihomo.onDelay = (name) async {
          asked.add(name);
          if (name == 'HK-01' && !held.isCompleted) {
            held.complete();
            await go.future;
            return null;
          }
          return name == 'HK-01' ? 80 : 50;
        };
        final t = f.state.testMany(['HK-01', 'M-socks']);
        await held.future;
        await f.state.setActive(sub);
        final reloads = core.targets.length;
        asked.clear();
        go.complete();
        await t;
        expect(asked, isNot(contains('M-socks')), reason: 'the rest of A\'s batch never runs on B');
        expect(f.state.delays['HK-01'], isNull, reason: 'A\'s result is not B\'s');
        expect(f.state.delays['M-socks'], isNull);
        expect(core.targets.length, reloads, reason: 'no trial from a mixed batch');
        expect(await engineOf(hkB), engineAuto);
        expect(await engineOf(hkA), engineAuto);
      });

      test(
        'round 4, P2-02: A\'s delay is not shown for B\'s HK-01, and a late result of A does not come back',
        () async {
          hkTests = 1;
          await f.state.testOne('HK-01');
          expect(f.state.delays['HK-01'], 80, reason: 'measured on A');
          hkTests = 0; // the next HK-01 test is held, then fails
          final t = f.state.testOne('HK-01');
          await asked.future;
          expect(f.state.delays['HK-01'], 80);
          await f.state.setActive(sub);
          expect(f.state.delays['HK-01'], isNull, reason: 'B\'s HK-01 is not tested yet');
          release.complete();
          await t;
          expect(f.state.delays['HK-01'], isNull, reason: 'A\'s late result does not land on B');
        },
      );

      // ---------------------------------------------------------- round 5

      /// Hosts the DNS guard probed.
      List<String> recordProbes() {
        final hosts = <String>[];
        f.state.dnsProbeOverride = (h) async {
          hosts.add(h);
          return DnsProbeResult(
            host: h,
            systemIps: const ['203.0.113.1'],
            systemError: false,
            cnDohIps: const ['203.0.113.1'],
            overseasDohIps: const ['203.0.113.1'],
            overseasDohReachable: true,
          );
        };
        return hosts;
      }

      Future<Map<String, Object?>> muxed() async =>
          Map<String, Object?>.from(jsonDecode((await repo.node(hkA))!.xrayOutbound!) as Map)
            ..['mux'] = {'enabled': true, 'concurrency': 4};

      /// The edit is refused and A restored on its row; then a favourite or
      /// hidden flag reloads the index, which now holds the edit; then a new
      /// test of HK-01 fails on A.
      Future<List<String>> refusedEditIndexedThenTested(Future<void> Function() edit) async {
        final hosts = recordProbes();
        final row = applier.serving!.rowId;
        core.failReloads = 1;
        await edit();
        expect(applier.serving?.rowId, row, reason: 'A serves again');
        await f.state.reloadNodeIndex();
        expect(
          nodeConfigKey(f.state.nodeByName['HK-01']!),
          nodeConfigKey((await repo.node(hkA))!),
          reason: 'the index holds the stored edit, not what runs',
        );
        expect(
          applier.serving!.configKeyByNodeId[hkA],
          isNot(nodeConfigKey((await repo.node(hkA))!)),
          reason: 'the deployment still knows it runs A',
        );
        final reloads = core.targets.length;
        final t = f.state.testOne('HK-01');
        await asked.future;
        release.complete();
        await t;
        expect(core.targets.length, reloads, reason: 'no switch of the stored edit on A\'s result');
        expect(await engineOf(hkA), engineAuto);
        expect(f.state.delays['HK-01'], isNull, reason: 'A\'s result is not shown for the stored edit');
        return hosts;
      }

      test('round 5, P1-01 A: Xray outbound edit refused, index reloaded, a new test on A', () async {
        final out = await muxed();
        final hosts = await refusedEditIndexedThenTested(() => f.state.saveXrayOutbound(hkA, out));
        expect(hosts, isEmpty, reason: 'no diagnosis of the stored edit on A\'s result');
      });

      test(
        'round 5, P1-01 B and F: mihomo spec edit to another server refused, index reloaded, a new test on A',
        () async {
          final spec = Map<String, Object?>.from(jsonDecode((await repo.node(hkA))!.mihomoSpec!) as Map);
          final hosts = await refusedEditIndexedThenTested(
            () => f.state.change(() => repo.saveNodeSpec(hkA, {...spec, 'server': 'r2.example.com'})),
          );
          expect(f.state.nodeByName['HK-01']!.mihomoSpec, contains('r2.example.com'));
          expect(hosts, isEmpty, reason: 'neither the new host nor the old one is diagnosed for the edit');
        },
      );

      test(
        'round 5, P1-01 C: the edit deployed: the deployment holds it, and its failed test moves it to Xray',
        () async {
          final out = await muxed();
          await f.state.saveXrayOutbound(hkA, out);
          final stored = (await repo.node(hkA))!;
          expect(applier.serving!.configKeyByNodeId[hkA], nodeConfigKey(stored));
          final reloads = core.targets.length;
          final t = f.state.testOne('HK-01');
          await asked.future;
          release.complete();
          await t;
          expect(core.targets.length, greaterThan(reloads), reason: 'tried on Xray');
          expect(await engineOf(hkA), engineAutoXray);
          expect(hkOnXray(), isTrue);
        },
      );

      test('round 5, P2-01 D: a group test while a node edit is refused: only unchanged nodes keep results', () async {
        final g = f.state.groups.firstWhere((g) => g.members.contains('HK-01') && g.members.contains('M-socks'));
        final out = await muxed();
        final t = f.state.testGroup(g);
        await asked.future;
        core.failReloads = 1;
        await f.state.saveXrayOutbound(hkA, out);
        final reloads = core.targets.length;
        release.complete();
        await t;
        expect(f.state.delays['HK-01'], isNull, reason: 'A\'s result is not written for the stored edit');
        expect(f.state.delays['M-socks'], 50, reason: 'unchanged, as deployed');
        expect(core.targets.length, reloads, reason: 'no switch of the stored edit');
        expect(await engineOf(hkA), engineAuto);
      });

      // ---------------------------------------------------------- round 6

      /// A script override that [edits] the config, deployed on the library.
      Future<void> scripted(void Function(Map<String, Object?> config) edits) async {
        core.scriptEdits = edits;
        await repo.saveOverride(name: 'edit', kind: OverrideKind.script, content: 'function main(c){return c}');
        await f.state.reapply();
        expect(f.state.lastError, isNull);
      }

      Map<String, Object?> proxyIn(Map<String, Object?> config, String name) =>
          (config['proxies'] as List).cast<Map<String, Object?>>().singleWhere((p) => p['name'] == name);

      /// HK-01 runs otherwise than stored: untracked, other nodes kept.
      void expectHkUntracked() {
        final at = applier.serving!;
        expect(at.configKeyByNodeId.containsKey(hkA), isFalse, reason: 'HK-01 does not run as stored');
        expect(at.configKeyByNodeId[at.nodeIdOf('M-socks')], isNotNull, reason: 'per node: M-socks runs as stored');
      }

      /// HK-01's failing test on what runs moves nothing, diagnoses nothing
      /// and records nothing for the stored node.
      Future<void> untrackedFailure() async {
        final hosts = recordProbes();
        final reloads = core.targets.length;
        final t = f.state.testOne('HK-01');
        await asked.future;
        release.complete();
        await t;
        expect(core.targets.length, reloads, reason: 'no switch of a node that does not run as stored');
        expect(await engineOf(hkA), engineAuto);
        expect(hosts, isEmpty, reason: 'no diagnosis of the stored host');
        expect(f.state.delays['HK-01'], isNull);
      }

      test('round 6, P1-01 A: a script moves HK-01 to another server: untracked, its failure moves nothing', () async {
        await scripted((c) => proxyIn(c, 'HK-01')['server'] = 'new.example.com');
        expect(proxyNamed(core.loaded!, 'HK-01')['server'], 'new.example.com');
        expectHkUntracked();
        await untrackedFailure();
      });

      test('round 6, P1-01 B: a script puts HK-01 behind a dialer-proxy: untracked', () async {
        await scripted((c) => proxyIn(c, 'HK-01')['dialer-proxy'] = 'M-socks');
        expect(proxyNamed(core.loaded!, 'HK-01')['dialer-proxy'], 'M-socks');
        expectHkUntracked();
        await untrackedFailure();
      });

      test('round 6, P1-01 C: a script renames HK-01: untracked, the new name is no node', () async {
        await scripted((c) {
          proxyIn(c, 'HK-01')['name'] = 'HK-X';
          for (final g in (c['proxy-groups'] as List).cast<Map<String, Object?>>()) {
            g['proxies'] = [for (final m in (g['proxies'] as List? ?? const [])) m == 'HK-01' ? 'HK-X' : m];
          }
        });
        expect(proxyNames(core.loaded!), allOf(contains('HK-X'), isNot(contains('HK-01'))));
        expectHkUntracked();
        expect(applier.serving!.nodeIdOf('HK-X'), isNull);
        final hosts = recordProbes();
        f.mihomo.onDelay = (name) async => name == 'HK-X' ? null : 50;
        final reloads = core.targets.length;
        await f.state.testOne('HK-X');
        expect(f.state.delays['HK-X'], -1, reason: 'recorded as measured, under its own name');
        expect(core.targets.length, reloads, reason: 'nothing moved for a name no node has');
        expect(await engineOf(hkA), engineAuto);
        expect(hosts, isEmpty);
      });

      test('round 6, P1-01 D: a script changes only rules: HK-01 keeps its identity and moves to Xray', () async {
        await scripted((c) {});
        expect(configOf(core.loaded!)['rules'], contains('DOMAIN,script.example.com,DIRECT'));
        expect(applier.serving!.configKeyByNodeId[hkA], nodeConfigKey((await repo.node(hkA))!));
        final reloads = core.targets.length;
        final t = f.state.testOne('HK-01');
        await asked.future;
        release.complete();
        await t;
        expect(core.targets.length, greaterThan(reloads), reason: 'tried on Xray');
        expect(await engineOf(hkA), engineAutoXray);
      });

      test('round 6, P1-01 E: a YAML merge changes HK-01: untracked, its failure moves nothing', () async {
        final proxies = [
          for (final p in configOf(core.loaded!)['proxies'] as List)
            {...(p as Map).cast<String, Object?>(), if (p['name'] == 'HK-01') 'server': 'new.example.com'},
        ];
        await repo.saveOverride(name: 'merge', kind: OverrideKind.merge, content: jsonEncode({'proxies': proxies}));
        await f.state.reapply();
        expect(f.state.lastError, isNull);
        expect(proxyNamed(core.loaded!, 'HK-01')['server'], 'new.example.com');
        expectHkUntracked();
        await untrackedFailure();
      });

      test('round 6, P2-03: the deployment keeps its own snapshot: unmodifiable, restored as it was', () async {
        final at = applier.serving!;
        final keys = Map.of(at.configKeyByNodeId), names = Map.of(at.nameByNodeId);
        core.failReloads = 1;
        await f.state.saveXrayOutbound(hkA, await muxed());
        expect(applier.serving, same(at), reason: 'the edit refused, A restored');
        expect(applier.serving!.configKeyByNodeId, same(at.configKeyByNodeId));
        expect(applier.serving!.nameByNodeId, same(at.nameByNodeId));
        expect(at.configKeyByNodeId, keys);
        f.state.gen!.configKeyByNodeId.clear();
        f.state.gen!.nameByNodeId.clear();
        expect(at.configKeyByNodeId, keys, reason: 'the generator result is not the deployment');
        expect(at.nameByNodeId, names);
        expect(() => at.configKeyByNodeId.remove(hkA), throwsUnsupportedError);
        expect(() => at.nameByNodeId[hkA] = 'other', throwsUnsupportedError);
      });

      /// The test URL and timeout of each delay request for [name].
      List<(String?, String?)> asks(String name) => [
        for (final a in f.mihomo.delayAsks)
          if (a.name == name) (a.url, a.timeout),
      ];

      test(
        'round 6, P2-02 A and B: testOne: URL and timeout change during the test: the trial tests as measured',
        () async {
          final how = (f.state.settings.testUrl, '${f.state.settings.testTimeoutMs}');
          f.mihomo.delayAsks.clear();
          final t = f.state.testOne('HK-01');
          await asked.future;
          f.state.settings
            ..testUrl = 'http://changed.example.com/204'
            ..testTimeoutMs = 1234;
          release.complete();
          await t;
          expect(hkOnXray(), isTrue, reason: 'the trial ran');
          expect(asks('HK-01'), [how, how], reason: 'the failure and the trial on Xray');
        },
      );

      test('round 6, P2-02 C: testMany: the URL changes before batch 1 ends: every batch tests as the first', () async {
        final how = (f.state.settings.testUrl, '${f.state.settings.testTimeoutMs}');
        f.state.settings.testConcurrency = 1;
        f.mihomo.delayAsks.clear();
        final t = f.state.testMany(['HK-01', 'M-socks']);
        await asked.future;
        f.state.settings.testUrl = 'http://changed.example.com/204';
        release.complete();
        await t;
        expect(asks('M-socks'), allOf(isNotEmpty, everyElement(how)), reason: 'batch 2');
        expect(asks('HK-01'), [how, how], reason: 'batch 1 and the trial on Xray');
      });

      test('round 6, P2-02 D: testGroup: the URL changes during the test: the trial tests as the group', () async {
        final how = (f.state.settings.testUrl, '${f.state.settings.testTimeoutMs}');
        final g = f.state.groups.firstWhere((g) => g.members.contains('HK-01') && g.members.contains('M-socks'));
        f.mihomo.delayAsks.clear();
        final t = f.state.testGroup(g);
        await asked.future;
        f.state.settings.testUrl = 'http://changed.example.com/204';
        release.complete();
        await t;
        expect(hkOnXray(), isTrue, reason: 'the trial ran');
        expect(asks(g.name), [how]);
        expect(asks('HK-01'), [how], reason: 'the trial on Xray');
      });
    });

    group('audit round 4, P1-02: the DNS guard reconfigures in its turn, only what it still owns', () {
      late int sub;
      late Completer<void> probing, probed;
      late List<Future<int?> Function()> answers;
      var dTests = 0;
      const trialPsn = 'https://1.1.1.1/dns-query';
      const mine = 'proxy-server-nameserver: [https://9.9.9.9/dns-query]';
      List<String> runningPsn() => [
        for (final x in ((configOf(core.loaded!)['dns'] as Map)['proxy-server-nameserver'] as List)) '$x',
      ];

      setUp(() async {
        // M-socks is in use (and answers); D-socks, by domain, is the one
        // each case tests: it fails, then answers as the case says.
        await library([
          mihomoOnly(),
          NodeInput({'name': 'D-socks', 'type': 'socks5', 'server': 'd.example.com', 'port': 1080}),
          dual(realityTcp),
        ]);
        sub = await repo.createSubscription(url: 'https://sub.example.com/b', name: 'B');
        await repo.applySubscriptionContent(sub, FetchResult(body: base64.encode(utf8.encode('$realityTcp\n'))));
        probing = Completer();
        probed = Completer();
        dTests = 0;
        answers = [() async => null];
        f.mihomo.onDelay = (name) async {
          if (name != 'D-socks') return 50;
          final i = dTests++;
          return i < answers.length ? answers[i]() : null;
        };
        // The local resolver disagrees with an overseas DoH that answers:
        // the guard tries the overseas preset.
        f.state.dnsProbeOverride = (h) async {
          probing.complete();
          await probed.future;
          return DnsProbeResult(
            host: h,
            systemIps: const ['198.18.0.1'],
            systemError: false,
            cnDohIps: const ['198.18.0.1'],
            overseasDohIps: const ['93.184.215.14'],
            overseasDohReachable: true,
          );
        };
        f.state.setUiBackground(true);
        await serveA();
        await f.state.setActive(lib);
        expect(f.state.settings.dnsYaml, isNull);
        expect(runningPsn(), ['system']);
      });

      test('nothing interferes: the trial recovers the node and stays', () async {
        answers.add(() async => 60);
        final t = f.state.testOne('D-socks');
        await probing.future;
        probed.complete();
        await t;
        expect(f.state.settings.dnsYaml, contains(trialPsn));
        expect(runningPsn(), contains(trialPsn));
        expect(f.state.delays['D-socks'], 60);
      });

      test('A: the user switches to B during the probe: nothing reconfigured', () async {
        final t = f.state.testOne('D-socks');
        await probing.future;
        await f.state.setActive(sub);
        final reloads = core.targets.length;
        probed.complete();
        await t;
        expect(core.targets.length, reloads);
        expect(f.state.settings.dnsYaml, isNull);
        expect(applier.serving?.profileId, sub);
        expect(runningPsn(), ['system']);
      });

      test('B: the user disconnects during the probe: nothing started or reconfigured', () async {
        final t = f.state.testOne('D-socks');
        await probing.future;
        await f.state.disconnect();
        final targets = core.targets.length;
        probed.complete();
        await t;
        expect(core.isRunning, isFalse);
        expect(core.targets.length, targets);
        expect(f.state.settings.dnsYaml, isNull);
      });

      test('C: the user changes the DNS setting during the probe: the user\'s value stays', () async {
        final t = f.state.testOne('D-socks');
        await probing.future;
        f.state.settings.dnsYaml = mine;
        final reloads = core.targets.length;
        probed.complete();
        await t;
        expect(f.state.settings.dnsYaml, mine);
        expect(core.targets.length, reloads, reason: 'no trial over the user\'s choice');
      });

      test('C: the user changes the DNS setting during the trial: the way back leaves it', () async {
        final inTrial = Completer<void>(), answer = Completer<void>();
        answers.add(() async {
          inTrial.complete();
          await answer.future;
          return null; // not recovered
        });
        final t = f.state.testOne('D-socks');
        await probing.future;
        probed.complete();
        await inTrial.future;
        expect(runningPsn(), contains(trialPsn), reason: 'the trial runs');
        f.state.settings.dnsYaml = mine;
        final reloads = core.targets.length;
        answer.complete();
        await t;
        expect(f.state.settings.dnsYaml, mine, reason: 'never overwritten with the old snapshot');
        expect(core.targets.length, reloads, reason: 'no way back over the user\'s choice');
      });

      test('D: what runs is not known: diagnosed, never reconfigured', () async {
        applier.forgetServing();
        final reloads = core.targets.length;
        final t = f.state.testOne('D-socks');
        await probing.future;
        probed.complete();
        await t;
        expect(core.targets.length, reloads);
        expect(f.state.settings.dnsYaml, isNull);
        expect(applier.serving, isNull);
      });

      test('D: the auto engine ends in an unknown state: the DNS guard does not run', () async {
        // R-reality (by domain) fails on mihomo; its trial on Xray and every
        // restore are refused.
        f.mihomo.onDelay = (name) async => name == 'R-reality' ? null : 50;
        core.failReloads = 4;
        final attempts = applier.attemptSeq;
        await f.state.testOne('R-reality');
        expect(applier.attemptSeq, greaterThan(attempts), reason: 'the trial was tried');
        expect(applier.serving, isNull, reason: 'unknown');
        expect(probing.isCompleted, isFalse, reason: 'no diagnosis on what is not known');
        expect(f.state.settings.dnsYaml, isNull);
      });

      test('E: the trial deployment throws after the core took it: the setting and the core come back', () async {
        core
          ..failAttach = true
          ..failAttachOn = trialPsn;
        final t = f.state.testOne('D-socks');
        await probing.future;
        probed.complete();
        await t;
        expect(f.state.settings.dnsYaml, isNull);
        expect(runningPsn(), ['system'], reason: 'no trial setting left running');
        expect(applier.serving?.yaml, core.loaded);
        expect(f.state.api, isNotNull);
        expect(f.state.lastError, contains('injected'));
      });

      test('F: the trial does not recover the node: the setting and the deployment come back', () async {
        final t = f.state.testOne('D-socks');
        await probing.future;
        probed.complete();
        await t;
        expect(f.state.settings.dnsYaml, isNull);
        expect(runningPsn(), ['system']);
        expect(applier.serving?.profileId, lib);
        expect(applier.serving?.yaml, core.loaded);
        expect(f.state.lastError, isNull);
      });

      // ---------------------------------------------------------- round 5

      /// The user's own DNS with a mainland DoH; the probe (held) then finds
      /// it disagreeing with an overseas DoH that answers: an advisory, no
      /// preset trial (the setting is the user's).
      Future<List<DnsAdvisory>> customDnsAdvised() async {
        f.state.settings.dnsYaml = 'proxy-server-nameserver: [https://223.5.5.5/dns-query]';
        await f.state.reapply();
        expect(runningPsn(), ['https://223.5.5.5/dns-query']);
        f.state.dnsProbeOverride = (h) async {
          probing.complete();
          await probed.future;
          return DnsProbeResult(
            host: h,
            systemIps: const ['198.18.0.1'],
            systemError: false,
            cnDohIps: const ['198.18.0.1'],
            overseasDohIps: const ['93.184.215.14'],
            overseasDohReachable: true,
          );
        };
        final shown = <DnsAdvisory>[];
        f.state.dnsAdvisories.listen(shown.add);
        return shown;
      }

      test('round 5: custom DNS, nothing interferes: the advisory is shown', () async {
        final shown = await customDnsAdvised();
        final t = f.state.testOne('D-socks');
        await probing.future;
        probed.complete();
        await t;
        await Future<void>.delayed(Duration.zero); // the broadcast stream delivers
        expect(shown.map((a) => a.host), ['d.example.com']);
      });

      test('round 5, P2-02 A and E: the user switches to B during the probe: no advisory about A', () async {
        final shown = await customDnsAdvised();
        final t = f.state.testOne('D-socks');
        await probing.future;
        await f.state.setActive(sub);
        final reloads = core.targets.length;
        final dns = f.state.settings.dnsYaml;
        probed.complete();
        await t;
        await Future<void>.delayed(Duration.zero);
        expect(shown, isEmpty);
        expect(f.state.settings.dnsYaml, dns);
        expect(core.targets.length, reloads, reason: 'B untouched');
        expect(applier.serving?.profileId, sub);
      });

      test('round 5, P2-02 B: the user changes the DNS setting during the probe: no advisory on the old one', () async {
        final shown = await customDnsAdvised();
        final t = f.state.testOne('D-socks');
        await probing.future;
        f.state.settings.dnsYaml = mine;
        probed.complete();
        await t;
        await Future<void>.delayed(Duration.zero);
        expect(shown, isEmpty);
        expect(f.state.settings.dnsYaml, mine);
      });

      test('round 5, P2-02 C: the diagnosed node is edited, refused, A restored: no advisory about the edit', () async {
        final shown = await customDnsAdvised();
        final d = (await repo.nodesOf(lib)).firstWhere((n) => n.upstreamName == 'D-socks');
        final t = f.state.testOne('D-socks');
        await probing.future;
        final row = applier.serving!.rowId;
        core.failReloads = 1;
        await f.state.change(
          () => repo.saveNodeSpec(d.id, {
            ...jsonDecode(d.mihomoSpec!) as Map<String, Object?>,
            'server': 'd2.example.com',
          }),
        );
        expect(applier.serving?.rowId, row);
        probed.complete();
        await t;
        await Future<void>.delayed(Duration.zero);
        expect(shown, isEmpty);
      });

      test('round 5, F: a node stored otherwise than deployed is not diagnosed at all', () async {
        final d = (await repo.nodesOf(lib)).firstWhere((n) => n.upstreamName == 'D-socks');
        core.failReloads = 1;
        await f.state.change(
          () => repo.saveNodeSpec(d.id, {
            ...jsonDecode(d.mihomoSpec!) as Map<String, Object?>,
            'server': 'd2.example.com',
          }),
        );
        await f.state.reloadNodeIndex();
        await f.state.testOne('D-socks');
        expect(probing.isCompleted, isFalse, reason: 'no probe of d2 (stored) for a result about d (deployed)');
        expect(f.state.settings.dnsYaml, isNull);
      });

      // ---------------------------------------------------------- round 6

      /// Advisories and notices the diagnosis shows.
      (List<DnsAdvisory>, List<String>) shown() {
        final advisories = <DnsAdvisory>[], notices = <String>[];
        f.state.dnsAdvisories.listen(advisories.add);
        f.state.notices.listen(notices.add);
        return (advisories, notices);
      }

      test(
        'round 6, P2-01: the trial, the restore of A and the way back are refused: unknown, nothing claimed',
        () async {
          final (advisories, notices) = shown();
          answers.add(() async => 60); // would pass for a recovery if asked
          final t = f.state.testOne('D-socks');
          await probing.future;
          final attempts = applier.attemptSeq;
          core.failReloads = 3; // the trial, the restore of A, the way back (nothing to restore after it)
          probed.complete();
          await t;
          await Future<void>.delayed(Duration.zero);
          expect(applier.serving, isNull, reason: 'what runs is unknown');
          expect(f.state.api, isNotNull, reason: 'the stale controller is still attached');
          expect(applier.attemptSeq - attempts, 2, reason: 'the trial and its way back; no other preset tried');
          expect(f.state.settings.dnsYaml, isNull, reason: 'the user setting');
          expect(dTests, 1, reason: 'no test through what is unknown');
          expect(advisories, isEmpty);
          expect(notices.where((n) => n.contains('DoH')), isEmpty, reason: 'not reported as recovered');
          expect(f.state.delays['D-socks'], -1);
        },
      );

      /// A node on a commercial VPN host that fails; the probe finds UDP/53
      /// hijacked with overseas DoH blocked: a mainland DoH trial, then an
      /// advisory if the trial does not recover it. [refused] reloads from
      /// the trial on are refused.
      Future<List<DnsAdvisory>> vpnDiagnosed({required int refused}) async {
        await library([
          NodeInput({'name': 'V-socks', 'type': 'socks5', 'server': 'hk1.nordvpn.com', 'port': 1080}),
        ]);
        await f.state.reapply();
        f.mihomo.onDelay = (name) async => name == 'V-socks' ? null : 50;
        f.state.dnsProbeOverride = (h) async {
          core.failReloads = refused;
          return DnsProbeResult(
            host: h,
            systemIps: const ['198.18.0.1'],
            systemError: false,
            cnDohIps: const ['104.16.0.1'],
            overseasDohIps: const [],
            overseasDohReachable: false,
          );
        };
        final (advisories, _) = shown();
        final attempts = applier.attemptSeq;
        await f.state.testOne('V-socks');
        await Future<void>.delayed(Duration.zero);
        expect(applier.attemptSeq - attempts, 2, reason: 'the trial and its way back');
        expect(f.state.settings.dnsYaml, isNull);
        return advisories;
      }

      test('round 6, P2-01: a VPN host the trial does not recover: the advisory is shown', () async {
        final advisories = await vpnDiagnosed(refused: 0);
        expect(advisories.map((a) => a.host), ['hk1.nordvpn.com']);
        expect(applier.serving, isNotNull);
      });

      test('round 6, P2-01: the same, every reload refused: no advisory about what is unknown', () async {
        final advisories = await vpnDiagnosed(refused: 3);
        expect(applier.serving, isNull);
        expect(advisories, isEmpty);
      });

      test(
        'round 6, P2-01: the trial runs but no controller attaches: the user setting and the core come back',
        () async {
          final (_, notices) = shown();
          core
            ..failAttach = true
            ..failAttachOn = trialPsn
            ..noEndpoint = true;
          answers.add(() async => 60);
          final t = f.state.testOne('D-socks');
          await probing.future;
          probed.complete();
          await t;
          await Future<void>.delayed(Duration.zero);
          expect(core.failAttach, isFalse, reason: 'the trial ran and its controller was not found');
          expect(f.state.settings.dnsYaml, isNull);
          expect(runningPsn(), ['system'], reason: 'no trial setting left running');
          expect(applier.serving?.yaml, core.loaded);
          expect(f.state.api, isNotNull);
          expect(notices.where((n) => n.contains('DoH')), isEmpty);
          expect(f.state.delays['D-socks'], isNot(60));
        },
      );

      test(
        'round 6, P2-01: an adopted core, an attempt on it fails during the test: the result is about nothing known',
        () async {
          applier.forgetServing();
          final inTest = Completer<void>(), answer = Completer<void>();
          answers[0] = () async {
            inTest.complete();
            await answer.future;
            return null;
          };
          final t = f.state.testOne('D-socks');
          await inTest.future;
          final api = f.state.api;
          core.failReloads = 1;
          await f.state.reapply();
          expect(applier.serving, isNull, reason: 'nothing to restore: what runs is unknown');
          expect(f.state.api, same(api), reason: 'the same controller, on something else');
          answer.complete();
          await t;
          expect(f.state.delays.containsKey('D-socks'), isFalse, reason: 'not recorded for what runs now');
          expect(probing.isCompleted, isFalse, reason: 'not diagnosed');
        },
      );

      test('round 6, P2-02 E: the test URL changes during the probe: the trial tests as the failure was', () async {
        final how = (f.state.settings.testUrl, '${f.state.settings.testTimeoutMs}');
        answers.add(() async => 60);
        f.mihomo.delayAsks.clear();
        final t = f.state.testOne('D-socks');
        await probing.future;
        f.state.settings
          ..testUrl = 'http://changed.example.com/204'
          ..testTimeoutMs = 1234;
        probed.complete();
        await t;
        expect(f.state.settings.dnsYaml, contains(trialPsn));
        expect(f.state.delays['D-socks'], 60);
        expect(
          [
            for (final a in f.mihomo.delayAsks)
              if (a.name == 'D-socks') (a.url, a.timeout),
          ],
          [how, how],
        );
      });

      // ---------------------------------------------------------- round 7

      /// D-socks fails on A; the probe finds UDP/53 hijacked and the guard
      /// deploys the overseas DoH preset. That reload waits inside the core
      /// until [during] has run (the user acting meanwhile); [refused]
      /// reloads from the trial on are refused. What the diagnosis showed
      /// and how many attempts it made are returned.
      Future<({List<DnsAdvisory> advisories, List<String> notices, int attempts})> trialHeld({
        required FutureOr<void> Function() during,
        int refused = 0,
      }) async {
        final (advisories, notices) = shown();
        answers.add(() async => 60); // would pass for a recovery if asked
        final entered = Completer<void>(), go = Completer<void>();
        final t = f.state.testOne('D-socks');
        await probing.future;
        final attempts = applier.attemptSeq;
        core.beforeReload = () {
          core.failReloads = refused;
          entered.complete();
          return go.future;
        };
        probed.complete();
        await entered.future;
        expect(f.state.settings.dnsYaml, contains(trialPsn), reason: 'the trial is deploying');
        expect(f.state.busy, isTrue, reason: 'its _apply has not finished');
        await during();
        go.complete();
        await t;
        await Future<void>.delayed(Duration.zero);
        return (advisories: advisories, notices: notices, attempts: applier.attemptSeq - attempts);
      }

      /// The user's values, each other than the setting before the trial.
      final users = {
        'a custom proxy-server-nameserver': mine,
        'the mainland DoH preset': 'proxy-server-nameserver: [https://223.5.5.5/dns-query, https://doh.pub/dns-query]',
        'a full DNS section': 'enable: true\nnameserver: [https://8.8.8.8/dns-query]',
      };

      for (final MapEntry(key: what, value: user) in users.entries) {
        test('round 7, A and D: the user sets $what while the trial reloads: theirs, nothing put back', () async {
          final rowA = applier.serving!.rowId;
          final r = await trialHeld(during: () => f.state.settings.dnsYaml = user);
          expect(f.state.settings.dnsYaml, user, reason: 'never put back to the snapshot');
          expect(r.attempts, 1, reason: 'the trial only: no way back over the user\'s setting, no other preset');
          expect(applier.serving?.rowId, isNot(rowA), reason: 'the trial deployed and is what runs');
          expect(applier.serving?.yaml, core.loaded);
          expect(
            runningPsn(),
            contains(trialPsn),
            reason: 'as deployed; the user\'s setting applies on their next apply',
          );
          expect(dTests, 1, reason: 'no recovery test for a trial no longer owned');
          expect(r.notices.where((n) => n.contains('DoH')), isEmpty, reason: 'not reported as fixed');
          expect(r.advisories, isEmpty);
        });
      }

      test('round 7, B: the trial reload is refused, nobody interferes: the setting and A come back', () async {
        final rowA = applier.serving!.rowId;
        final r = await trialHeld(during: () {}, refused: 1);
        expect(f.state.settings.dnsYaml, isNull, reason: 'the setting before the trial');
        expect(applier.serving?.rowId, rowA, reason: 'A restored');
        expect(applier.serving?.yaml, core.loaded);
        expect(runningPsn(), ['system'], reason: 'the setting and the core agree');
        expect(r.attempts, 1, reason: 'A restored by the attempt: nothing to compensate');
        expect(r.notices.where((n) => n.contains('DoH')), isEmpty);
      });

      test('round 7, B: the trial runs but does not recover, nobody interferes: the way back restores both', () async {
        final (_, notices) = shown();
        final t = f.state.testOne('D-socks');
        await probing.future;
        final attempts = applier.attemptSeq;
        probed.complete();
        await t;
        expect(f.state.settings.dnsYaml, isNull);
        expect(runningPsn(), ['system']);
        expect(applier.serving?.yaml, core.loaded);
        expect(applier.attemptSeq - attempts, 2, reason: 'the trial and the way back');
        expect(notices.where((n) => n.contains('DoH')), isEmpty);
      });

      test('round 7, C: the user sets the DNS while the refused trial reloads, A restored: theirs', () async {
        final rowA = applier.serving!.rowId;
        final r = await trialHeld(during: () => f.state.settings.dnsYaml = mine, refused: 1);
        expect(f.state.settings.dnsYaml, mine);
        expect(applier.serving?.rowId, rowA, reason: 'A, as the attempt restored it');
        expect(runningPsn(), ['system']);
        expect(r.attempts, 1, reason: 'no other preset, no compensation');
        expect(r.notices.where((n) => n.contains('DoH')), isEmpty);
        expect(r.advisories, isEmpty);
      });

      // ---------------------------------------------------------- round 8

      test('round 8: the user saves a DNS while the trial reloads, as DnsTunPage does: theirs is what runs', () async {
        List<String> psnOf(String yaml) => [
          for (final x in ((configOf(yaml)['dns'] as Map)['proxy-server-nameserver'] as List)) '$x',
        ];
        final before = core.reloaded.length;
        late Future<void> saved;
        final r = await trialHeld(
          during: () {
            // DnsTunPage._saveDns: the setting, then AppState.reapply,
            // which waits in the queue behind the trial.
            f.state.settings.dnsYaml = mine;
            saved = f.state.reapply();
          },
        );
        await saved;
        await Future<void>.delayed(Duration.zero);
        final loads = [for (final y in core.reloaded.skip(before)) psnOf(y)];
        expect(loads, hasLength(2), reason: 'the trial, then the user\'s apply; no compensation');
        expect(loads.first, contains(trialPsn), reason: 'the automatic trial');
        expect(loads.last, ['https://9.9.9.9/dns-query'], reason: 'the user\'s apply, after it');
        expect(f.state.settings.dnsYaml, mine);
        expect(runningPsn(), ['https://9.9.9.9/dns-query'], reason: 'the core runs the user\'s setting');
        expect(applier.serving?.yaml, core.loaded);
        expect(f.state.lastError, isNull, reason: 'the user\'s apply completed');
        expect(f.state.busy, isFalse);
        expect(r.notices.where((n) => n.contains('DoH')), isEmpty, reason: 'no repair reported');
        expect(r.advisories, isEmpty);
        expect(dTests, 1, reason: 'no recovery test of the trial');
      });

      test('round 7, C: the same, and the restore of A refused too: unknown, theirs, nothing claimed', () async {
        final r = await trialHeld(during: () => f.state.settings.dnsYaml = mine, refused: 2);
        expect(f.state.settings.dnsYaml, mine);
        expect(applier.serving, isNull, reason: 'what runs is unknown');
        expect(r.attempts, 1, reason: 'no deployment over the user\'s setting, no other preset');
        expect(dTests, 1);
        expect(r.notices.where((n) => n.contains('DoH')), isEmpty, reason: 'not reported as recovered');
        expect(r.advisories, isEmpty);
      });
    });

    test('a failed rollback is reported with the failure, never dropped', () async {
      final [r] = await library([dual(realityTcp)]);
      final cands = {'R-reality': (await repo.node(r))!};
      Object? thrown;
      try {
        await tryOnXray(
          cands,
          setEngine: repo.setEngine,
          serving: () => applier.serving,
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

    test('audit P2-02: what to do offers only a backend that can run the node now', () async {
      final [both, only, mihomoNode] = await library([
        dual(realityTcp, engine: 'xray'),
        xrayOnly(vlessKcp, engine: 'mihomo'),
        NodeInput({...mihomoOnly().spec, 'name': 'M-xray'}, engine: 'xray'),
      ]);
      Future<String> action(int id, {bool plugin = true}) async =>
          (engineRun((await repo.node(id))!, xrayPlugin: plugin) as EngineBlocked).issue.action;

      // Both engines able, the plugin missing: mihomo is offered.
      expect(await action(both, plugin: false), '安装带 Xray 插件的版本，或把节点改为 mihomo 运行');
      // Only Xray able: never mihomo; with the plugin missing, nothing runs it.
      expect(await action(only), '把节点改为 Xray 或自动运行');
      expect(await action(only, plugin: false), '现在没有后端能运行这个节点：安装带 Xray 插件的版本，再把节点改为 Xray 或自动运行');
      // Locked to Xray, only mihomo able: mihomo is offered.
      expect(await action(mihomoNode), '把节点改为 mihomo 或自动运行，或改回 Xray 支持的参数');
      // An Xray-only node with the plugin missing on the auto engine.
      await repo.setEngine(only, engineAuto);
      expect(await action(only, plugin: false), '安装带 Xray 插件的版本：只有 Xray 能运行这个节点');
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
