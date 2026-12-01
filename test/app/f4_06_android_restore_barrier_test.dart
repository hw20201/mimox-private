import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/deployment_store.dart';
import 'package:mimox/app/recovery_barrier.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/plan_compiler.dart' show planGeneratorVersion;
import 'package:shared_preferences/shared_preferences.dart';

const _yamlA = '''
mixed-port: 7890
proxies:
  - name: NodeA
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: pass
proxy-groups:
  - name: PROXY
    type: select
    proxies: [NodeA]
rules:
  - MATCH,PROXY
''';

Future<BackupContents> _makeBackup() async {
  final d = await Directory.systemTemp.createTemp('f406-bak-');
  final h = await Directory('${d.path}/mihomo').create();
  final db = AppDb(NativeDatabase.memory());
  try {
    final repo = ProfileRepo(db, d);
    final id = await repo.createSubscription(url: 'https://sub.example/f406', name: 'F406Sub');
    await repo.applySubscriptionContent(id, FetchResult(body: _yamlA));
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
  const eventChannelName = 'mimox/core/state';

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(methodChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(const EventChannel(eventChannelName), null);
  });

  group('F4-06 Android native restore barrier complete lifecycle', () {
    test('F4-06-A: restore while Android service is unbound/unknown MUST wait for stop ack and fail closed if unconfirmed', () async {
      final stopCompleter = Completer<Object?>();
      var stopCalled = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return {'state': 'UNKNOWN', 'initialized': false, 'error': 'service not bound yet'};
          }
          if (call.method == 'setRestoreBarrier') return true;
          if (call.method == 'stop') {
            stopCalled = true;
            return stopCompleter.future;
          }
          return null;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel(eventChannelName),
        MockStreamHandler.inline(onListen: (args, events) {}),
      );

      final dir = await Directory.systemTemp.createTemp('mimox-f406-a-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDb(NativeDatabase.memory());
      final backup = await _makeBackup();

      final core = AndroidCore();
      final state = await AppState.openForTest(
        db: db,
        core: core,
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await state.close();
        state.dispose();
      });

      expect(core.lifecycleState, CoreLifecycleState.unknown);
      var restoreCompleted = false;
      final restoreFuture = state.restore(backup).then((_) => restoreCompleted = true);
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(stopCalled, isTrue, reason: 'restore MUST NOT skip stop when state is unknown/unbound');
      expect(restoreCompleted, isFalse, reason: 'restore MUST wait for real stop acknowledgement');

      // Native stop times out / cannot confirm stop -> restore fails closed!
      stopCompleter.completeError(PlatformException(code: 'stop_unconfirmed', message: 'core service not bound'));
      await restoreFuture;
      expect(state.lastError, contains('core service not bound'));
      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(await RecoveryBarrier(dir).isActive(), isTrue);
      final profiles = await db.select(db.profiles).get();
      expect(profiles.any((p) => p.name == 'F406Sub'), isFalse);
    });

    test('F4-06-B: corrupt session journal immediately activates Android native restore barrier on startup', () async {
      final barrierEvents = <bool>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return {'state': 'IDLE', 'initialized': true, 'instanceId': 'a-b', 'generation': 1};
          }
          if (call.method == 'setRestoreBarrier') {
            barrierEvents.add(call.arguments['active'] == true);
            return true;
          }
          return null;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel(eventChannelName),
        MockStreamHandler.inline(onListen: (args, events) {}),
      );

      final dir = await Directory.systemTemp.createTemp('mimox-f406-b-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final jf = File('${dir.path}/session/journal.json');
      await jf.parent.create(recursive: true);
      await jf.writeAsString('{"formatVersion":3, truncated...');

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final state = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: AndroidCore(),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await state.close();
        state.dispose();
      });

      expect(state.session.journalCorrupt, isTrue);
      expect(barrierEvents, contains(true), reason: 'Android native restore barrier MUST be activated on corrupt journal');
      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);

      // Trying to clear recovery barrier while journal is still corrupt MUST be refused!
      final cleared = await state.verifyAndClearRecoveryBarrier();
      expect(cleared, isFalse);
      expect(await RecoveryBarrier(dir).isActive(), isTrue);
    });

    test('F4-06-C: deployment hash mismatch activates Android native restore barrier', () async {
      final barrierEvents = <bool>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return {
              'state': 'RUNNING',
              'initialized': true,
              'instanceId': 'a-c',
              'generation': 5,
              'deploymentId': 'dep-c',
              'configHash': 'actual-hash',
            };
          }
          if (call.method == 'setRestoreBarrier') {
            barrierEvents.add(call.arguments['active'] == true);
            return true;
          }
          return null;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel(eventChannelName),
        MockStreamHandler.inline(onListen: (args, events) {}),
      );

      final dir = await Directory.systemTemp.createTemp('mimox-f406-c-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final db = AppDb(NativeDatabase.memory());
      final meta = await db.ensureCatalogMeta();
      final cfg = File('${dir.path}/applied/dep-c.yaml');
      await cfg.parent.create(recursive: true);
      await cfg.writeAsString('TAMPERED_YAML');
      await DeploymentStore(dir).save(PersistedDeploymentRecord(
        version: PersistedDeploymentRecord.currentVersion,
        deploymentId: 'dep-c',
        profileId: 1,
        phase: DeploymentPhase.active,
        planId: 'plan-c',
        contentHash: sha256.convert(utf8.encode(_yamlA)).toString(), // mismatches TAMPERED_YAML!
        configRelPath: 'applied/dep-c.yaml',
        configVersion: 1,
        coreInstanceId: 'a-c',
        catalogEpoch: meta.catalogEpoch,
        mixedPort: 7890,
        deployedAtMs: DateTime.now().millisecondsSinceEpoch,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        deploymentSnapshot: ImmutableDeploymentSnapshot(
          snapshotVersion: ImmutableDeploymentSnapshot.currentVersion,
          profileId: 1,
          profileRevision: 1,
          catalogEpoch: meta.catalogEpoch,
          planId: 'plan-c',
          generatorVersion: planGeneratorVersion,
          canonicalConfig: const {'mixed-port': 7890},
          bindingSlots: const [],
          nameByNodeId: const {},
          deployedConfigHash: sha256.convert(utf8.encode(_yamlA)).toString(),
        ),
      ));

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final state = await AppState.openForTest(
        db: db,
        core: AndroidCore(),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await state.close();
        state.dispose();
      });

      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(barrierEvents, contains(true), reason: 'deployment hash mismatch MUST activate native Android barrier');
    });

    test('F4-06-E & F4-06-F: verifyAndClearRecoveryBarrier refuses when DeploymentStore inconsistent OR native clear fails', () async {
      var failNativeClear = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return {'state': 'IDLE', 'initialized': true, 'instanceId': 'a-ef', 'generation': 1};
          }
          if (call.method == 'setRestoreBarrier') {
            if (call.arguments['active'] == false && failNativeClear) {
              throw PlatformException(code: 'barrier_failed', message: 'read-only fs');
            }
            return true;
          }
          return null;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel(eventChannelName),
        MockStreamHandler.inline(onListen: (args, events) {}),
      );

      final dir = await Directory.systemTemp.createTemp('mimox-f406-ef-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      await RecoveryBarrier(dir).activate(
        reason: 'DEPLOYMENT_INCONSISTENT',
        message: 'inconsistent state',
        source: 'test',
      );
      // Corrupt DeploymentStore while sysproxy & TUN are clean (F4-06-F)
      final depFile = DeploymentStore(dir).file;
      await depFile.parent.create(recursive: true);
      await depFile.writeAsString('{corrupt-json');

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final state = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: AndroidCore(),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await state.close();
        state.dispose();
      });

      // F4-06-F: Even though sysproxy & TUN are clean, corrupt DeploymentStore blocks clearing!
      expect(await state.verifyAndClearRecoveryBarrier(), isFalse);
      expect(await RecoveryBarrier(dir).isActive(), isTrue);

      // Fix DeploymentStore, then fail Android native barrier clear (F4-06-E)
      await depFile.delete();
      failNativeClear = true;
      expect(await state.verifyAndClearRecoveryBarrier(), isFalse);
      expect((await RecoveryBarrier(dir).read())?.reason, 'ANDROID_BARRIER_CLEAR_FAILED');

      // Once native clear succeeds, barrier clears cleanly!
      failNativeClear = false;
      expect(await state.verifyAndClearRecoveryBarrier(), isTrue);
      expect(await RecoveryBarrier(dir).isActive(), isFalse);
    });
  });
}
