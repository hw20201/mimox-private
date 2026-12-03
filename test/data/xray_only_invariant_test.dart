// M2-ENG-01 round 11 (P2-01): an Xray-only node has its Xray outbound. The
// invariant is held where nodes are written (NodeInput); a record stored
// with neither spec before that is refused by name, never deployed, never
// a crash. Real Drift database (in memory), real generator.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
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
}
