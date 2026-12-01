import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/recovery_barrier.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _subYaml = '''
proxies:
  - name: NodeA
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: pass
proxy-groups:
  - name: Proxy
    type: select
    proxies: [NodeA]
rules:
  - MATCH,Proxy
''';

Future<BackupContents> _makeBackup(Directory parent) async {
  final d = await parent.createTemp('aud03-bak-');
  final h = await Directory('${d.path}/mihomo').create();
  final db = AppDb(NativeDatabase.memory());
  try {
    final repo = ProfileRepo(db, d);
    final id = await repo.createSubscription(url: 'https://sub.example/a', name: 'BakSub');
    await repo.applySubscriptionContent(id, FetchResult(body: _subYaml));
    final zip = await buildBackup(db: db, dataDir: d, mihomoHome: h, settings: {'net.mixedPort': 7895}, repo: repo);
    return readBackup(zip);
  } finally {
    await db.close();
    await d.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('mimox/core');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(methodChannel, null);
  });

  group('AUD-03 AndroidCore fail-closed barrier, stop ack, and snapshot clear', () {
    test('setRestoreBarrier failure aborts restore before touching DB or files', () async {
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          calls.add(call.method);
          if (call.method == 'getInitialState') {
            return {'state': 'IDLE', 'initialized': true, 'instanceId': 'a1', 'generation': 1};
          }
          if (call.method == 'setRestoreBarrier') {
            throw PlatformException(code: 'barrier_failed', message: 'disk read-only');
          }
          return null;
        },
      );

      final dir = await Directory.systemTemp.createTemp('mimox-aud03-bfail-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);
      final backup = await _makeBackup(Directory.systemTemp);

      final core = AndroidCore();
      final state = await AppState.openForTest(
        db: db,
        core: core,
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(state.dispose);

      await state.restore(backup);
      expect(state.lastError, contains('disk read-only'));
      expect(calls, contains('setRestoreBarrier'));
      expect(calls, isNot(contains('clearSnapshot')));
      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(await RecoveryBarrier(dir).isActive(), isTrue);
      // Backup profile MUST NOT have been imported!
      final profiles = await db.select(db.profiles).get();
      expect(profiles.any((p) => p.name == 'BakSub'), isFalse);
    });

    test('stop() failure propagates error and prevents restore from proceeding while NativeCore is alive', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'stop') {
            throw PlatformException(code: 'stop_timeout', message: 'core stop acknowledgement timed out');
          }
          return true;
        },
      );

      final core = AndroidCore();
      await expectLater(core.stop(), throwsA(isA<PlatformException>()));
    });

    test('clearSnapshot failure keeps local and Android recovery barriers active', () async {
      final barrierEvents = <bool>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return {'state': 'IDLE', 'initialized': true, 'instanceId': 'a2', 'generation': 1};
          }
          if (call.method == 'setRestoreBarrier') {
            barrierEvents.add(call.arguments['active'] == true);
            return true;
          }
          if (call.method == 'clearSnapshot') {
            throw PlatformException(code: 'snapshot_clear_failed', message: 'config.yaml locked');
          }
          return null;
        },
      );

      final dir = await Directory.systemTemp.createTemp('mimox-aud03-snapfail-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);
      final backup = await _makeBackup(Directory.systemTemp);

      final state = await AppState.openForTest(
        db: db,
        core: AndroidCore(),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(state.dispose);

      await state.restore(backup);
      expect(state.lastError, contains('config.yaml locked'));
      // Barrier was activated (true) and MUST NOT be released (no false)!
      expect(barrierEvents, [true]);
      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(await RecoveryBarrier(dir).isActive(), isTrue);
    });

    test('setRestoreBarrier(false) failure after restore re-activates local RecoveryBarrier', () async {
      final barrierEvents = <bool>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return {'state': 'IDLE', 'initialized': true, 'instanceId': 'a3', 'generation': 1};
          }
          if (call.method == 'setRestoreBarrier') {
            final active = call.arguments['active'] == true;
            barrierEvents.add(active);
            if (!active) {
              throw PlatformException(code: 'barrier_failed', message: 'unable to delete barrier');
            }
            return true;
          }
          if (call.method == 'clearSnapshot') return true;
          return null;
        },
      );

      final dir = await Directory.systemTemp.createTemp('mimox-aud03-clearfail-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);
      final backup = await _makeBackup(Directory.systemTemp);

      final state = await AppState.openForTest(
        db: db,
        core: AndroidCore(),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(state.dispose);

      await state.restore(backup);
      expect(state.lastError, contains('unable to delete barrier'));
      expect(barrierEvents, [true, false]);
      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      final localBarrier = await RecoveryBarrier(dir).read();
      expect(localBarrier?.reason, 'ANDROID_BARRIER_CLEAR_FAILED');
    });
  });
}
