import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/deployment_store.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/session_coordinator.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _yamlA = '''
proxies:
  - name: NodeA
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: passA
proxy-groups:
  - name: PROXY
    type: select
    proxies: [NodeA]
rules:
  - MATCH,PROXY
''';

const _yamlB = '''
proxies:
  - name: NodeB
    type: ss
    server: 2.2.2.2
    port: 8443
    cipher: aes-128-gcm
    password: passB
proxy-groups:
  - name: PROXY
    type: select
    proxies: [NodeB]
rules:
  - MATCH,PROXY
''';

class _ITCore extends CoreController {
  _ITCore(this.ctlPort, this.instId, {this.sysProxy = true});

  final int ctlPort;
  final String instId;
  final bool sysProxy;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool running = false;
  String? depId;
  String? cfgHash;
  int startCount = 0;
  int stopCount = 0;
  int reloadCount = 0;
  int sysProxySetCount = 0;
  int sysProxyClearCount = 0;
  Completer<void>? startGate;
  Completer<void>? onStartEntered;
  SystemProxyResult inspectResult = SystemProxyResult.noop;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  String? get instanceId => running ? instId : null;
  @override
  String? get activeDeploymentId => running ? depId : null;
  @override
  String? get activeConfigHash => running ? cfgHash : null;
  @override
  bool get supportsSystemProxy => sysProxy;

  void emitStatus(CoreStatus s) {
    if (s.revoked || s.state == CoreState.idle) running = false;
    if (s.state == CoreState.running) running = true;
    if (!_ctrl.isClosed) _ctrl.add(s);
  }

  @override
  Future<void> syncDeploymentIdentity({
    required String deploymentId,
    required String configHash,
    String? leaseId,
  }) async {
    depId = deploymentId;
    cfgHash = configHash;
  }

  @override
  Future<bool> start(StartRequest req) async {
    startCount++;
    if (onStartEntered != null && !onStartEntered!.isCompleted) {
      onStartEntered!.complete();
    }
    if (startGate != null) {
      await startGate!.future;
    }
    running = true;
    depId = req.deploymentId;
    cfgHash = req.configHash ?? sha256.convert(utf8.encode(req.configYaml)).toString();
    if (!_ctrl.isClosed) {
      _ctrl.add(CoreStatus(
        CoreState.running,
        instanceId: instId,
        generation: startCount,
        deploymentId: depId,
        configHash: cfgHash,
        initialized: true,
      ));
    }
    return true;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    running = false;
    depId = null;
    cfgHash = null;
    if (!_ctrl.isClosed) _ctrl.add(const CoreStatus(CoreState.idle, initialized: true));
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async {
    reloadCount++;
    cfgHash = sha256.convert(utf8.encode(configYaml)).toString();
    return null;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};

  @override
  Future<ControllerEndpoint?> endpoint() async => running ? TcpEndpoint('127.0.0.1', ctlPort, '') : null;

  @override
  Future<SystemProxyResult> inspectSystemProxy() async => inspectResult;

  @override
  Future<SystemProxyResult> setSystemProxyDetailed(bool enabled, {int port = 7890, bool force = false}) async {
    if (enabled) {
      sysProxySetCount++;
      inspectResult = const SystemProxyResult(status: 'provable_owned', classification: 'matches_applied');
      return SystemProxyResult.applied;
    }
    sysProxyClearCount++;
    inspectResult = SystemProxyResult.noop;
    return const SystemProxyResult(status: 'restored', classification: 'matches_applied', restored: true);
  }

  @override
  void dispose() {}

  void closeStub() {
    if (!_ctrl.isClosed) _ctrl.close();
  }
}

class _ITV6TunService extends TunService {
  _ITV6TunService();

  bool active = false;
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
  int startCalls = 0;
  int renewCalls = 0;
  int stopCalls = 0;
  bool failNextRenew = false;

  TunStatus _snap({String? error}) => TunStatus(
        installed: true,
        running: active,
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
  Future<TunStatus> status() async => _snap();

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
    startCalls++;
    active = true;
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
    return _snap();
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
    if (failNextRenew) {
      failNextRenew = false;
      return _snap(error: 'injected lease renew rejection');
    }
    if (generation != null && generation > this.generation) {
      this.generation = generation;
    }
    return _snap();
  }

  @override
  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    active = false;
    return _snap();
  }
}

class _TcpAndroidCore extends AndroidCore {
  _TcpAndroidCore(this.ctlPort);
  final int ctlPort;

  @override
  Future<ControllerEndpoint?> endpoint() async => isRunning ? TcpEndpoint('127.0.0.1', ctlPort, '') : null;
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

  const coreChannel = MethodChannel('mimox/core');

  group('Phase 4 Cross-Module Lifecycle Integration Suite (IT-01 .. IT-06)', () {
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(coreChannel, null);
    });

    test('IT-01: Android restart with running :core (no EventChannel) recovers snapshot A, reacquires Session, and allows reload/disconnect', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-it01');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'run.mode': 'global',
        });
        final prefs = await SharedPreferences.getInstance();

        // Phase 1: Deploy config A via stub core to persist genuine v2 snapshot & DeploymentStore.
        final seedCore = _ITCore(ctl.port, 'android-it01-inst', sysProxy: false);
        late String depAId;
        late String hashA;
        final s1 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: seedCore,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          final pA = (await s1.createLocalProfile('ProfileA', _yamlA))!;
          await s1.setActive(pA);
          await s1.connect();
          expect(s1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          depAId = s1.activeDeployment!.deploymentId;
          hashA = s1.activeDeployment!.contentHash;
        } finally {
          await s1.close();
          s1.dispose();
          seedCore.closeStub();
        }

        // Mutate prefs before restart to prove snapshot A wins over mutable prefs.
        await prefs.setString('run.mode', 'direct');

        // Phase 2: Boot AndroidCore where native :core is ALREADY RUNNING and EventChannel emits NOTHING!
        var runningNative = true;
        var nativeDepId = depAId;
        var nativeCfgHash = hashA;
        var nativeGen = 3;
        var nativeReloads = 0;
        var nativeStops = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(coreChannel, (call) async {
          switch (call.method) {
            case 'getInitialState':
              return {
                'state': runningNative ? 'RUNNING' : 'IDLE',
                'initialized': true,
                'revoked': false,
                'instanceId': 'android-it01-inst',
                'generation': nativeGen,
                'deploymentId': runningNative ? nativeDepId : null,
                'configHash': runningNative ? nativeCfgHash : null,
              };
            case 'validate':
              return null;
            case 'reload':
              nativeReloads++;
              final args = Map<String, dynamic>.from(call.arguments as Map);
              nativeCfgHash = sha256.convert(utf8.encode(args['config'] as String)).toString();
              return null;
            case 'updateDeploymentIdentity':
              final args = Map<String, dynamic>.from(call.arguments as Map);
              nativeDepId = args['deploymentId'] as String;
              nativeCfgHash = args['configHash'] as String;
              return null;
            case 'stop':
              nativeStops++;
              runningNative = false;
              return null;
            case 'controller':
              return {'unixSocket': null};
            default:
              return null;
          }
        });

        final androidCore = _TcpAndroidCore(ctl.port);
        final s2 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: androidCore,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          expect(androidCore.lifecycleState, CoreLifecycleState.running);
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          expect(s2.runtimeFacts.outcome, SessionOutcome.active);
          expect(s2.activeDeployment!.deploymentId, depAId);
          expect(s2.activeDeployment!.managed.mode, 'global',
              reason: 'snapshot A ManagedSettings must override mutated prefs');
          expect(s2.session.activeOwnerInstanceId, s2.session.instanceId);
          expect(s2.session.isHeartbeatActive, isTrue);

          // Subsequent reload & disconnect must succeed seamlessly under reacquired Session!
          await s2.reapply();
          expect(nativeReloads, 1);
          expect(nativeDepId, isNot(depAId));
          final vh = await androidCore.verifyHealth(
            expectedInstanceId: 'android-it01-inst',
            expectedDeploymentId: nativeDepId,
            expectedConfigHash: nativeCfgHash,
          );
          expect(vh.healthy, isTrue, reason: vh.error);

          await s2.disconnect();
          expect(nativeStops, 1);
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.idle);
          expect(s2.runtimeFacts.outcome, SessionOutcome.idle);
        } finally {
          await s2.close();
          s2.dispose();
        }
      } finally {
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('IT-02: Restore crash rollback consistency across DB/Prefs/Files + Android native barrier + verified recovery clear', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-it02');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      var nativeBarrier = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(coreChannel, (call) async {
        switch (call.method) {
          case 'getInitialState':
            return {'state': 'IDLE', 'initialized': true, 'revoked': false, 'generation': 1};
          case 'setRestoreBarrier':
            nativeBarrier = (call.arguments as Map)['active'] == true;
            return true;
          case 'clearSnapshot':
            return true;
          case 'stop':
            return null;
          default:
            return null;
        }
      });

      try {
        // 1. Build a backup containing BackupProfile + settings + mihomo file.
        final srcDir = await Directory.systemTemp.createTemp('mimox-it02-src');
        final srcHome = await Directory('${srcDir.path}${Platform.pathSeparator}mihomo').create(recursive: true);
        final srcDb = AppDb(NativeDatabase.memory());
        SharedPreferences.setMockInitialValues({'run.mode': 'global'});
        final srcPrefs = await SharedPreferences.getInstance();
        final srcState = await AppState.openForTest(
          db: srcDb,
          core: _ITCore(0, 'seed', sysProxy: false),
          prefs: srcPrefs,
          dataDir: srcDir,
          tunSupportedOverride: false,
        );
        final parsedBackup = await () async {
          try {
            await srcState.createLocalProfile('BackupProfile', _yamlB);
            await File('${srcHome.path}${Platform.pathSeparator}geo.dat').writeAsString('backup-geo');
            final zip = await buildBackup(
              db: srcState.db,
              dataDir: srcDir,
              mihomoHome: srcHome,
              settings: srcState.settings.export(),
              repo: srcState.repo,
            );
            return readBackup(zip);
          } finally {
            await srcState.close();
            srcState.dispose();
            if (await srcDir.exists()) await srcDir.delete(recursive: true);
          }
        }();

        // 2. Prepare live AppState with LiveProfile + live prefs + live mihomo file.
        SharedPreferences.setMockInitialValues({'run.mode': 'rule'});
        final prefs = await SharedPreferences.getInstance();
        final homeDir = Directory('${dir.path}${Platform.pathSeparator}mihomo');
        final s1 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: AndroidCore(),
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          await s1.createLocalProfile('LiveProfile', _yamlA);
          await homeDir.create(recursive: true);
          await File('${homeDir.path}${Platform.pathSeparator}geo.dat').writeAsString('live-geo');

          // Activate durable & native barriers as AppState.restore does, then inject crash after settings written & BEFORE DB commit!
          await s1.recoveryBarrier.activate(
            reason: 'RESTORE_IN_PROGRESS',
            message: 'backup restore in progress',
            source: 'restore',
          );
          await (s1.core as AndroidCore).setRestoreBarrier(true);
          await expectLater(
            restoreBackup(
              parsedBackup,
              db: s1.db,
              dataDir: dir,
              mihomoHome: homeDir,
              settings: s1.settings,
              targetEpoch: 'epoch-it02',
              verifySystemState: () async => null,
              injectCrashAt: (stage) {
                if (stage == 'after_settings_import') simulateRestoreCrash(stage);
              },
            ),
            throwsA(anything),
          );
        } finally {
          await s1.close();
          s1.dispose();
        }

        // 3. Restart (Part A — pre-commit crash recovery): startup recovery must atomically roll back
        // DB, SharedPreferences, AND mihomo files back to pre-restore state!
        final s2 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: AndroidCore(),
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          expect(s2.settings.runMode, 'rule', reason: 'SharedPreferences must roll back to pre-restore value');
          expect(
            File('${homeDir.path}${Platform.pathSeparator}geo.dat').readAsStringSync(),
            'live-geo',
            reason: 'mihomo files must roll back to pre-restore content',
          );
          expect(s2.profiles.any((p) => p.name == 'LiveProfile'), isTrue);
          expect(s2.profiles.any((p) => p.name == 'BackupProfile'), isFalse);

          // Part B — unverified post-commit/recovery barrier locks BOTH RecoveryBarrier & Android native barrier!
          await s2.recoveryBarrier.activate(
            reason: 'RESTORE_VERIFICATION_FAILED',
            message: 'post-commit verification failed',
            source: 'restore',
          );
        } finally {
          await s2.close();
          s2.dispose();
        }

        // 4. Restart with active unverified barrier: must enter RecoveryRequired, lock Android native barrier,
        // and refuse new connect() until verifyAndClearRecoveryBarrier() proves clean state!
        nativeBarrier = false;
        final s3 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: AndroidCore(),
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          expect(s3.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
          expect(s3.activeRecoveryBarrier, isNotNull);
          expect(nativeBarrier, isTrue, reason: 'Android native restore barrier must be locked on RecoveryRequired');

          // Verify and clear recovery barrier -> returns to Idle & clears Android native barrier!
          final cleared = await s3.verifyAndClearRecoveryBarrier();
          expect(cleared, isTrue);
          expect(nativeBarrier, isFalse);
          expect(s3.activeRecoveryBarrier, isNull);
          expect(s3.runtimeFacts.deploymentPhase, DeploymentPhase.idle);
          expect(s3.runtimeFacts.outcome, SessionOutcome.idle);
        } finally {
          await s3.close();
          s3.dispose();
        }
      } finally {
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('IT-03: Windows v6 TUN lifecycle: deploy -> restart -> reacquire & renew -> renew failure degrades -> disconnect cleans up', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-it03');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      final core = _ITCore(ctl.port, 'win-core-it03');
      final tun = _ITV6TunService();
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.sysProxy': true,
          'desktop.tun': true,
        });
        final prefs = await SharedPreferences.getInstance();

        final s1 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunService: tun,
          tunSupportedOverride: true,
          tunLeaseRenewIntervalOverride: const Duration(milliseconds: 40),
        );
        try {
          final p = (await s1.createLocalProfile('WinTun', _yamlA))!;
          await s1.setActive(p);
          await s1.connect();
          expect(s1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          expect(tun.active, isTrue);
          expect(tun.coreInstanceId, 'win-core-it03');
          expect(tun.configHash, s1.activeDeployment!.contentHash);
        } finally {
          await s1.close();
          s1.dispose();
        }

        // Restart instance 2: verifies all TUN identity fields, reacquires session, renews TUN lease!
        final s2 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunService: tun,
          tunSupportedOverride: true,
          tunLeaseRenewIntervalOverride: const Duration(milliseconds: 35),
        );
        try {
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          expect(s2.runtimeFacts.outcome, SessionOutcome.active);
          expect(s2.isTunLeaseRenewActive, isTrue);
          expect(s2.session.isHeartbeatActive, isTrue);

          // Inject TUN lease renew rejection -> MUST degrade and NEVER swallow error!
          tun.failNextRenew = true;
          await Future<void>.delayed(const Duration(milliseconds: 110));
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.degraded);
          expect(s2.runtimeFacts.outcome, SessionOutcome.degraded);
          expect(s2.runtimeFacts.errors.any((e) => e.code == 'TUN_LEASE_RENEW_FAILED'), isTrue);

          // Clean disconnect restores sysproxy, stops TUN, stops core, clears DeploymentStore.
          await s2.disconnect();
          expect(tun.active, isFalse);
          expect(core.isRunning, isFalse);
          expect((await DeploymentStore(dir).read()).status, DeploymentLoadStatus.missing);
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.idle);
        } finally {
          await s2.close();
          s2.dispose();
        }
      } finally {
        core.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('IT-04: Multi-instance ownership race fences mid-apply, compensates orphan core, and blocks stale disconnect/sysproxy', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-it04');
      final coreA = _ITCore(ctl.port, 'core-A-it04')
        ..onStartEntered = Completer<void>()
        ..startGate = Completer<void>();
      final tunA = _ITV6TunService();
      final coordB = SessionCoordinator(dataDir: dir);
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.sysProxy': true,
          'desktop.tun': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final sA = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: coreA,
          prefs: prefs,
          dataDir: dir,
          tunService: tunA,
          tunSupportedOverride: true,
        );
        try {
          final p = (await sA.createLocalProfile('RaceProfile', _yamlA))!;
          await sA.setActive(p);

          final fA = sA.connect();
          await coreA.onStartEntered!.future;

          // Instance B takes over ownership mid-apply and persists its deployment.
          final depB = PersistedDeploymentRecord(
            deploymentId: 'dep-it04-B',
            profileId: 5,
            phase: DeploymentPhase.active,
            configVersion: 1,
            contentHash: 'hash-it04-B',
            coreInstanceId: 'core-B-it04',
            catalogEpoch: sA.session.catalogEpoch,
            mixedPort: mixed.port,
            sysproxyRequested: true,
            tunMode: 'none',
            tunIpv6: false,
            processFilterEnabled: false,
            processFilterRuleCount: 0,
            deployedAtMs: DateTime.now().millisecondsSinceEpoch,
            updatedAtMs: DateTime.now().millisecondsSinceEpoch,
          );
          final take = await coordB.submit(
            CommandEnvelope(
              clientId: 'B',
              requestId: 'it04-take',
              catalogEpoch: sA.session.catalogEpoch,
              command: 'connect',
              payload: const {'forceTakeover': true},
            ),
            (ctxB) async {
              await ctxB.runFencedSideEffect!<void>((_) => DeploymentStore(dir).save(depB));
              return SessionExecResult(
                state: ReceiptState.succeeded,
                snapshot: RuntimeFactsSnapshot.initial(),
                deploymentId: depB.deploymentId,
              );
            },
          );
          expect(take.status, SubmitStatus.accepted);

          coreA.startGate!.complete();
          await fA;

          // A compensated orphan core, touched ZERO global resources, and stale disconnect/sysproxy are blocked!
          expect(coreA.stopCount, 1);
          expect(coreA.sysProxySetCount, 0);
          expect(tunA.startCalls, 0);

          await sA.disconnect();
          await sA.setSystemProxy(false);
          expect(coreA.sysProxyClearCount, 0);
          final stored = await DeploymentStore(dir).read();
          expect(stored.status, DeploymentLoadStatus.valid);
          expect(stored.record!.deploymentId, 'dep-it04-B');
        } finally {
          await sA.close();
          sA.dispose();
        }
      } finally {
        await coordB.shutdown();
        coreA.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('IT-05: Tampered v2 snapshot enters RecoveryRequired and FSM blocks unverified bypasses with consistent Outcome', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-it05');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      final core = _ITCore(ctl.port, 'core-it05', sysProxy: false);
      try {
        SharedPreferences.setMockInitialValues({'net.mixedPort': mixed.port});
        final prefs = await SharedPreferences.getInstance();

        final s1 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          final p = (await s1.createLocalProfile('SnapCheck', _yamlA))!;
          await s1.setActive(p);
          await s1.connect();
          expect(s1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
        } finally {
          await s1.close();
          s1.dispose();
        }

        // Tamper the persisted snapshot on disk (corrupt bindingSlots element)
        final store = DeploymentStore(dir);
        final rawMap = jsonDecode(await store.file.readAsString()) as Map<String, dynamic>;
        (rawMap['deploymentSnapshot'] as Map<String, dynamic>)['bindingSlots'] = ['corrupt-entry'];
        await store.file.writeAsString(jsonEncode(rawMap));

        // Restart: must enter RecoveryRequired (never Active!)
        final s2 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
          expect(s2.runtimeFacts.outcome, SessionOutcome.recoveryRequired);

          // Attempting RecoveryRequired -> Recovering -> Active WITHOUT RecoveryVerificationProof MUST fail!
          expect(
            s2.attemptDeploymentPhaseTransition(DeploymentPhase.recovering, source: 'bypass', reason: 'try').accepted,
            isTrue,
          );
          final bypass = s2.attemptDeploymentPhaseTransition(
            DeploymentPhase.active,
            source: 'bypass',
            reason: 'skip_recovery_proof',
            activationProof: DeploymentActivationProof(
              generation: s2.session.generation,
              deploymentId: 'fake',
              configHash: 'fake',
              source: 'bypass',
              verifiedAtMs: DateTime.now().millisecondsSinceEpoch,
              coreOn: true,
              allRequestedResourcesOn: true,
            ),
          );
          expect(bypass.accepted, isFalse);
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.recovering);
          expect(s2.runtimeFacts.outcome, isNot(SessionOutcome.active));
        } finally {
          await s2.close();
          s2.dispose();
        }
      } finally {
        core.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('IT-06: Ordered async shutdown barrier drains heartbeat, TUN renew, revoke, and journal writes before dir delete', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-it06');
      final core = _ITCore(ctl.port, 'core-it06');
      final tun = _ITV6TunService();
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.sysProxy': true,
          'desktop.tun': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final s = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunService: tun,
          tunSupportedOverride: true,
          tunLeaseRenewIntervalOverride: const Duration(milliseconds: 20),
        );
        final p = (await s.createLocalProfile('ShutdownTest', _yamlA))!;
        await s.setActive(p);
        await s.connect();
        expect(s.runtimeFacts.deploymentPhase, DeploymentPhase.active);

        // Inject a deliberate delay into journal persistence and trigger revoke right before close().
        var persistedBeforeCloseDone = false;
        var closeDone = false;
        s.session.onBeforePersistJournal = () async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          expect(closeDone, isFalse, reason: 'journal write must NEVER run after close() returns!');
          persistedBeforeCloseDone = true;
        };

        core.emitStatus(const CoreStatus(CoreState.idle, revoked: true, error: 'vpn revoked at exit'));
        // Allow 1 event-loop turn so _onStatus receives the broadcast event and starts revoke before close().
        await Future<void>.delayed(Duration.zero);
        await s.close();
        closeDone = true;
        s.dispose();

        expect(persistedBeforeCloseDone, isTrue);
        expect(s.session.isClosed, isTrue);
        expect(s.isTunLeaseRenewActive, isFalse);

        // Deleting dataDir immediately after close() MUST succeed cleanly without PathAccessException!
        await dir.delete(recursive: true);
        expect(await dir.exists(), isFalse);
      } finally {
        core.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });
  });
}
