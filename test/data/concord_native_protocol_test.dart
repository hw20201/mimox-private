import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/xray.dart';

import 'm3_test.dart' show TestCore;

class _EmbeddedCore extends TestCore {
  @override
  Future<bool> isEmbedded() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Android identifies its embedded backend before starting the engine',
    () async {
      final core = AndroidCore();
      expect(core.isRunning, isFalse);
      expect(await core.isEmbedded(), isTrue);
    },
  );

  for (final proto in [NodeProto.vless, NodeProto.vmess, NodeProto.trojan]) {
    test(
      'Concord builds native ${proto.name} XHTTP without an Xray outbound',
      () {
        final draft = NodeDraft(concord: true)
          ..proto = proto
          ..server = '127.0.0.1'
          ..port = 443
          ..uuid = '11111111-2222-4333-8444-555555555555'
          ..password = 'fixture'
          ..net = NodeNet.xhttp
          ..sec = NodeSec.tls;
        expect(draft.problem, isNull);
        expect(draft.mihomoOk, isTrue);
        expect(draft.toMihomo()!['network'], 'xhttp');
        expect(draft.toXray(), isNull);
        expect(draft.recommended, 'mihomo');
      },
    );
  }

  group('embedded profile generation', () {
    late AppDb db;
    late Directory temp;
    late ProfileRepo repo;
    late int library;

    setUp(() async {
      db = AppDb(NativeDatabase.memory());
      temp = await Directory.systemTemp.createTemp('mimox-native-protocol-');
      repo = ProfileRepo(db, temp);
      library = await repo.libraryId();
    });

    tearDown(() async {
      await db.close();
      await temp.delete(recursive: true);
    });

    test('native XHTTP bypasses the plugin while retaining the stored engine preference', () async {
      final item = analyzeImport(
        'vless://11111111-2222-4333-8444-555555555555@127.0.0.1:443?type=xhttp&security=tls#Fixture',
      ).single;
      final ids = await repo.addNodesToLibrary([
        NodeInput(item.node!, xray: item.xray),
      ]);
      final id = ids.single;
      final embedded = ConfigApplier(repo, _EmbeddedCore(), temp);
      final desktop = ConfigApplier(repo, TestCore(), temp);

      for (final preference in [engineAuto, 'xray', engineAutoXray]) {
        await repo.setEngine(id, preference);
        final nativeResult = await embedded.build(library);
        expect(nativeResult.ok, isTrue, reason: nativeResult.error);
        expect(nativeResult.gen!.xrayPlugin, isNull);
        expect(nativeResult.gen!.xrayNodeIds, isEmpty);
        final nativeMap = tryLoadYamlMap(nativeResult.gen!.yaml!)!;
        final proxy = (nativeMap['proxies'] as List).single as Map;
        expect(proxy['type'], 'vless');
        expect(proxy['network'], 'xhttp');
        expect(nativeMap.containsKey(xrayPluginKey), isFalse);
        expect((await repo.node(id))!.engine, preference);

        final desktopResult = await desktop.build(library);
        expect(desktopResult.ok, isTrue, reason: desktopResult.error);
        expect(desktopResult.gen!.xrayPlugin, isNotNull);
      }
    });

    test('stored Xray-only nodes fail clearly without being deleted or compiled from a summary', () async {
      final outbound = <String, Object?>{
        'protocol': 'vless',
        'settings': {
          'vnext': [
            {
              'address': '127.0.0.1',
              'port': 443,
              'users': [
                {
                  'id': '11111111-2222-4333-8444-555555555555',
                  'encryption': 'none',
                },
              ],
            },
          ],
        },
        'streamSettings': {'network': 'kcp'},
      };
      final ids = await repo.addNodesToLibrary([
        NodeInput(
          xraySummary(outbound, name: 'Unsupported transport'),
          xray: outbound,
          xrayOnly: true,
        ),
      ]);
      final result = await ConfigApplier(
        repo,
        _EmbeddedCore(),
        temp,
      ).build(library);
      expect(result.ok, isFalse);
      expect(result.error, contains('Xray'));
      expect(result.gen!.xrayPlugin, isNull);
      expect(await repo.node(ids.single), isNotNull);
      expect((await repo.node(ids.single))!.mihomoSpec, isNull);
      expect(await repo.libraryPickIds(), ids);
    });
  });
}
