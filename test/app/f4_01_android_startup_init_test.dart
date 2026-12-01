import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/deployment_store.dart';
import 'package:mimox/app/recovery_barrier.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/plan_compiler.dart' show planGeneratorVersion;
import 'package:shared_preferences/shared_preferences.dart';

const _yamlConfig = '''
mixed-port: 7890
proxies:
  - name: Node1
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: pass
proxy-groups:
  - name: PROXY
    type: select
    proxies: [Node1]
rules:
  - MATCH,PROXY
''';

Future<PersistedDeploymentRecord> _seedPersistedActiveDeployment(
  Directory dir,
  AppDb db, {
  String deploymentId = 'dep-f4-01',
  String instanceId = 'android-inst-10',
}) async {
  final meta = await db.ensureCatalogMeta();
  final cfgFile = File('${dir.path}/applied/dep-f4-01.yaml');
  await cfgFile.parent.create(recursive: true);
  await cfgFile.writeAsString(_yamlConfig);
  final hash = sha256.convert(utf8.encode(_yamlConfig)).toString();
  final snap = ImmutableDeploymentSnapshot(
    snapshotVersion: ImmutableDeploymentSnapshot.currentVersion,
    profileId: 1,
    profileRevision: 1,
    catalogEpoch: meta.catalogEpoch,
    planId: 'plan-f4-01',
    generatorVersion: planGeneratorVersion,
    canonicalConfig: const {'mixed-port': 7890},
    bindingSlots: const [],
    nameByNodeId: const {1: 'Node1'},
    deployedConfigHash: hash,
  );
  final rec = PersistedDeploymentRecord(
    version: PersistedDeploymentRecord.currentVersion,
    deploymentId: deploymentId,
    profileId: 1,
    phase: DeploymentPhase.active,
    planId: 'plan-f4-01',
    contentHash: hash,
    configRelPath: 'applied/dep-f4-01.yaml',
    configVersion: 1,
    coreInstanceId: instanceId,
    catalogEpoch: meta.catalogEpoch,
    mixedPort: 7890,
    deployedAtMs: DateTime.now().millisecondsSinceEpoch,
    updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    deploymentSnapshot: snap,
  );
  await DeploymentStore(dir).save(rec);
  return rec;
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

  group('F4-01 Android startup state initialization race', () {
    test('F4-01-A: core already RUNNING without EventChannel delivery -> AppState queries native state & keeps deployment', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f401-a-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final db = AppDb(NativeDatabase.memory());
      final rec = await _seedPersistedActiveDeployment(dir, db);

      // EventChannel stays silent (delayed/no events); ONLY getInitialState responds!
      var queryCount = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            queryCount++;
            return {
              'state': 'RUNNING',
              'initialized': true,
              'instanceId': rec.coreInstanceId,
              'generation': 10,
              'revoked': false,
              'deploymentId': rec.deploymentId,
              'configHash': rec.contentHash,
            };
          }
          if (call.method == 'setRestoreBarrier') return true;
          return null;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel(eventChannelName),
        MockStreamHandler.inline(onListen: (args, events) {
          // Deliberately emit NOTHING on EventChannel!
        }),
      );

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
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

      expect(queryCount, greaterThanOrEqualTo(1),
          reason: 'AppState must actively query native initial state before reconciliation');
      expect(core.isRunning, isTrue);
      expect(core.lifecycleState, CoreLifecycleState.running);
      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.active);
      expect(state.activeDeployment?.deploymentId, rec.deploymentId);
      final persisted = await DeploymentStore(dir).read();
      expect(persisted.status, DeploymentLoadStatus.valid, reason: 'DeploymentStore must NOT be cleared');
    });

    test('F4-01-B: delayed service bind waits for authoritative state instead of treating unbound as IDLE', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f401-b-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final db = AppDb(NativeDatabase.memory());
      final rec = await _seedPersistedActiveDeployment(dir, db);

      final bindCompleter = Completer<Map<String, Object?>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return bindCompleter.future;
          }
          if (call.method == 'setRestoreBarrier') return true;
          return null;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel(eventChannelName),
        MockStreamHandler.inline(onListen: (args, events) {}),
      );

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final core = AndroidCore();
      expect(core.lifecycleState, CoreLifecycleState.uninitialized);

      var initDone = false;
      final stateFuture = AppState.openForTest(
        db: db,
        core: core,
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      ).then((s) {
        initDone = true;
        return s;
      });

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(initDone, isFalse, reason: 'startup recovery must wait for service bind instead of assuming IDLE');
      // DeploymentStore MUST still be untouched while waiting!
      expect((await DeploymentStore(dir).read()).status, DeploymentLoadStatus.valid);

      // Service finishes binding and returns RUNNING
      bindCompleter.complete({
        'state': 'RUNNING',
        'initialized': true,
        'instanceId': rec.coreInstanceId,
        'generation': 12,
        'revoked': false,
        'deploymentId': rec.deploymentId,
        'configHash': rec.contentHash,
      });

      final state = await stateFuture;
      addTearDown(() async {
        await state.close();
        state.dispose();
      });

      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.active);
      expect(state.activeDeployment?.deploymentId, rec.deploymentId);
    });

    test('F4-01-C: out-of-order EventChannel IDLE(gen=9) after initial RUNNING(gen=10) is ignored', () async {
      MockStreamHandlerEventSink? sink;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return {
              'state': 'RUNNING',
              'initialized': true,
              'instanceId': 'inst-c',
              'generation': 10,
              'revoked': false,
              'deploymentId': 'dep-c',
              'configHash': 'hash-c',
            };
          }
          return null;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel(eventChannelName),
        MockStreamHandler.inline(onListen: (args, events) => sink = events),
      );

      final core = AndroidCore();
      final observed = <CoreStatus>[];
      final sub = core.status.listen(observed.add);
      addTearDown(sub.cancel);

      final initStatus = await core.initializeState();
      expect(initStatus.state, CoreState.running);
      expect(core.hostGeneration, 10);
      expect(core.isRunning, isTrue);

      // Send stale IDLE with generation=9 -> MUST be dropped!
      sink!.success({
        'state': 'IDLE',
        'initialized': true,
        'instanceId': 'inst-c',
        'generation': 9,
        'revoked': false,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(core.isRunning, isTrue);
      expect(core.lifecycleState, CoreLifecycleState.running);
      expect(core.hostGeneration, 10);
      expect(observed, isEmpty, reason: 'obsolete generation=9 event must be filtered out');

      // Send current RUNNING with generation=10 -> accepted
      sink!.success({
        'state': 'RUNNING',
        'initialized': true,
        'instanceId': 'inst-c',
        'generation': 10,
        'revoked': false,
        'deploymentId': 'dep-c',
        'configHash': 'hash-c',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(observed.length, 1);
      expect(observed.single.state, CoreState.running);
      expect(core.isRunning, isTrue);
    });

    test('F4-01-D: native state query timeout/UNKNOWN enters RecoveryRequired without clearing deployment', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f401-d-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final db = AppDb(NativeDatabase.memory());
      final rec = await _seedPersistedActiveDeployment(dir, db);

      var androidBarrierActivated = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          if (call.method == 'getInitialState') {
            return {
              'state': 'UNKNOWN',
              'initialized': false,
              'error': 'core service bind/state query timed out',
            };
          }
          if (call.method == 'setRestoreBarrier') {
            androidBarrierActivated = call.arguments['active'] == true;
            return true;
          }
          return null;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel(eventChannelName),
        MockStreamHandler.inline(onListen: (args, events) {}),
      );

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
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
      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(state.activeDeployment, isNull, reason: 'must NEVER enter Active when state is unknown');
      expect(await RecoveryBarrier(dir).isActive(), isTrue);
      expect(androidBarrierActivated, isTrue);
      // Persisted DeploymentStore record MUST be preserved (never wiped as if IDLE)!
      final persisted = await DeploymentStore(dir).read();
      expect(persisted.status, DeploymentLoadStatus.valid);
      expect(persisted.record?.deploymentId, rec.deploymentId);
    });
  });
}
