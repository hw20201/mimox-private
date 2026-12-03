// M2-ENG-01 round 11 (P2-01): an Xray-only node has its Xray outbound. The
// invariant is held where nodes are written (NodeInput); a record stored
// with neither spec before that is refused by name, never deployed, never
// a crash. Real Drift database (in memory), real generator.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/domain/engine_policy.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/xray.dart';

void main() {
  late AppDb db;
  late ProfileRepo repo;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('mimox-xray-only-');
    db = AppDb(NativeDatabase.memory());
    repo = ProfileRepo(db, dir);
    addTearDown(() async {
      await db.close();
      if (dir.existsSync()) await dir.delete(recursive: true);
    });
  });

  final vless = <String, Object?>{
    'name': 'V',
    'type': 'vless',
    'server': 'v.example',
    'port': 443,
    'uuid': 'b831381d-6324-4d53-ad4f-8cda48b30811',
    'tls': true,
    'servername': 'v.example',
  };
  final outbound = xrayOutboundFromMihomo(vless)!;
  Future<int> nodeCount() async => (await db.select(db.nodes).get()).length;
  List<Object?> proxyNames(GenResult r) => [
    for (final p in (r.config['proxies'] as List? ?? const [])) (p as Map)['name'],
  ];

  test('NodeInput refuses an Xray-only node without its outbound; nothing reaches the database', () async {
    expect(() => NodeInput(xraySummary(outbound, name: 'X'), xrayOnly: true), throwsA(isA<ArgumentError>()));
    await expectLater(
      () async => repo.addNodesToLibrary([NodeInput(xraySummary(outbound, name: 'X'), xrayOnly: true)]),
      throwsA(isA<ArgumentError>()),
    );
    expect(await nodeCount(), 0);
  });

  test('a valid Xray-only node is stored with its outbound and runs on Xray', () async {
    final [id] = await repo.addNodesToLibrary([
      NodeInput(
        xraySummary(outbound, name: 'X-only'),
        xray: outbound,
        xrayOnly: true,
        engine: engineAutoXray,
      ),
    ]);
    final n = (await repo.node(id))!;
    expect(n.mihomoSpec, isNull);
    expect(n.xrayOutbound, isNotNull);
    expect(engineRun(n), isA<OnXray>());
    final r = generateConfig(await repo.buildGenInput(await repo.libraryId()));
    expect(r.ok, isTrue, reason: '${r.errors}');
    expect(proxyNames(r), contains('X-only'));
  });

  test('a record stored with neither spec: no crash, refused by name, not deployed', () async {
    final lib = await repo.libraryId();
    final [good] = await repo.addToLibrary([vless]);
    // As a version before round 11 could store it: Xray-only without its outbound.
    final legacy = await db
        .into(db.nodes)
        .insert(
          NodesCompanion.insert(
            ownerProfile: lib,
            source: 'user',
            type: 'vless',
            upstreamName: 'Legacy',
            fpFull: 'legacy-full',
            fpCore: 'legacy-core',
            engine: const Value(engineAutoXray),
          ),
        );
    await repo.setLibraryPicks([good, legacy]);
    final n = (await repo.node(legacy))!;
    expect(n.mihomoSpec, isNull);
    expect(n.xrayOutbound, isNull);

    expect(repo.effectiveSpec(n), {'name': 'Legacy', 'type': 'vless'}, reason: 'shown, not a crash');
    final run = engineRun(n);
    expect(run, isA<EngineBlocked>());
    expect((run as EngineBlocked).issue.code, EngineIssueCode.noRunnableBackend);

    final input = await repo.buildGenInput(lib);
    expect(input.nodes.map((g) => g.id), contains(legacy), reason: 'passed on to be named, not left out unseen');
    final r = generateConfig(input);
    expect(r.ok, isFalse, reason: 'never deployed');
    expect(r.engineIssues.single.nodeId, legacy);
    expect(r.errors.map((e) => e.message).join('\n'), contains('Legacy'));
    expect(proxyNames(r), isNot(contains('Legacy')));
    expect(proxyNames(r), contains('V'), reason: 'the valid node is still written');
  });

  // ------------------------------------------------------------- round 12
  // An Xray-only node's identity is its whole outbound: imported, planned
  // on refresh (the shadow preflight and the write transaction) and stored
  // after a match by the same NodeInput.fingerprint.

  /// An mKCP VLESS outbound (mihomo cannot run it: Xray-only). Only [seed]
  /// (a transport parameter) differs between nodes; server, port and
  /// account are shared, so their summaries are the same.
  Map<String, Object?> kcp(String seed) => {
    'protocol': 'vless',
    'settings': {
      'vnext': [
        {
          'address': 'k.example',
          'port': 443,
          'users': [
            {'id': 'b831381d-6324-4d53-ad4f-8cda48b30811', 'encryption': 'none'},
          ],
        },
      ],
    },
    'streamSettings': {
      'network': 'kcp',
      'kcpSettings': {
        'seed': seed,
        'header': {'type': 'none'},
      },
    },
  };
  String xrayJson(List<(String, String)> nodes) => jsonEncode({
    'outbounds': [
      for (final (name, seed) in nodes) {'tag': name, ...kcp(seed)},
    ],
  });
  Future<int> subscription() => repo.createSubscription(url: 'https://sub.example/x');
  Future<void> refresh(int sub, String body) => repo.applySubscriptionContent(sub, FetchResult(body: body));
  Future<List<Node>> nodesOf(int sub) => repo.nodesOf(sub);

  /// The last refresh's shadow: preflight and transaction matched alike.
  void sameIdentities() {
    final s = repo.refreshShadows.last;
    expect(s.error, isNull);
    expect(s.preflight, isNotNull);
    expect(s.actual, isNotNull);
    expect(s.identityDifferences, isEmpty);
    expect(s.preflight!.matched, s.actual!.matched);
    expect(s.preflight!.inserted.keys, s.actual!.inserted.keys);
  }

  test('A: an imported Xray-only node is stored with its outbound; its full fingerprint is the outbound\'s', () async {
    final sub = await subscription();
    await refresh(sub, xrayJson([('K', 's1')]));
    final n = (await nodesOf(sub)).single;
    expect(n.mihomoSpec, isNull);
    expect(jsonDecode(n.xrayOutbound!), kcp('s1'));
    expect(n.fpFull, xrayHash(kcp('s1')));
  });

  test('B: the same subscription again: same node, same outbound, full fingerprint kept', () async {
    final sub = await subscription();
    await refresh(sub, xrayJson([('K', 's1')]));
    final id = (await nodesOf(sub)).single.id;
    await refresh(sub, xrayJson([('K', 's1')]));
    sameIdentities();
    expect(repo.refreshShadows.last.actual!.matched.values, [id]);
    final n = (await nodesOf(sub)).single;
    expect(n.id, id);
    expect(jsonDecode(n.xrayOutbound!), kcp('s1'));
    expect(n.fpFull, xrayHash(kcp('s1')), reason: 'never the summary fingerprint');
  });

  test('C: only a transport parameter changes: the new outbound and its fingerprint are stored', () async {
    final sub = await subscription();
    await refresh(sub, xrayJson([('K', 's1')]));
    final id = (await nodesOf(sub)).single.id;
    await refresh(sub, xrayJson([('K', 's2')]));
    sameIdentities();
    final n = (await nodesOf(sub)).single;
    expect(n.id, id, reason: 'matched by name: same type and name');
    expect(jsonDecode(n.xrayOutbound!), kcp('s2'), reason: 'not the old outbound');
    expect(n.fpFull, xrayHash(kcp('s2')));
    expect(n.fpCore, (await repo.node(id))!.fpCore);
  });

  test('D: same server and account, different outbounds, both renamed: each matched by its outbound', () async {
    final sub = await subscription();
    await refresh(sub, xrayJson([('A', 's1'), ('B', 's2')]));
    final before = {for (final n in await nodesOf(sub)) n.upstreamName: n};
    expect(before['A']!.fpCore, before['B']!.fpCore, reason: 'the same core identity');
    // User data on both: a wrong match would hand it to the other node.
    for (final n in before.values) {
      await (db.update(
        db.nodes,
      )..where((x) => x.id.equals(n.id))).write(NodesCompanion(remark: Value('mine ${n.upstreamName}')));
    }

    await refresh(sub, xrayJson([('A2', 's1'), ('B2', 's2')]));
    sameIdentities();
    final s = repo.refreshShadows.last.actual!;
    expect(s.matched, {0: before['A']!.id, 1: before['B']!.id});
    expect(s.inserted, isEmpty);
    expect(s.stale, isEmpty);
    expect(s.needsReview, isEmpty);
    final after = {for (final n in await nodesOf(sub)) n.id: n};
    expect(after, hasLength(2));
    final a = after[before['A']!.id]!, b = after[before['B']!.id]!;
    expect((a.upstreamName, a.remark, a.fpFull), ('A2', 'mine A', xrayHash(kcp('s1'))));
    expect(jsonDecode(a.xrayOutbound!), kcp('s1'));
    expect((b.upstreamName, b.remark, b.fpFull), ('B2', 'mine B', xrayHash(kcp('s2'))));
    expect(jsonDecode(b.xrayOutbound!), kcp('s2'));
    expect(a.stale || b.stale, isFalse);
  });

  test('E: shadow preflight and the transaction plan Xray-only nodes from the same identities', () async {
    expect(repo.shadowCatalog, isTrue);
    final sub = await subscription();
    await refresh(sub, xrayJson([('A', 's1'), ('B', 's2')]));
    sameIdentities();
    expect(repo.refreshShadows.last.actual!.inserted.keys, [0, 1]);
    // Both renamed, the same core: only the outbounds tell them apart, on
    // both sides (a summary fingerprint in either would plan inserts there).
    await refresh(sub, xrayJson([('A2', 's1'), ('B2', 's2')]));
    sameIdentities();
    expect(repo.refreshShadows.last.preflight!.matched.keys.toSet(), {0, 1});
    expect(repo.refreshShadows.last.preflight!.inserted, isEmpty);
    // A transport change under the same name: matched by name on both sides.
    await refresh(sub, xrayJson([('A2', 's1'), ('B2', 's3')]));
    sameIdentities();
    expect(repo.refreshShadows.last.actual!.matched.keys.toSet(), {0, 1});
    expect(repo.refreshShadows.last.actual!.inserted, isEmpty);
  });
}
