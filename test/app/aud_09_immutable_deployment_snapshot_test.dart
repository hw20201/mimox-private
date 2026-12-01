import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/deployment_store.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/plan_compiler.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _yamlA = '''
proxies:
  - name: NodeA
    type: ss
    server: 10.10.10.1
    port: 443
    cipher: aes-128-gcm
    password: pass-a
proxy-groups:
  - name: PROXY
    type: select
    proxies: [NodeA]
rules:
  - MATCH,PROXY
''';

const _yamlB = '''
proxies:
  - name: NodeB_Edited
    type: ss
    server: 10.20.20.2
    port: 8443
    cipher: aes-128-gcm
    password: pass-b
proxy-groups:
  - name: PROXY
    type: select
    proxies: [NodeB_Edited]
rules:
  - MATCH,PROXY
''';

Future<({HttpServer ctl, ServerSocket mixed})> _mockServers() async {
  final ctl = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  ctl.listen((req) async {
    req.response.headers.contentType = ContentType.json;
    if (req.uri.path == '/version') {
      req.response.write(jsonEncode({'version': 'mihomo-test'}));
    } else if (req.uri.path == '/proxies') {
      req.response.write(jsonEncode({
        'proxies': {
          'PROXY': {
            'type': 'Selector',
            'now': 'NodeA',
            'all': ['NodeA'],
          },
        },
      }));
    } else {
      req.response.write('{}');
    }
    await req.response.close();
  });
  final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  return (ctl: ctl, mixed: mixed);
}

class _SnapCore extends CoreController {
  _SnapCore(this.ctlPort, {required this.instId, this.running = false});
  final int ctlPort;
  final String instId;
  bool running;
  final _ctrl = StreamController<CoreStatus>.broadcast();

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  String? get instanceId => running ? instId : null;
  @override
  Future<bool> start(StartRequest req) async {
    running = true;
    _ctrl.add(const CoreStatus(CoreState.running));
    return true;
  }

  @override
  Future<void> stop() async {
    running = false;
    _ctrl.add(CoreStatus.idle);
  }

  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => running ? TcpEndpoint('127.0.0.1', ctlPort, 'sec') : null;
  @override
  void dispose() => _ctrl.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  group('AUD-09 ActiveDeployment restores immutable deployed snapshot A even after DB edited to B', () {
    test('deploy A -> edit DB to B without redeploying -> restart restores A (NOT B)', () async {
      final srv = await _mockServers();
      addTearDown(() async {
        await srv.ctl.close(force: true);
        await srv.mixed.close();
      });
      final dir = await Directory.systemTemp.createTemp('mimox-aud09-');
      final dbFile = File('${dir.path}/test.sqlite');
      SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port});
      final prefs = await SharedPreferences.getInstance();

      // 1. Deploy A
      final state1 = await AppState.openForTest(
        db: AppDb(NativeDatabase(dbFile)),
        core: _SnapCore(srv.ctl.port, instId: 'core-a-1'),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      final profileId = (await state1.createLocalProfile('TestProfile', _yamlA))!;
      await state1.setActive(profileId);
      await state1.connect();

      expect(state1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
      final depA = state1.activeDeployment!;
      expect(depA.snapshot, isNotNull);
      expect(depA.gen.nodeIdByName.containsKey('NodeA'), isTrue);
      final planIdA = depA.planId!;
      final revA = depA.configVersion;

      // 2. Edit DB profile from A to B WITHOUT redeploying!
      final nodeAId = depA.gen.nodeIdByName['NodeA']!;
      await state1.repo.setRemark(nodeAId, 'NodeB_Edited');
      final metaAfterEdit = await state1.repo.catalogMeta();
      expect(metaAfterEdit.catalogRevision, greaterThan(revA));

      // Verify current DB builds B (proving DB really changed!)
      final builtB = await state1.applier.build(profileId, managed: state1.settings.managed);
      expect(builtB.gen!.nodeIdByName.containsKey('NodeB_Edited'), isTrue);
      expect(builtB.gen!.nodeIdByName.containsKey('NodeA'), isFalse);

      // 3. Close app (hard exit without disconnect) & restart while core still runs A
      await state1.db.close();
      state1.dispose();

      final state2 = await AppState.openForTest(
        db: AppDb(NativeDatabase(dbFile)),
        core: _SnapCore(srv.ctl.port, instId: 'core-a-1', running: true),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await state2.db.close();
        state2.dispose();
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      // 4. Restored ActiveDeployment & GenResult MUST be A, NOT B!
      expect(state2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
      expect(state2.runtimeFacts.recoveryStatus, RecoveryVerificationStatus.verifiedActive);
      final restored = state2.activeDeployment!;
      expect(restored.deploymentId, depA.deploymentId);
      expect(restored.planId, planIdA);
      expect(restored.configVersion, revA);
      expect(restored.configYaml, contains('NodeA'));
      expect(restored.configYaml, isNot(contains('NodeB_Edited')));
      expect(restored.gen.nodeIdByName.containsKey('NodeA'), isTrue);
      expect(restored.gen.nodeIdByName.containsKey('NodeB_Edited'), isFalse);
      expect(state2.gen!.nodeIdByName.containsKey('NodeA'), isTrue);
    });

    test('missing snapshot, incompatible snapshot version, or catalogEpoch change enters RecoveryRequired', () async {
      final srv = await _mockServers();
      addTearDown(() async {
        await srv.ctl.close(force: true);
        await srv.mixed.close();
      });

      Future<void> verifyRejected(PersistedDeploymentRecord Function(PersistedDeploymentRecord) mutate) async {
        final dir = await Directory.systemTemp.createTemp('mimox-aud09-bad-');
        final dbFile = File('${dir.path}/test.sqlite');
        SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port});
        final prefs = await SharedPreferences.getInstance();
        final s1 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: _SnapCore(srv.ctl.port, instId: 'core-a-1'),
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        final pid = (await s1.createLocalProfile('P', _yamlA))!;
        await s1.setActive(pid);
        await s1.connect();
        await s1.db.close();
        s1.dispose();

        final store = DeploymentStore(dir);
        final rec = (await store.read()).record!;
        await store.save(mutate(rec));

        final s2 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: _SnapCore(srv.ctl.port, instId: 'core-a-1', running: true),
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
        expect(s2.activeDeployment, isNull);
        await s2.db.close();
        s2.dispose();
        if (await dir.exists()) await dir.delete(recursive: true);
      }

      // 1. Missing immutable snapshot (e.g., legacy v1 record) -> RecoveryRequired!
      await verifyRejected((rec) => PersistedDeploymentRecord(
            version: 1,
            deploymentId: rec.deploymentId,
            planId: rec.planId,
            profileId: rec.profileId,
            phase: DeploymentPhase.active,
            configVersion: rec.configVersion,
            contentHash: rec.contentHash,
            configRelPath: rec.configRelPath,
            coreInstanceId: rec.coreInstanceId,
            catalogEpoch: rec.catalogEpoch,
            mixedPort: rec.mixedPort,
            deployedAtMs: rec.deployedAtMs,
            updatedAtMs: rec.updatedAtMs,
            deploymentSnapshot: null,
          ));

      // 2. Incompatible snapshot version -> RecoveryRequired!
      await verifyRejected((rec) => rec.copyWith(
            deploymentSnapshot: ImmutableDeploymentSnapshot(
              snapshotVersion: 99,
              planId: rec.planId!,
              profileId: rec.profileId,
              profileRevision: rec.configVersion,
              catalogEpoch: rec.catalogEpoch!,
              generatorVersion: planGeneratorVersion,
              canonicalConfig: const {},
              deployedConfigHash: rec.contentHash,
            ),
          ));

      // 3. Incompatible generator version -> RecoveryRequired!
      await verifyRejected((rec) => rec.copyWith(
            deploymentSnapshot: ImmutableDeploymentSnapshot(
              snapshotVersion: ImmutableDeploymentSnapshot.currentVersion,
              planId: rec.planId!,
              profileId: rec.profileId,
              profileRevision: rec.configVersion,
              catalogEpoch: rec.catalogEpoch!,
              generatorVersion: 999,
              canonicalConfig: const {},
              deployedConfigHash: rec.contentHash,
            ),
          ));
    });
  });
}
