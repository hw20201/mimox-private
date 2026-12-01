import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/deployment_store.dart';
import 'package:mimox/app/recovery_barrier.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/version.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _yamlProfile = '''
proxies:
  - {name: Alpha, type: socks5, server: 10.0.0.1, port: 1080}
proxy-groups:
  - {name: PROXY, type: select, proxies: [Alpha, DIRECT]}
rules:
  - MATCH,PROXY
''';

Future<({HttpServer ctl, ServerSocket mixed})> _mockServers() async {
  final ctl = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  ctl.listen((req) async {
    req.response.headers.contentType = ContentType.json;
    if (req.uri.path == '/version') {
      req.response.write('{"version":"mihomo-test"}');
    } else if (req.uri.path == '/proxies') {
      req.response.write('{"proxies":{"PROXY":{"name":"PROXY","type":"Selector","now":"Alpha","all":["Alpha","DIRECT"]}}}');
    } else {
      req.response.write('{}');
    }
    await req.response.close();
  });
  final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  return (ctl: ctl, mixed: mixed);
}

class _PersistentCore extends CoreController {
  _PersistentCore(this.ctlPort, {this.coreInstanceId = 'core-inst-1', bool initiallyRunning = false})
      : _running = initiallyRunning;

  final int ctlPort;
  String? coreInstanceId;
  bool _running;
  SystemProxyResult inspectResult = const SystemProxyResult(
    status: 'noop',
    classification: 'none',
    original: {'enable': {'exists': true, 'value_type': 'dword', 'dword_val': 0}},
  );
  SystemProxyResult setResult = const SystemProxyResult(
    status: 'ok',
    classification: 'matches_applied',
    original: {'enable': {'exists': true, 'value_type': 'dword', 'dword_val': 0}},
  );
  SystemProxyResult restoreStaleResult = SystemProxyResult.noop;
  final _ctrl = StreamController<CoreStatus>.broadcast();

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => _running;
  @override
  String? get instanceId => _running ? coreInstanceId : null;
  @override
  bool get supportsSystemProxy => true;

  @override
  Future<bool> start(StartRequest req) async {
    _running = true;
    inspectResult = const SystemProxyResult(status: 'provable_owned', classification: 'matches_applied');
    _ctrl.add(const CoreStatus(CoreState.running));
    return true;
  }

  @override
  Future<void> stop() async {
    _running = false;
    inspectResult = SystemProxyResult.noop;
    _ctrl.add(CoreStatus.idle);
  }

  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async =>
      _running ? TcpEndpoint('127.0.0.1', ctlPort, 'secret') : null;

  @override
  Future<SystemProxyResult> setSystemProxyDetailed(bool enabled, {int port = 7890, bool force = false}) async {
    if (enabled) {
      inspectResult = const SystemProxyResult(status: 'provable_owned', classification: 'matches_applied');
      return setResult;
    }
    inspectResult = SystemProxyResult.noop;
    return const SystemProxyResult(status: 'restored', classification: 'matches_applied', restored: true);
  }

  @override
  Future<SystemProxyResult> restoreStaleSystemProxyDetailed({bool force = false}) async => restoreStaleResult;

  @override
  Future<SystemProxyResult> inspectSystemProxy() async => inspectResult;

  @override
  void dispose() => _ctrl.close();
}

class _PersistentTunService extends TunService {
  _PersistentTunService();
  TunStatus current = const TunStatus(
    installed: true,
    running: false,
    version: 6,
    build: appVersion,
    capabilities: ['lease'],
  );
  int stopCalls = 0;

  @override
  Future<TunStatus> status() async => current;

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
    current = TunStatus(
      installed: true,
      running: !proxify,
      proxify: proxify,
      only: only,
      version: 6,
      build: appVersion,
      rules: rules.length,
      rulesHash: hashTunRules(rules),
      stack: stack,
      ipv6: ipv6,
      owner: owner,
      leaseId: leaseId,
      deploymentId: deploymentId,
      coreInstanceId: coreInstanceId,
      configHash: configHash,
      generation: generation ?? 0,
      capabilities: const ['lease'],
    );
    return current;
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
    current = TunStatus(
      installed: current.installed,
      running: current.running,
      proxify: current.proxify,
      only: current.only,
      version: current.version,
      build: current.build,
      rules: current.rules,
      rulesHash: current.rulesHash,
      stack: current.stack,
      ipv6: current.ipv6,
      owner: owner ?? current.owner,
      leaseId: leaseId ?? current.leaseId,
      deploymentId: deploymentId ?? current.deploymentId,
      coreInstanceId: coreInstanceId ?? current.coreInstanceId,
      configHash: configHash ?? current.configHash,
      generation: generation ?? current.generation,
      capabilities: current.capabilities,
    );
    return current;
  }

  @override
  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    current = const TunStatus(installed: true, running: false, version: 6, build: appVersion, capabilities: ['lease']);
    return current;
  }

  @override
  Future<TunStatus> stopProxify({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    current = const TunStatus(installed: true, proxify: false, version: 6, build: appVersion, capabilities: ['lease']);
    return current;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  test('P1-01: normal deploy follows state machine, persists all fields, and recovers Active after restart', () async {
    final srv = await _mockServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });
    final dir = await Directory.systemTemp.createTemp('mimox-p101-active-');
    final dbFile = File('${dir.path}/test.sqlite');

    SharedPreferences.setMockInitialValues({
      'net.mixedPort': srv.mixed.port,
      'desktop.sysProxy': true,
      'desktop.tun': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final tunSvc = _PersistentTunService();
    final core1 = _PersistentCore(srv.ctl.port, coreInstanceId: 'core-alpha-1');

    final state1 = await AppState.openForTest(
      db: AppDb(NativeDatabase(dbFile)),
      core: core1,
      prefs: prefs,
      dataDir: dir,
      tunService: tunSvc,
      tunSupportedOverride: true,
    );

    final phases = <DeploymentPhase>[];
    state1.onDeploymentPhase = phases.add;

    final id = (await state1.createLocalProfile('AlphaProfile', _yamlProfile))!;
    await state1.processRules.add(
      name: 'Browser',
      matchKind: 'exe_name',
      pattern: 'chrome.exe',
      action: 'direct',
    );
    await state1.setActive(id);
    await state1.connect();

    // Verify state machine progression
    expect(phases, containsAllInOrder([
      DeploymentPhase.preparing,
      DeploymentPhase.applying,
      DeploymentPhase.verifying,
      DeploymentPhase.active,
    ]));
    expect(state1.runtimeFacts.outcome, SessionOutcome.active);
    expect(state1.runtimeFacts.deploymentPhase, DeploymentPhase.active);

    // Verify durable record on disk
    final loaded = await DeploymentStore(dir).read();
    expect(loaded.status, DeploymentLoadStatus.valid);
    final rec = loaded.record!;
    expect(rec.deploymentId, state1.activeDeployment!.deploymentId);
    expect(rec.profileId, id);
    expect(rec.phase, DeploymentPhase.active);
    expect(rec.coreInstanceId, 'core-alpha-1');
    expect(rec.sysproxyRequested, isTrue);
    expect(rec.sysproxyPreTakeover, isNotNull);
    expect(rec.tunMode, 'tun');
    expect(rec.processFilterEnabled, isTrue);
    expect(rec.processFilterRuleCount, 1);
    expect(rec.processFilterHash, isNotNull);

    // Simulate hard process kill (close runtime/DB without calling disconnect/shutdown)
    await state1.close();
    state1.dispose();

    // Restart AppState against same dataDir/DB while core + sysproxy + TUN stayed alive
    final core2 = _PersistentCore(srv.ctl.port, coreInstanceId: 'core-alpha-1', initiallyRunning: true)
      ..inspectResult = const SystemProxyResult(status: 'provable_owned', classification: 'matches_applied');
    final state2 = await AppState.openForTest(
      db: AppDb(NativeDatabase(dbFile)),
      core: core2,
      prefs: prefs,
      dataDir: dir,
      tunService: tunSvc,
      tunSupportedOverride: true,
    );
    addTearDown(() async {
      state2.dispose();
      await state2.db.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    expect(state2.runtimeFacts.outcome, SessionOutcome.active);
    expect(state2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
    expect(state2.activeDeployment?.deploymentId, rec.deploymentId);
    expect(state2.activeDeployment?.profileId, id);
    expect(state2.systemProxyActive, isTrue);
  });

  test('P1-01: running core with inconsistent sysproxy is NEVER misclassified as Active', () async {
    final srv = await _mockServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });
    final dir = await Directory.systemTemp.createTemp('mimox-p101-sysdiff-');
    final dbFile = File('${dir.path}/test.sqlite');

    SharedPreferences.setMockInitialValues({
      'net.mixedPort': srv.mixed.port,
      'desktop.sysProxy': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final core1 = _PersistentCore(srv.ctl.port, coreInstanceId: 'core-beta-1');
    final state1 = await AppState.openForTest(
      db: AppDb(NativeDatabase(dbFile)),
      core: core1,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    final id = (await state1.createLocalProfile('BetaProfile', _yamlProfile))!;
    await state1.setActive(id);
    await state1.connect();
    await state1.db.close();

    // Restart with core still running, but sysproxy was externally modified!
    final core2 = _PersistentCore(srv.ctl.port, coreInstanceId: 'core-beta-1', initiallyRunning: true)
      ..inspectResult = const SystemProxyResult(
        status: 'preserved_external',
        classification: 'externally_modified',
        preservedExternal: true,
      );
    final state2 = await AppState.openForTest(
      db: AppDb(NativeDatabase(dbFile)),
      core: core2,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(() async {
      state2.dispose();
      await state2.db.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    expect(state2.runtimeFacts.outcome, isNot(SessionOutcome.active));
    expect(state2.runtimeFacts.outcome, SessionOutcome.degraded);
    expect(state2.runtimeFacts.deploymentPhase, DeploymentPhase.degraded);
    expect(state2.runtimeFacts.systemProxy.observed, ResourceState.unknown);
  });

  test('P1-01: running core with mismatched instanceId enters Recovery Required', () async {
    final srv = await _mockServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });
    final dir = await Directory.systemTemp.createTemp('mimox-p101-inst-');
    final dbFile = File('${dir.path}/test.sqlite');

    SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port});
    final prefs = await SharedPreferences.getInstance();
    final state1 = await AppState.openForTest(
      db: AppDb(NativeDatabase(dbFile)),
      core: _PersistentCore(srv.ctl.port, coreInstanceId: 'core-old'),
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    final id = (await state1.createLocalProfile('InstProfile', _yamlProfile))!;
    await state1.setActive(id);
    await state1.connect();
    await state1.db.close();

    // Restart with a DIFFERENT core instance identity running
    final state2 = await AppState.openForTest(
      db: AppDb(NativeDatabase(dbFile)),
      core: _PersistentCore(srv.ctl.port, coreInstanceId: 'core-impostor', initiallyRunning: true),
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(() async {
      state2.dispose();
      await state2.db.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    expect(state2.runtimeFacts.outcome, SessionOutcome.recoveryRequired);
    expect(state2.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
    expect(state2.activeRecoveryBarrier?.reason, 'DEPLOYMENT_INCONSISTENT');
  });

  test('P1-01: crash mid-deployment enters recovery flow (Recovery Required if core still running, Idle if clean)', () async {
    final srv = await _mockServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });
    final dir = await Directory.systemTemp.createTemp('mimox-p101-midcrash-');
    addTearDown(() => dir.delete(recursive: true));

    // Write a valid persisted record stuck in Applying (process killed mid-apply)
    final now = DateTime.now().millisecondsSinceEpoch;
    await DeploymentStore(dir).save(PersistedDeploymentRecord(
      deploymentId: 'dep-crashed-1',
      profileId: 1,
      phase: DeploymentPhase.applying,
      configVersion: 1,
      contentHash: 'abc123',
      coreInstanceId: 'core-mid-1',
      mixedPort: srv.mixed.port,
      sysproxyRequested: true,
      deployedAtMs: now,
      updatedAtMs: now,
    ));

    SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port});
    final prefs = await SharedPreferences.getInstance();

    // Case 1: Core is STILL running -> MUST enter Recovery Required
    final coreAlive = _PersistentCore(srv.ctl.port, coreInstanceId: 'core-mid-1', initiallyRunning: true);
    final stateAlive = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: coreAlive,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    expect(stateAlive.runtimeFacts.outcome, SessionOutcome.recoveryRequired);
    expect(stateAlive.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
    expect(await RecoveryBarrier(dir).isActive(), isTrue);
    stateAlive.dispose();

    // Clear barrier and test Case 2: Core died cleanly -> recovers sysproxy and returns to Idle
    await RecoveryBarrier(dir).clear(verified: true);
    await DeploymentStore(dir).save(PersistedDeploymentRecord(
      deploymentId: 'dep-crashed-2',
      profileId: 1,
      phase: DeploymentPhase.applying,
      configVersion: 1,
      contentHash: 'abc123',
      coreInstanceId: 'core-mid-2',
      mixedPort: srv.mixed.port,
      sysproxyRequested: true,
      deployedAtMs: now,
      updatedAtMs: now,
    ));
    final coreDead = _PersistentCore(srv.ctl.port, initiallyRunning: false);
    final stateDead = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: coreDead,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(stateDead.dispose);
    expect(stateDead.runtimeFacts.outcome, SessionOutcome.idle);
    expect((await DeploymentStore(dir).read()).status, DeploymentLoadStatus.missing);
  });

  test('P1-01: corrupt persisted deployment record enters Recovery Required and is preserved', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p101-corrupt-');
    addTearDown(() => dir.delete(recursive: true));
    final store = DeploymentStore(dir);
    await store.file.parent.create(recursive: true);
    await store.file.writeAsString('{"version":1,"deploymentId":"dep-x","checksum":"bad"}', flush: true);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: _PersistentCore(0),
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(state.dispose);

    expect(state.runtimeFacts.outcome, SessionOutcome.recoveryRequired);
    expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
    expect(state.activeRecoveryBarrier?.reason, 'DEPLOYMENT_RECORD_CORRUPT');
    expect(await store.file.exists(), isTrue, reason: 'corrupt record must be preserved for forensics');
  });
}
