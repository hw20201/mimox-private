import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/auto_engine.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/app/runtime_facts.dart' show Deployment;
import 'package:mimox/app/xray_ports.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/engine_policy.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/xray.dart';

import 'm3_test.dart' show TestCore, hasCore;
import '../domain/xray_test.dart' show xrayLinks;

/// M4 (SPEC §6.4, §3.10, F-IMP-6, F-PRX-12) on the data side.
void main() {
  late AppDb db;
  late ProfileRepo repo;
  late ConfigApplier applier;
  late Directory tmp;
  late int lib;

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('mimox-m4-');
    final core = TestCore();
    repo = ProfileRepo(db, tmp, validator: core.validate);
    applier = ConfigApplier(repo, core, tmp);
    lib = await repo.libraryId();
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  /// What AppState.confirmImport stores for an import preview.
  Future<List<int>> importText(String text) => repo.addNodesToLibrary([
        for (final i in analyzeImport(text)) ...[
          if (i.kind == ImportKind.node) NodeInput(i.node!, xray: i.xray, xrayOnly: i.xrayOnly),
          if (i.kind == ImportKind.xrayJson)
            for (final n in i.xrayJson!.nodes)
              NodeInput(n.mihomo ?? xraySummary(n.outbound, name: n.name), xray: n.outbound, xrayOnly: n.mihomo == null, engine: engineAutoXray),
        ],
      ]);

  Map<String, Object?> pluginOf(String yaml) => Map<String, Object?>.from(tryLoadYamlMap(yaml)![xrayPluginKey] as Map);

  test('Xray JSON: outbounds land in the library on Xray; Xray-only ones have no mihomo spec', () async {
    final cfg = {
      'routing': {'rules': []},
      'outbounds': [
        {'tag': 'Reality 东京', ...xrayOutboundFromLink(xrayLinks[0])},
        {'tag': 'mKCP', ...xrayOutboundFromLink(xrayLinks.last)},
        {'tag': 'direct', 'protocol': 'freedom'},
      ],
    };
    final ids = await importText(jsonEncode(cfg));
    expect(ids, hasLength(2));
    final dual = (await repo.node(ids[0]))!;
    final only = (await repo.node(ids[1]))!;
    expect(dual.upstreamName, 'Reality 东京');
    expect(dual.engine, engineAutoXray);
    expect(runsOnXray(dual), isTrue);
    expect(dual.mihomoSpec, isNotNull);
    expect(dual.caps & NodeCaps.runMihomo, NodeCaps.runMihomo);
    expect(dual.caps & NodeCaps.runXray, NodeCaps.runXray);
    expect(only.mihomoSpec, isNull);
    expect(only.engine, engineAutoXray);
    expect(runsOnXray(only), isTrue);
    expect(only.caps & NodeCaps.runMihomo, 0);
    expect(only.caps & NodeCaps.editable, 0);
    expect(repo.effectiveSpec(only)['server'], 'a.example.com');

    // Both are library members and run through the plugin.
    expect(await repo.libraryPickIds(), ids);
    final out = await applier.build(lib);
    expect(out.ok, isTrue, reason: '${out.layer}: ${out.error}');
    final gen = out.gen!;
    expect(gen.xrayNodeIds, ids.toSet());
    final plug = pluginOf(gen.yaml!);
    expect(plug['outbounds'], hasLength(2));
    final proxies = tryLoadYamlMap(gen.yaml!)!['proxies'] as List;
    expect([for (final p in proxies) (p as Map)['type']], ['socks5', 'socks5']);
    if (hasCore) expect(await TestCore().validate(gen.yaml!), isNull);

    // Importing the same config again does not duplicate the nodes.
    expect(await importText(jsonEncode(cfg)), ids);
  });

  test('F-PRX-12: switching engines changes only what runs the node', () async {
    final ids = await importText('${xrayLinks[0]}\n${xrayLinks[5]}');
    expect([for (final id in ids) (await repo.node(id))!.engine], [engineAuto, engineAuto]);
    var gen = (await applier.build(lib)).gen!;
    expect(gen.xrayPlugin, isNull);
    expect(tryLoadYamlMap(gen.yaml!)!.containsKey(xrayPluginKey), isFalse);

    await repo.setEngine(ids[0], 'xray');
    gen = (await applier.build(lib)).gen!;
    expect(gen.xrayNodeIds, {ids[0]});
    final proxies = tryLoadYamlMap(gen.yaml!)!['proxies'] as List;
    expect((proxies[0] as Map)['type'], 'socks5');
    expect((proxies[0] as Map)['name'], 'reality-vision');
    expect((proxies[1] as Map)['type'], 'trojan');
    if (hasCore) expect(await TestCore().validate(gen.yaml!), isNull);

    // Same nodes, same endpoints: re-applying leaves the plugin config as is.
    final again = (await applier.build(lib)).gen!;
    expect(jsonEncode(again.xrayPlugin), jsonEncode(gen.xrayPlugin));

    await repo.setEngine(ids[0], 'mihomo');
    gen = (await applier.build(lib)).gen!;
    expect(gen.xrayPlugin, isNull);
  });

  test('F-IMP-8: 仅导入 keeps own nodes out of the node library', () async {
    final only = await repo.addNodesToLibrary([NodeInput(parseShareLink(xrayLinks[5]))], pick: false);
    expect(await repo.libraryPickIds(), isNot(contains(only.single)));
    expect((await repo.nodesOf(lib)).map((n) => n.id), contains(only.single));
    final both = await repo.addNodesToLibrary([NodeInput(parseShareLink(xrayLinks[7]))]);
    expect(await repo.libraryPickIds(), [both.single]);
  });

  test('F-PRX-12 auto: xhttp runs on Xray up front, others on mihomo; a user choice wins', () async {
    final ids = await importText('${xrayLinks[0]}\n${xrayLinks[1]}');
    final tcp = (await repo.node(ids[0]))!;
    final xhttp = (await repo.node(ids[1]))!;
    expect([tcp.engine, xhttp.engine], [engineAuto, engineAuto]);
    expect(runsOnXray(tcp), isFalse);
    expect(runsOnXray(xhttp), isTrue);
    expect((await applier.build(lib)).gen!.xrayNodeIds, {ids[1]});

    await repo.setEngine(ids[1], 'mihomo');
    expect(runsOnXray((await repo.node(ids[1]))!), isFalse);
    expect((await applier.build(lib)).gen!.xrayPlugin, isNull);
  });

  test('F-PRX-12 auto fallback: a node mihomo cannot reach moves to Xray only if Xray reaches it', () async {
    final ids = await importText('${xrayLinks[0]}\n${xrayLinks[5]}\n${xrayLinks[7]}');
    final byName = {for (final id in ids) (await repo.node(id))!.upstreamName: (await repo.node(id))!};
    expect(byName.keys, ['reality-vision', 'trojan-tls', 'ss']);
    final tried = <int, DateTime>{};
    final cands = xrayRetryCandidates(['reality-vision', 'trojan-tls', 'GLOBAL'], byName, tried);
    expect(cands.keys, ['reality-vision', 'trojan-tls']);

    var applies = 0;
    // Each build stands for a deployment that runs what it generated.
    Deployment? built;
    final ok = await tryOnXray(
      cands,
      setEngine: repo.setEngine,
      serving: () => built,
      reapply: () async {
        applies++;
        final gen = (await applier.build(lib)).gen;
        if (gen == null || !gen.ok) return 'not built';
        built = Deployment(
            rowId: applies, profileId: lib, contentHash: '', yaml: gen.yaml!, xrayNodeIds: gen.xrayNodeIds);
        return null;
      },
      // Xray reaches reality-vision but not trojan-tls.
      delay: (name) async => name == 'reality-vision' ? 180 : null,
    );
    expect(ok.onXray, {'reality-vision': 180});
    expect(ok.onMihomo, isEmpty);
    expect(applies, 2); // once to try, once to move trojan-tls back
    expect((await repo.node(ids[0]))!.engine, engineAutoXray);
    expect((await repo.node(ids[1]))!.engine, engineAuto);
    expect((await applier.build(lib)).gen!.xrayNodeIds, {ids[0]});

    // A node tried recently, pinned by the user, or already on Xray is left alone.
    final now = DateTime.now();
    tried[ids[1]] = now;
    await repo.setEngine(ids[2], 'mihomo');
    final fresh = {for (final id in ids) (await repo.node(id))!.upstreamName: (await repo.node(id))!};
    expect(xrayRetryCandidates(['reality-vision', 'trojan-tls', 'ss'], fresh, tried, now: now), isEmpty);
    expect(xrayRetryCandidates(['trojan-tls'], fresh, tried, now: now.add(const Duration(minutes: 31))).keys, ['trojan-tls']);
  });

  test('editing a node rebuilds its Xray outbound, so both engines run the same node', () async {
    final id = (await importText(xrayLinks[5])).single;
    final spec = repo.effectiveSpec((await repo.node(id))!);
    await repo.saveNodeSpec(id, {...spec, 'server': 'b.example.com'});
    final o = xrayOf((await repo.node(id))!)!;
    expect(((o['settings'] as Map)['servers'] as List).single['address'], 'b.example.com');

    // A subscription node: the user's patch reaches the plugin too.
    final body = base64.encode(utf8.encode('${xrayLinks[6]}\n${xrayLinks[1]}\n'));
    final sub = await repo.createSubscription(url: 'https://air.example/sub2', name: 'x');
    await repo.applySubscriptionContent(sub, FetchResult(body: body));
    final [ws, xhttp] = await repo.nodesOf(sub);
    await repo.setEngine(ws.id, 'xray');
    await repo.saveNodeSpec(ws.id, {...repo.effectiveSpec(ws), 'server': 'c.example.com'});
    final run = repo.xrayToRun((await repo.node(ws.id))!)!;
    expect(((run['settings'] as Map)['servers'] as List).single['address'], 'c.example.com');

    // xhttp with extra settings does not fit mihomo's map without loss: the
    // subscription's outbound keeps running on Xray.
    await repo.saveNodeSpec(xhttp.id, {...repo.effectiveSpec(xhttp), 'udp': false});
    expect(repo.xrayToRun((await repo.node(xhttp.id))!), xrayOf(xhttp));
  });

  test('subscription links carry Xray outbounds; the engine choice survives updates', () async {
    final body = base64.encode(utf8.encode('${xrayLinks[0]}\n${xrayLinks[5]}\n'));
    final sub = await repo.createSubscription(url: 'https://air.example/sub', name: '机场');
    await repo.applySubscriptionContent(sub, FetchResult(body: body));
    var nodes = await repo.nodesOf(sub);
    expect(nodes, hasLength(2));
    expect(nodes.every((n) => n.xrayOutbound != null && n.caps & NodeCaps.runXray != 0), isTrue);
    await repo.setEngine(nodes[0].id, 'xray');

    // The airport changes the reality short id: same node, new outbound.
    final changed = xrayLinks[0].replaceAll('sid=6ba85179e30d4fc2', 'sid=abcd');
    await repo.applySubscriptionContent(sub, FetchResult(body: base64.encode(utf8.encode('$changed\n${xrayLinks[5]}\n'))));
    nodes = await repo.nodesOf(sub);
    expect(nodes[0].engine, 'xray');
    expect(nodes[0].xrayOutbound, contains('abcd'));

    // A Clash YAML node has no Xray outbound, but a lossless one can be made.
    final clash = clashProfileFromMap(tryLoadYamlMap(
        'proxies:\n  - {name: t, type: trojan, server: t.example.com, port: 443, password: p, sni: t.example.com}\n')!);
    final o = xrayOutboundFromMihomo(clash.proxies.single)!;
    expect(o['protocol'], 'trojan');
    expect(((o['streamSettings'] as Map)['tlsSettings'] as Map)['serverName'], 't.example.com');
  });

  test('an Xray outbound edited as JSON replaces only what the plugin runs', () async {
    final id = (await importText(xrayLinks.last)).single;
    final o = xrayOf((await repo.node(id))!)!;
    final edited = {...o, 'mux': {'enabled': true, 'concurrency': 4}};
    await repo.saveXrayOutbound(id, edited);
    final n = (await repo.node(id))!;
    expect(xrayOf(n)!['mux'], {'enabled': true, 'concurrency': 4});
    expect(n.mihomoSpec, isNull);
  });

  test('saved choices travel with the config, so the core starts on them', () async {
    final ids = await importText('${xrayLinks[0]}' '\n' '${xrayLinks[5]}' '\n' '${xrayLinks[7]}');
    final gen = (await applier.build(lib)).gen!;
    final sel = [
      for (final g in gen.config['proxy-groups'] as List)
        if ((g as Map)['type'] == 'select' && (g['proxies'] as List).contains('ss')) '${g['name']}',
    ].first;
    expect(await applier.selectionsFor(lib, gen), isEmpty);
    await repo.saveSelection(lib, sel, NodeRef(ids[2]));
    await repo.saveSelection(lib, 'no such group', NodeRef(ids[0]));
    final map = await applier.selectionsFor(lib, gen);
    expect(map, {sel: 'ss'});
    final yaml = withSelections(gen.yaml!, map);
    expect(tryLoadYamlMap(yaml)![selectKey], {sel: 'ss'});
    if (hasCore) expect(await TestCore().validate(yaml), isNull);
    // Overrides cannot inject their own choices: the key is managed.
    expect(managedKeys, contains(selectKey));
  });

  test('XrayPorts: stable per node, distinct, reset forgets', () async {
    final p = XrayPorts();
    final a = await p.forNodes([1, 2, 3]);
    final b = await p.forNodes([3, 2, 1]);
    expect(a[1]!.port, b[1]!.port);
    expect(a[1]!.pass, b[1]!.pass);
    expect({for (final e in a.values) e.port}, hasLength(3));
    expect(a[1]!.pass.length, 32);
    p.reset();
    final c = await p.forNodes([1]);
    expect(c[1]!.pass, isNot(a[1]!.pass));
  });

  test('M2-3: XrayPorts retains serving and rollbackable deployments, never reuses rollbackable for re-added id, recycles once superseded',
      () async {
    final p = XrayPorts();
    // Deployment 1 serves node 10.
    final dep1 = await p.forNodes([10]);
    p.commitDeployment(1, dep1);
    expect(p.servingDeploymentId, 1);
    expect(p.rollbackableDeploymentId, isNull);
    expect(p.nodeAt(dep1[10]!.port), 10);

    // Identical re-apply reuses serving binding without changing port or credentials.
    final same = await p.forNodes([10]);
    expect(same[10]!.port, dep1[10]!.port);
    expect(same[10]!.user, dep1[10]!.user);
    expect(same[10]!.pass, dep1[10]!.pass);

    // Failed candidate with node 20 discards node 20 while preserving deployment 1.
    final candFail = await p.forNodes([10, 20]);
    expect(candFail[10]!.port, dep1[10]!.port);
    expect(p.nodeAt(candFail[20]!.port), 20);
    p.discardCandidate([10, 20]);
    expect(p.nodeAt(candFail[20]!.port), isNull);
    expect(p.nodeAt(dep1[10]!.port), 10);

    // Deployment 2 deletes node 10 (serves {}): deployment 1 stays rollbackable.
    p.commitDeployment(2, const {}, previousRowId: 1);
    expect(p.servingDeploymentId, 2);
    expect(p.rollbackableDeploymentId, 1);
    expect(p.nodeAt(dep1[10]!.port), 10, reason: 'rollbackable deployment 1 still owns its port');

    // Re-adding node 10 (even with the SAME node id!) must NOT reuse rollbackable deployment 1's binding.
    final dep3 = await p.forNodes([10]);
    expect(dep3[10]!.port, isNot(dep1[10]!.port));
    expect(dep3[10]!.user, isNot(dep1[10]!.user));
    expect(dep3[10]!.pass, isNot(dep1[10]!.pass));

    // Committing deployment 3 makes deployment 2 rollbackable and recycles deployment 1.
    p.commitDeployment(3, dep3, previousRowId: 2);
    expect(p.servingDeploymentId, 3);
    expect(p.rollbackableDeploymentId, 2);
    expect(p.nodeAt(dep1[10]!.port), isNull, reason: 'deployment 1 recycled once neither serving nor rollbackable');
    expect(p.nodeAt(dep3[10]!.port), 10);
  });
}
