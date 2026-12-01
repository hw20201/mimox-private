import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/generator.dart';

const _subA = '''
proxies:
  - {name: A1, type: trojan, server: a.example.com, port: 443, password: p}
proxy-groups:
  - {name: Proxy, type: select, proxies: [A1]}
rules:
  - MATCH,Proxy
''';

const _subB = '''
proxies:
  - {name: B1, type: trojan, server: b.example.com, port: 443, password: p}
proxy-groups:
  - {name: Proxy, type: select, proxies: [B1]}
rules:
  - MATCH,Proxy
''';

void main() {
  test('TunStatus.isOutdated compares both protocol version and build version', () {
    expect(const TunStatus(installed: false, version: 0).isOutdated(expectedBuild: '0.7.8'), isFalse);
    expect(const TunStatus(installed: true, version: 4, build: '0.7.8').isOutdated(expectedBuild: '0.7.8'), isTrue);
    // Legacy v5 service (below wantVersion=6) is always outdated regardless of build version (F4-05).
    expect(const TunStatus(installed: true, version: 5, build: '0.7.8').isOutdated(expectedBuild: '0.7.8'), isTrue);
    expect(const TunStatus(installed: true, version: 6).isOutdated(expectedBuild: '0.7.8'), isTrue);
    expect(const TunStatus(installed: true, version: 6, build: '0.7.7').isOutdated(expectedBuild: '0.7.8'), isTrue);
    expect(const TunStatus(installed: true, version: 6, build: '0.7.8').isOutdated(expectedBuild: '0.7.8'), isFalse);
    expect(const TunStatus(installed: true, version: 6, build: '0.8.0').isOutdated(expectedBuild: '0.7.8'), isFalse);
  });

  test('in-flight subscription write is rejected after generation bump or URL change', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-rev077-gen-');
    addTearDown(() => dir.delete(recursive: true));
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProfileRepo(db, dir);

    final id = await repo.createSubscription(url: 'https://sub-a.example.com/sub', name: 'SubA');
    await repo.applySubscriptionContent(id, FetchResult(body: _subA));
    final beforeProfile = await (db.select(db.profiles)..where((p) => p.id.equals(id))).getSingle();
    final beforeRaw = beforeProfile.rawRelPath!;

    // Simulate backup restore bumping repo generation while an old fetch was in flight.
    final staleGen = repo.generation;
    repo.invalidateInFlight();
    await expectLater(
      repo.applySubscriptionContent(
        id,
        FetchResult(body: _subB),
        expectedGeneration: staleGen,
        expectedUrl: 'https://sub-a.example.com/sub',
      ),
      throwsA(isA<StaleRefreshException>()),
    );
    // Old nodes and raw file stay intact; no stray raw file left behind.
    final nodes = await repo.nodesOf(id);
    expect(nodes.map((n) => n.upstreamName), ['A1']);
    final afterProfile = await (db.select(db.profiles)..where((p) => p.id.equals(id))).getSingle();
    expect(afterProfile.rawRelPath, beforeRaw);
    expect(await File('${dir.path}/$beforeRaw').readAsString(), _subA);

    // Same generation, but URL changed (e.g. different subscription at same ID).
    await expectLater(
      repo.applySubscriptionContent(
        id,
        FetchResult(body: _subB),
        expectedGeneration: repo.generation,
        expectedUrl: 'https://different.example.com/sub',
      ),
      throwsA(isA<StaleRefreshException>()),
    );
    expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
  });

  test('subscription raw file is versioned atomically with DB commit and cleaned up on rejection', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-rev077-raw-');
    addTearDown(() => dir.delete(recursive: true));
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    var failValidation = false;
    final repo = ProfileRepo(db, dir, validator: (_) async => failValidation ? 'rejected' : null);

    final id = await repo.createSubscription(url: 'https://sub.example.com/sub', name: 'Sub');
    await repo.applySubscriptionContent(id, FetchResult(body: _subA));
    final firstRaw = (await (db.select(db.profiles)..where((p) => p.id.equals(id))).getSingle()).rawRelPath!;
    expect(await File('${dir.path}/$firstRaw').readAsString(), _subA);

    // Rejection must keep the old raw file intact and delete the newly staged file.
    failValidation = true;
    await expectLater(
      repo.applySubscriptionContent(id, FetchResult(body: _subB)),
      throwsA(isA<ProfileRejected>()),
    );
    final rawFilesAfterFail = await Directory('${dir.path}/raw').list().toList();
    expect(rawFilesAfterFail, hasLength(1));
    expect(await File('${dir.path}/$firstRaw').readAsString(), _subA);

    // Success switches rawRelPath to a new file and removes the old one.
    failValidation = false;
    await repo.applySubscriptionContent(id, FetchResult(body: _subB));
    final secondRaw = (await (db.select(db.profiles)..where((p) => p.id.equals(id))).getSingle()).rawRelPath!;
    expect(secondRaw, isNot(firstRaw));
    expect(await File('${dir.path}/$secondRaw').readAsString(), _subB);
    expect(await File('${dir.path}/$firstRaw').exists(), isFalse);
  });

  test('subscription accepts Xray-only share links and generates Xray plugin config', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-sub-xrayonly-');
    addTearDown(() => dir.delete(recursive: true));
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProfileRepo(db, dir);

    final id = await repo.createSubscription(url: 'https://sub.example.com/links', name: 'XraySub');
    const body =
        'trojan://pw@t.example.com:443#Normal\n'
        'vless://b831381d-6324-4d53-ad4f-8cda48b30811@a.example.com:2053?type=kcp#KcpOnly\n';
    final report = await repo.applySubscriptionContent(id, FetchResult(body: body));
    expect(report.inserted, 2);

    final nodes = await repo.nodesOf(id);
    final kcp = nodes.singleWhere((n) => n.upstreamName == 'KcpOnly');
    expect(kcp.mihomoSpec, isNull);
    expect(kcp.xrayOutbound, isNotNull);
    expect(kcp.engine, engineAutoXray);
    expect(kcp.caps & NodeCaps.runXray, isNonZero);
    expect(kcp.caps & NodeCaps.runMihomo, 0);

    final gen = generateConfig(await repo.buildGenInput(id));
    expect(gen.ok, isTrue, reason: gen.errors.join('\n'));
    expect(gen.xrayPlugin, isNotNull);
    expect(gen.xrayNodeIds, contains(kcp.id));
  });
}
