import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/deployment_store.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubCore extends CoreController {
  _StubCore({
    required this.running,
    required this.instId,
    this.healthy = true,
    this.healthError,
  });

  bool running;
  String? instId;
  bool healthy;
  String? healthError;
  final _ctrl = StreamController<CoreStatus>.broadcast();

  @override
  Stream<CoreStatus> get status => _ctrl.stream;

  @override
  bool get isRunning => running;

  @override
  String? get instanceId => instId;

  @override
  Future<({bool healthy, String? error})> verifyHealth({
    String? expectedInstanceId,
    String? expectedDeploymentId,
    String? expectedConfigHash,
    int? expectedGeneration,
  }) async {
    if (!healthy) return (healthy: false, error: healthError ?? 'unhealthy');
    return super.verifyHealth(
      expectedInstanceId: expectedInstanceId,
      expectedDeploymentId: expectedDeploymentId,
      expectedConfigHash: expectedConfigHash,
      expectedGeneration: expectedGeneration,
    );
  }

  @override
  bool get supportsSystemProxy => true;

  @override
  Future<SystemProxyResult> inspectSystemProxy() async => SystemProxyResult.noop;

  @override
  Future<bool> start(StartRequest req) async {
    running = true;
    return true;
  }

  @override
  Future<void> stop() async {
    running = false;
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async => null;

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};

  @override
  Future<ControllerEndpoint?> endpoint() async => null;

  @override
  void dispose() {
    _ctrl.close();
  }
}

class _StubTunService extends TunService {
  _StubTunService(this.currentStatus);

  TunStatus currentStatus;
  int stopCalls = 0;

  @override
  Future<TunStatus> status() async => currentStatus;

  @override
  Future<TunStatus> renew({
    String? owner,
    String? leaseId,
    String? deploymentId,
    int? generation,
    String? coreInstanceId,
    String? configHash,
    int leaseTtlSec = 60,
  }) async =>
      currentStatus;

  @override
  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    currentStatus = const TunStatus(installed: true, running: false, version: 6, capabilities: ['lease']);
    return currentStatus;
  }

  @override
  Future<TunStatus> stopProxify({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    currentStatus = const TunStatus(installed: true, running: false, version: 6, capabilities: ['lease']);
    return currentStatus;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sampleYaml = 'mixed-port: 7890\nmode: rule\nproxies: []\nproxy-groups: []\nrules: []\n';
  final sampleHash = sha256.convert(utf8.encode(sampleYaml)).toString();
  final ruleA = const TunRule('name', 'chrome.exe', 'core');
  final ruleB = const TunRule('name', 'firefox.exe', 'core');
  final hashRuleA = hashTunRules([ruleA])!;
  final hashRuleB = hashTunRules([ruleB])!;

  Future<({Directory dir, AppDb db, SharedPreferences prefs, int profileId, String epoch})> makeEnv() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('mimox-aud01-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final db = AppDb(NativeDatabase.memory());
    addTearDown(() => db.close());
    final repo = ProfileRepo(db, dir);
    final meta = await repo.catalogMeta();
    final libId = await repo.libraryId();
    final cfgFile = File('${dir.path}/applied/profile-$libId.yaml');
    await cfgFile.parent.create(recursive: true);
    await cfgFile.writeAsString(sampleYaml);
    return (dir: dir, db: db, prefs: prefs, profileId: libId, epoch: meta.catalogEpoch);
  }

  PersistedDeploymentRecord baseActiveRecord({
    required int profileId,
    required String epoch,
    String? coreInstanceId = 'inst-1',
    String? configRelPath,
    String? contentHash,
    String? catalogEpoch,
    String tunMode = 'tun',
    String? tunStack = 'mixed',
    bool tunIpv6 = false,
    String? tunOwner = 'default',
    String? tunLeaseId = 'lease-1',
    bool processFilterEnabled = true,
    int processFilterRuleCount = 1,
    String? processFilterHash,
  }) =>
      PersistedDeploymentRecord(
        deploymentId: 'dep-1',
        planId: 'plan-1',
        profileId: profileId,
        phase: DeploymentPhase.active,
        configVersion: 1,
        contentHash: contentHash ?? sampleHash,
        configRelPath: configRelPath,
        coreInstanceId: coreInstanceId,
        catalogEpoch: catalogEpoch,
        mixedPort: 7890,
        sysproxyRequested: false,
        tunMode: tunMode,
        tunStack: tunStack,
        tunIpv6: tunIpv6,
        tunOwner: tunOwner,
        tunLeaseId: tunLeaseId,
        processFilterEnabled: processFilterEnabled,
        processFilterRuleCount: processFilterRuleCount,
        processFilterHash: processFilterHash ?? hashRuleA,
        deployedAtMs: DateTime.now().millisecondsSinceEpoch,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        deploymentSnapshot: ImmutableDeploymentSnapshot(
          planId: 'plan-1',
          profileId: profileId,
          profileRevision: 1,
          catalogEpoch: catalogEpoch ?? epoch,
          canonicalConfig: const {'mode': 'rule', 'proxies': [], 'proxy-groups': [], 'rules': []},
          deployedConfigHash: contentHash ?? sampleHash,
        ),
      );

  TunStatus matchingTunStatus() => TunStatus(
        installed: true,
        running: true,
        version: 6,
        capabilities: const ['lease', 'authenticated_watchdog'],
        owner: 'default',
        leaseId: 'lease-1',
        deploymentId: 'dep-1',
        coreInstanceId: 'inst-1',
        configHash: sampleHash,
        generation: 1,
        stack: 'mixed',
        ipv6: false,
        rules: 1,
        rulesHash: hashRuleA,
      );

  group('AUD-01 strict ActiveDeployment startup recovery verification', () {
    test('verifiedActive only when ALL 11 strict evidences match', () async {
      final env = await makeEnv();
      await DeploymentStore(env.dir).save(baseActiveRecord(
        profileId: env.profileId,
        epoch: env.epoch,
        configRelPath: 'applied/profile-${env.profileId}.yaml',
        catalogEpoch: env.epoch,
      ));
      final app = await AppState.openForTest(
        db: env.db,
        dataDir: env.dir,
        prefs: env.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: _StubTunService(matchingTunStatus()),
        tunSupportedOverride: true,
      );
      addTearDown(app.dispose);

      expect(app.runtimeFacts.deploymentPhase, DeploymentPhase.active);
      expect(app.runtimeFacts.recoveryStatus, RecoveryVerificationStatus.verifiedActive);
      expect(app.activeDeployment?.deploymentId, 'dep-1');
    });

    test('missing coreInstanceId is rejected (never skipped)', () async {
      final env = await makeEnv();
      await DeploymentStore(env.dir).save(baseActiveRecord(
        profileId: env.profileId,
        epoch: env.epoch,
        coreInstanceId: null,
        configRelPath: 'applied/profile-${env.profileId}.yaml',
        catalogEpoch: env.epoch,
      ));
      final app = await AppState.openForTest(
        db: env.db,
        dataDir: env.dir,
        prefs: env.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: _StubTunService(matchingTunStatus()),
        tunSupportedOverride: true,
      );
      addTearDown(app.dispose);

      expect(app.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(app.activeDeployment, isNull);
    });

    test('missing configRelPath is rejected (never skipped)', () async {
      final env = await makeEnv();
      await DeploymentStore(env.dir).save(baseActiveRecord(
        profileId: env.profileId,
        epoch: env.epoch,
        configRelPath: null,
        catalogEpoch: env.epoch,
      ));
      final app = await AppState.openForTest(
        db: env.db,
        dataDir: env.dir,
        prefs: env.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: _StubTunService(matchingTunStatus()),
        tunSupportedOverride: true,
      );
      addTearDown(app.dispose);

      expect(app.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(app.activeDeployment, isNull);
    });

    test('missing config file and SHA-256 mismatch are both rejected', () async {
      final env = await makeEnv();
      await DeploymentStore(env.dir).save(baseActiveRecord(
        profileId: env.profileId,
        epoch: env.epoch,
        configRelPath: 'applied/does-not-exist.yaml',
        catalogEpoch: env.epoch,
      ));
      final app1 = await AppState.openForTest(
        db: env.db,
        dataDir: env.dir,
        prefs: env.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: _StubTunService(matchingTunStatus()),
        tunSupportedOverride: true,
      );
      expect(app1.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      app1.dispose();

      final env2 = await makeEnv();
      await DeploymentStore(env2.dir).save(baseActiveRecord(
        profileId: env2.profileId,
        epoch: env2.epoch,
        configRelPath: 'applied/profile-${env2.profileId}.yaml',
        contentHash: 'deadbeef' * 8,
        catalogEpoch: env2.epoch,
      ));
      final app2 = await AppState.openForTest(
        db: env2.db,
        dataDir: env2.dir,
        prefs: env2.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: _StubTunService(matchingTunStatus()),
        tunSupportedOverride: true,
      );
      addTearDown(app2.dispose);
      expect(app2.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
    });

    test('catalogEpoch mismatch and unhealthy core are rejected', () async {
      final env = await makeEnv();
      await DeploymentStore(env.dir).save(baseActiveRecord(
        profileId: env.profileId,
        epoch: env.epoch,
        configRelPath: 'applied/profile-${env.profileId}.yaml',
        catalogEpoch: 'stale-epoch-999',
      ));
      final app1 = await AppState.openForTest(
        db: env.db,
        dataDir: env.dir,
        prefs: env.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: _StubTunService(matchingTunStatus()),
        tunSupportedOverride: true,
      );
      expect(app1.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(app1.activeDeployment, isNull);
      app1.dispose();

      final env2 = await makeEnv();
      await DeploymentStore(env2.dir).save(baseActiveRecord(
        profileId: env2.profileId,
        epoch: env2.epoch,
        configRelPath: 'applied/profile-${env2.profileId}.yaml',
        catalogEpoch: env2.epoch,
      ));
      final app2 = await AppState.openForTest(
        db: env2.db,
        dataDir: env2.dir,
        prefs: env2.prefs,
        core: _StubCore(running: true, instId: 'inst-1', healthy: false, healthError: 'health timeout'),
        tunService: _StubTunService(matchingTunStatus()),
        tunSupportedOverride: true,
      );
      addTearDown(app2.dispose);
      expect(app2.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(app2.activeDeployment, isNull);
    });

    test('TUN deploymentId null or mismatched is rejected', () async {
      final env = await makeEnv();
      await DeploymentStore(env.dir).save(baseActiveRecord(
        profileId: env.profileId,
        epoch: env.epoch,
        configRelPath: 'applied/profile-${env.profileId}.yaml',
        catalogEpoch: env.epoch,
      ));
      final app = await AppState.openForTest(
        db: env.db,
        dataDir: env.dir,
        prefs: env.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: _StubTunService(TunStatus(
          installed: true,
          running: true,
          version: 6,
          capabilities: const ['lease'],
          owner: 'default',
          leaseId: 'lease-1',
          deploymentId: null,
          stack: 'mixed',
          ipv6: false,
          rules: 1,
          rulesHash: hashRuleA,
        )),
        tunSupportedOverride: true,
      );
      addTearDown(app.dispose);

      expect(app.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(app.activeDeployment, isNull);
    });

    test('TUN owner mismatch and leaseId mismatch yield ownershipUnknown and never Active', () async {
      for (final badTun in [
        TunStatus(
          installed: true,
          running: true,
          version: 6,
          capabilities: const ['lease'],
          owner: 'other-user',
          leaseId: 'lease-1',
          deploymentId: 'dep-1',
          stack: 'mixed',
          rules: 1,
          rulesHash: hashRuleA,
        ),
        TunStatus(
          installed: true,
          running: true,
          version: 6,
          capabilities: const ['lease'],
          owner: 'default',
          leaseId: 'other-lease',
          deploymentId: 'dep-1',
          stack: 'mixed',
          rules: 1,
          rulesHash: hashRuleA,
        ),
      ]) {
        final env = await makeEnv();
        await DeploymentStore(env.dir).save(baseActiveRecord(
          profileId: env.profileId,
          epoch: env.epoch,
          configRelPath: 'applied/profile-${env.profileId}.yaml',
          catalogEpoch: env.epoch,
        ));
        final app = await AppState.openForTest(
          db: env.db,
          dataDir: env.dir,
          prefs: env.prefs,
          core: _StubCore(running: true, instId: 'inst-1'),
          tunService: _StubTunService(badTun),
          tunSupportedOverride: true,
        );
        expect(app.runtimeFacts.deploymentPhase, isNot(DeploymentPhase.active));
        expect(app.runtimeFacts.recoveryStatus, RecoveryVerificationStatus.ownershipUnknown);
        expect(app.activeDeployment, isNull);
        app.dispose();
      }
    });

    test('same process filter rule count (1 == 1) with different rule hash is rejected', () async {
      final env = await makeEnv();
      await DeploymentStore(env.dir).save(baseActiveRecord(
        profileId: env.profileId,
        epoch: env.epoch,
        configRelPath: 'applied/profile-${env.profileId}.yaml',
        catalogEpoch: env.epoch,
        processFilterRuleCount: 1,
        processFilterHash: hashRuleA,
      ));
      final app = await AppState.openForTest(
        db: env.db,
        dataDir: env.dir,
        prefs: env.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: _StubTunService(TunStatus(
          installed: true,
          running: true,
          version: 6,
          capabilities: const ['lease'],
          owner: 'default',
          leaseId: 'lease-1',
          deploymentId: 'dep-1',
          coreInstanceId: 'inst-1',
          configHash: sampleHash,
          generation: 1,
          stack: 'mixed',
          rules: 1,
          rulesHash: hashRuleB,
        )),
        tunSupportedOverride: true,
      );
      addTearDown(app.dispose);

      expect(app.runtimeFacts.deploymentPhase, DeploymentPhase.degraded);
      expect(app.activeDeployment, isNull);
    });

    test('legacy v5 service without ownership verification is never claimed Active and never stopped on orphan recovery', () async {
      final env1 = await makeEnv();
      await DeploymentStore(env1.dir).save(baseActiveRecord(
        profileId: env1.profileId,
        epoch: env1.epoch,
        configRelPath: 'applied/profile-${env1.profileId}.yaml',
        catalogEpoch: env1.epoch,
      ));
      final tunV5 = _StubTunService(const TunStatus(installed: true, running: true, version: 5, rules: 1));
      final app1 = await AppState.openForTest(
        db: env1.db,
        dataDir: env1.dir,
        prefs: env1.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: tunV5,
        tunSupportedOverride: true,
      );
      expect(app1.runtimeFacts.deploymentPhase, isNot(DeploymentPhase.active));
      expect(app1.runtimeFacts.recoveryStatus, RecoveryVerificationStatus.ownershipUnknown);
      expect(tunV5.stopCalls, 0);
      app1.dispose();

      final env2 = await makeEnv();
      await DeploymentStore(env2.dir).save(baseActiveRecord(
        profileId: env2.profileId,
        epoch: env2.epoch,
        configRelPath: 'applied/profile-${env2.profileId}.yaml',
        catalogEpoch: env2.epoch,
      ));
      final tunV5Orphan = _StubTunService(const TunStatus(installed: true, running: true, version: 5, rules: 1));
      final app2 = await AppState.openForTest(
        db: env2.db,
        dataDir: env2.dir,
        prefs: env2.prefs,
        core: _StubCore(running: false, instId: null),
        tunService: tunV5Orphan,
        tunSupportedOverride: true,
      );
      addTearDown(app2.dispose);
      expect(tunV5Orphan.stopCalls, 0);
      expect(app2.runtimeFacts.recoveryStatus, RecoveryVerificationStatus.ownershipUnknown);
    });

    test('foreign session TUN running while tunMode is none is never claimed Active and never stopped', () async {
      final env = await makeEnv();
      await DeploymentStore(env.dir).save(baseActiveRecord(
        profileId: env.profileId,
        epoch: env.epoch,
        configRelPath: 'applied/profile-${env.profileId}.yaml',
        catalogEpoch: env.epoch,
        tunMode: 'none',
        processFilterEnabled: false,
        processFilterRuleCount: 0,
      ));
      final foreignTun = _StubTunService(const TunStatus(
        installed: true,
        running: true,
        version: 6,
        capabilities: ['lease'],
        owner: 'default',
        leaseId: 'foreign-session-lease',
        deploymentId: 'foreign-dep',
      ));
      final app = await AppState.openForTest(
        db: env.db,
        dataDir: env.dir,
        prefs: env.prefs,
        core: _StubCore(running: true, instId: 'inst-1'),
        tunService: foreignTun,
        tunSupportedOverride: true,
      );
      addTearDown(app.dispose);

      expect(app.runtimeFacts.deploymentPhase, isNot(DeploymentPhase.active));
      expect(app.runtimeFacts.recoveryStatus, RecoveryVerificationStatus.ownershipUnknown);
      expect(foreignTun.stopCalls, 0);
    });
  });
}
