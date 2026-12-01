import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/session_coordinator.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _yaml = '''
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

class _CoreStub extends CoreController {
  _CoreStub(this.ctlPort);

  final int ctlPort;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool running = false;
  final String instId = 'inst-f404';
  String? lastConfigHash;
  String? lastDeploymentId;
  int startCount = 0;
  int reloadCount = 0;
  int stopCount = 0;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  String? get instanceId => running ? instId : null;
  @override
  String? get activeDeploymentId => running ? lastDeploymentId : null;
  @override
  String? get activeConfigHash => running ? lastConfigHash : null;

  @override
  Future<bool> start(StartRequest req) async {
    startCount++;
    running = true;
    lastDeploymentId = req.deploymentId;
    lastConfigHash = req.configHash ?? sha256.convert(utf8.encode(req.configYaml)).toString();
    if (!_ctrl.isClosed) {
      _ctrl.add(CoreStatus(
        CoreState.running,
        instanceId: instId,
        generation: startCount,
        deploymentId: lastDeploymentId,
        configHash: lastConfigHash,
        initialized: true,
      ));
    }
    return true;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    running = false;
    if (!_ctrl.isClosed) {
      _ctrl.add(const CoreStatus(CoreState.idle, initialized: true));
    }
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async {
    reloadCount++;
    lastConfigHash = sha256.convert(utf8.encode(configYaml)).toString();
    return null;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};

  @override
  Future<ControllerEndpoint?> endpoint() async => running ? TcpEndpoint('127.0.0.1', ctlPort, '') : null;

  @override
  Future<({bool healthy, String? error})> verifyHealth({
    String? expectedInstanceId,
    String? expectedDeploymentId,
    String? expectedConfigHash,
    int? expectedGeneration,
  }) async {
    if (!running) return (healthy: false, error: 'core not running');
    if (expectedInstanceId != null && expectedInstanceId != instId) {
      return (healthy: false, error: 'instanceId mismatch');
    }
    if (expectedDeploymentId != null && lastDeploymentId != null && expectedDeploymentId != lastDeploymentId) {
      return (healthy: false, error: 'deploymentId mismatch');
    }
    return (healthy: true, error: null);
  }

  @override
  void dispose() {
    // Kept open across simulated UI restarts; closed explicitly via closeStub().
  }

  void closeStub() {
    if (!_ctrl.isClosed) _ctrl.close();
  }
}

class _FakeV6TunService extends TunService {
  _FakeV6TunService();

  bool active = false;
  bool proxify = false;
  String? owner;
  String? leaseId;
  String? deploymentId;
  String? coreInstanceId;
  String? configHash;
  int generation = 0;
  String stack = 'mixed';
  bool ipv6 = false;
  int rules = 0;
  String? rulesHash;

  int renewCalls = 0;
  int stopCalls = 0;
  String? failRenewWithError;
  bool throwOnRenew = false;
  bool returnStoppedOnRenew = false;

  TunStatus _snapshot({String? error}) => TunStatus(
        installed: true,
        running: active && !proxify,
        proxify: active && proxify,
        version: TunStatus.wantVersion,
        build: '99.0.0',
        capabilities: const ['lease'],
        owner: owner,
        leaseId: leaseId,
        deploymentId: deploymentId,
        coreInstanceId: coreInstanceId,
        configHash: configHash,
        generation: generation,
        stack: stack,
        ipv6: ipv6,
        rules: rules,
        rulesHash: rulesHash,
        error: error,
      );

  @override
  Future<TunStatus> status() async => _snapshot();

  @override
  Future<TunStatus> start({
    required int corePort,
    required String user,
    required String pass,
    required List<TunRule> rules,
    String stack = 'mixed',
    bool ipv6 = false,
    bool proxify = false,
    bool only = false,
    String? owner,
    String? leaseId,
    String? deploymentId,
    int? generation,
    String? healthAddr,
    String? healthSecret,
    String? coreInstanceId,
    String? configHash,
    int? leaseTtlSec,
  }) async {
    active = true;
    this.proxify = proxify;
    this.owner = owner;
    this.leaseId = leaseId;
    this.deploymentId = deploymentId;
    this.coreInstanceId = coreInstanceId;
    this.configHash = configHash;
    this.generation = generation ?? 1;
    this.stack = stack;
    this.ipv6 = ipv6;
    this.rules = rules.length;
    rulesHash = hashTunRules(rules);
    return _snapshot();
  }

  @override
  Future<TunStatus> renew({
    String? owner,
    String? leaseId,
    String? deploymentId,
    int? generation,
    String? coreInstanceId,
    String? configHash,
    int leaseTtlSec = 60,
  }) async {
    renewCalls++;
    if (throwOnRenew) {
      throw StateError('injected TUN renew transport failure');
    }
    if (failRenewWithError != null) {
      return _snapshot(error: failRenewWithError);
    }
    if (returnStoppedOnRenew) {
      active = false;
      return TunStatus(
        installed: true,
        running: false,
        proxify: false,
        version: TunStatus.wantVersion,
        build: '99.0.0',
        stopped: 'lease expired',
      );
    }
    if (this.owner != null && owner != this.owner) {
      return _snapshot(error: 'owner mismatch');
    }
    if (this.leaseId != null && leaseId != this.leaseId) {
      return _snapshot(error: 'stale lease');
    }
    if (generation != null && generation < this.generation) {
      return _snapshot(error: 'stale generation');
    }
    if (generation != null && generation > this.generation) {
      this.generation = generation;
    }
    return _snapshot();
  }

  @override
  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    active = false;
    proxify = false;
    return _snapshot();
  }

  @override
  Future<TunStatus> stopProxify({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    active = false;
    proxify = false;
    return _snapshot();
  }
}

Future<HttpServer> _startMockController() async {
  final ctl = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  ctl.listen((req) async {
    req.response.headers.contentType = ContentType.json;
    if (req.uri.path == '/version') {
      req.response.write(jsonEncode({'version': 'mihomo-test'}));
    } else {
      req.response.write(jsonEncode({'proxies': {}}));
    }
    await req.response.close();
  });
  return ctl;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('F4-04 restart session ownership reacquisition and lease renewal', () {
    test('F4-04-A: restart reacquires Session ownership, restarts heartbeat, and allows reload/disconnect', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f404-a');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      final core = _CoreStub(ctl.port);
      try {
        SharedPreferences.setMockInitialValues({'net.mixedPort': mixed.port});
        final prefs = await SharedPreferences.getInstance();

        final db1 = AppDb(NativeDatabase(dbFile));
        final s1 = await AppState.openForTest(
          db: db1,
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        final pid = (await s1.createLocalProfile('F404A', _yaml))!;
        await s1.setActive(pid);
        await s1.connect();
        expect(s1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
        final firstInstanceId = s1.session.instanceId;
        final firstGen = s1.session.generation;
        expect(s1.session.activeOwnerInstanceId, firstInstanceId);
        expect(s1.session.isHeartbeatActive, isTrue);

        // Simulate clean app process exit without stopping running core.
        await s1.close();
        s1.dispose();

        // Start a brand-new AppState instance pointing at the same dataDir & running core.
        final db2 = AppDb(NativeDatabase(dbFile));
        final s2 = await AppState.openForTest(
          db: db2,
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
        expect(s2.activeDeployment, isNotNull);
        expect(s2.session.instanceId, isNot(firstInstanceId));
        expect(s2.session.activeOwnerInstanceId, s2.session.instanceId);
        expect(s2.session.generation, greaterThan(firstGen));
        expect(s2.session.isHeartbeatActive, isTrue);
        expect(await s2.session.verifyOwnership(), isTrue);

        // Subsequent reload and disconnect MUST succeed under the reacquired session!
        await s2.reapply();
        expect(s2.lastError, isNull);
        expect(core.reloadCount, greaterThanOrEqualTo(1));

        await s2.disconnect();
        expect(s2.lastError, isNull);
        expect(core.isRunning, isFalse);

        await s2.close();
        s2.dispose();
      } finally {
        core.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-04-B: restart with active TUN renews TUN lease immediately & restarts periodic renew timer', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f404-b');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      final core = _CoreStub(ctl.port);
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.tun': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final tun = _FakeV6TunService();

        final db1 = AppDb(NativeDatabase(dbFile));
        final s1 = await AppState.openForTest(
          db: db1,
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunService: tun,
          tunSupportedOverride: true,
          tunLeaseRenewIntervalOverride: const Duration(milliseconds: 50),
        );
        AppState? s2;
        try {
          final pid = (await s1.createLocalProfile('F404B', _yaml))!;
          await s1.setActive(pid);
          await s1.connect();
          expect(s1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          expect(tun.active, isTrue);
          final gen1 = s1.session.generation;

          await s1.close();
          s1.dispose();
          final renewBeforeRestart = tun.renewCalls;

          // Restart instance 2 with short renew interval to prove immediate + periodic renewal.
          final db2 = AppDb(NativeDatabase(dbFile));
          s2 = await AppState.openForTest(
            db: db2,
            core: core,
            prefs: prefs,
            dataDir: dir,
            tunService: tun,
            tunSupportedOverride: true,
            tunLeaseRenewIntervalOverride: const Duration(milliseconds: 40),
          );
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          expect(s2.isTunLeaseRenewActive, isTrue);
          expect(tun.renewCalls, greaterThan(renewBeforeRestart));
          expect(tun.generation, greaterThan(gen1));

          // Wait for at least one periodic tick.
          final afterStartupRenew = tun.renewCalls;
          await Future<void>.delayed(const Duration(milliseconds: 140));
          expect(tun.renewCalls, greaterThan(afterStartupRenew));
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
        } finally {
          await s1.close();
          s1.dispose();
          if (s2 != null) {
            await s2.close();
            s2.dispose();
          }
        }
      } finally {
        core.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-04-C: journal with activeOwnerInstanceId != null and expiry == 0 is NEVER permanently valid', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f404-c');
      try {
        final coord = SessionCoordinator(dataDir: dir);
        final jFile = File(coord.journalFilePath);
        await jFile.parent.create(recursive: true);
        await jFile.writeAsString(jsonEncode({
          'formatVersion': 2,
          'scope': 'default',
          'catalogEpoch': 'epoch-1',
          'generation': 5,
          'eventSeq': 1,
          'activeOwnerInstanceId': coord.instanceId,
          'activeOwnerLeaseExpiresAtMs': 0,
          'activeOwnerPid': 999999,
          'receipts': const [],
        }));

        await coord.open();
        expect(coord.leaseExpiryInvalid, isTrue);
        expect(await coord.verifyOwnership(), isFalse);
        expect(await coord.renewLease(), isFalse);
        await coord.shutdown();

        // New instance can safely reclaim ownership with a valid future expiry.
        final coord2 = SessionCoordinator(dataDir: dir);
        final reclaim = await coord2.reacquireOwnershipForActiveDeployment(deploymentId: 'dep-1');
        expect(reclaim.claimed, isTrue);
        expect(reclaim.generation, greaterThan(5));
        expect(coord2.activeOwnerInstanceId, coord2.instanceId);
        expect(coord2.activeOwnerLeaseExpiresAtMs, greaterThan(0));
        expect(await coord2.verifyOwnership(), isTrue);
        await coord2.shutdown();
      } finally {
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-04-D: live concurrent owner lease prevents startup recovery from stealing ownership', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f404-d');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      final core = _CoreStub(ctl.port);
      try {
        SharedPreferences.setMockInitialValues({'net.mixedPort': mixed.port});
        final prefs = await SharedPreferences.getInstance();

        // Instance 1 connects and STAYS ALIVE (not closed!).
        final db1 = AppDb(NativeDatabase(dbFile));
        final s1 = await AppState.openForTest(
          db: db1,
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        final pid = (await s1.createLocalProfile('F404D', _yaml))!;
        await s1.setActive(pid);
        await s1.connect();
        expect(s1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
        final owner1 = s1.session.instanceId;

        // Instance 2 starts up while Instance 1 still holds a valid live lease!
        final db2 = AppDb(NativeDatabase(dbFile));
        final s2 = await AppState.openForTest(
          db: db2,
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
        expect(s2.activeRecoveryBarrier?.reason, 'SESSION_OWNERSHIP_CONFLICT');
        expect(s2.runtimeFacts.errors.any((e) => e.code == 'SESSION_OWNERSHIP_CONFLICT'), isTrue);
        // Instance 1 MUST still own the session on disk!
        expect(await s1.session.verifyOwnership(), isTrue);
        expect(s1.session.activeOwnerInstanceId, owner1);

        await s2.close();
        s2.dispose();
        await s1.close();
        s1.dispose();
      } finally {
        core.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-04-E: TUN lease renew failure is never swallowed and transitions deployment to Degraded', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f404-e');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      final core = _CoreStub(ctl.port);
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.tun': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final tun = _FakeV6TunService();

        final db = AppDb(NativeDatabase(dbFile));
        final s = await AppState.openForTest(
          db: db,
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunService: tun,
          tunSupportedOverride: true,
          tunLeaseRenewIntervalOverride: const Duration(milliseconds: 35),
        );
        try {
          final pid = (await s.createLocalProfile('F404E', _yaml))!;
          await s.setActive(pid);
          await s.connect();
          expect(s.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          expect(s.isTunLeaseRenewActive, isTrue);

          // Inject transport exception on next TUN lease renewal.
          tun.throwOnRenew = true;
          await Future<void>.delayed(const Duration(milliseconds: 120));

          expect(s.runtimeFacts.deploymentPhase, DeploymentPhase.degraded);
          expect(s.isTunLeaseRenewActive, isFalse);
          expect(s.runtimeFacts.errors.any((e) => e.code == 'TUN_LEASE_RENEW_FAILED'), isTrue);
        } finally {
          await s.close();
          s.dispose();
        }
      } finally {
        core.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });
  });
}
