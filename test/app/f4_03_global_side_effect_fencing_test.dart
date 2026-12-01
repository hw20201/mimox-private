import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/deployment_store.dart';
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

class _ControlledCore extends CoreController {
  _ControlledCore(this.ctlPort, this.instId);

  final int ctlPort;
  final String instId;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool _running = false;
  int startCount = 0;
  int stopCount = 0;
  int sysproxySetCount = 0;
  int sysproxyClearCount = 0;

  Completer<void>? startGate;
  Completer<void>? onStartEntered;
  Completer<void>? sysproxyClearGate;
  Completer<void>? onSysproxyClearEntered;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => _running;
  @override
  String? get instanceId => _running ? instId : null;
  @override
  bool get supportsSystemProxy => true;

  void emitStatus(CoreStatus s) {
    if (s.state == CoreState.idle || s.revoked) {
      _running = false;
    } else if (s.state == CoreState.running) {
      _running = true;
    }
    if (!_ctrl.isClosed) _ctrl.add(s);
  }

  @override
  Future<bool> start(StartRequest req) async {
    startCount++;
    onStartEntered?.complete();
    if (startGate != null) {
      await startGate!.future;
    }
    _running = true;
    if (!_ctrl.isClosed) {
      _ctrl.add(CoreStatus(
        CoreState.running,
        instanceId: instId,
        generation: startCount,
        deploymentId: req.deploymentId,
        configHash: req.configHash ?? sha256.convert(utf8.encode(req.configYaml)).toString(),
        initialized: true,
      ));
    }
    return true;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    _running = false;
    if (!_ctrl.isClosed) {
      _ctrl.add(const CoreStatus(CoreState.idle, initialized: true));
    }
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async => null;

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};

  @override
  Future<ControllerEndpoint?> endpoint() async => _running ? TcpEndpoint('127.0.0.1', ctlPort, '') : null;

  @override
  Future<SystemProxyResult> inspectSystemProxy() async => SystemProxyResult.noop;

  @override
  Future<SystemProxyResult> setSystemProxyDetailed(bool enabled, {int port = 7890, bool force = false}) async {
    if (enabled) {
      sysproxySetCount++;
      return SystemProxyResult.applied;
    }
    sysproxyClearCount++;
    if (onSysproxyClearEntered != null && !onSysproxyClearEntered!.isCompleted) {
      onSysproxyClearEntered!.complete();
    }
    if (sysproxyClearGate != null) {
      await sysproxyClearGate!.future;
    }
    return const SystemProxyResult(status: 'restored', classification: 'matches_applied', restored: true);
  }

  @override
  void dispose() {
    if (!_ctrl.isClosed) _ctrl.close();
  }
}

class _CountingV6TunService extends TunService {
  _CountingV6TunService();

  int startCalls = 0;
  int stopCalls = 0;
  bool active = false;

  TunStatus _snap() => TunStatus(
        installed: true,
        running: active,
        version: TunStatus.wantVersion,
        build: '99.0.0',
        capabilities: const ['lease'],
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
    return _snap();
  }

  @override
  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    active = false;
    return _snap();
  }

  @override
  Future<TunStatus> stopProxify({String? owner, String? leaseId, int? generation}) async {
    stopCalls++;
    active = false;
    return _snap();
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

  group('F4-03 unified fencing across all global side effects', () {
    test('F4-03-A: ownership lost mid-apply stops orphaned core and blocks DeploymentStore/sysproxy/TUN writes', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f403-a');
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.sysProxy': true,
          'desktop.tun': true,
        });
        final prefs = await SharedPreferences.getInstance();

        final coreA = _ControlledCore(ctl.port, 'core-A')
          ..onStartEntered = Completer<void>()
          ..startGate = Completer<void>();
        final tunA = _CountingV6TunService();
        final sA = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: coreA,
          prefs: prefs,
          dataDir: dir,
          tunService: tunA,
          tunSupportedOverride: true,
        );
        // Competing Session B sharing the same dataDir (simulating another instance/process).
        final coordB = SessionCoordinator(dataDir: dir);
        try {
          final pid = (await sA.createLocalProfile('F403A', _yaml))!;
          await sA.setActive(pid);

          // Start connect on A; pause inside coreA.start().
          final connectA = sA.connect();
          await coreA.onStartEntered!.future;

          // Instance B forcibly takes over session ownership & writes its own DeploymentStore record!
          final depB = PersistedDeploymentRecord(
            deploymentId: 'dep-owner-B',
            profileId: 99,
            phase: DeploymentPhase.active,
            configVersion: 1,
            contentHash: 'hash-B',
            coreInstanceId: 'core-B',
            catalogEpoch: sA.session.catalogEpoch,
            mixedPort: 7890,
            sysproxyRequested: true,
            tunMode: 'none',
            tunIpv6: false,
            processFilterEnabled: false,
            processFilterRuleCount: 0,
            deployedAtMs: DateTime.now().millisecondsSinceEpoch,
            updatedAtMs: DateTime.now().millisecondsSinceEpoch,
          );
          final takeReply = await coordB.submit(
            CommandEnvelope(
              clientId: 'instance-B',
              requestId: 'takeover-1',
              catalogEpoch: sA.session.catalogEpoch,
              command: 'connect',
              payload: const {'forceTakeover': true},
            ),
            (ctxB) async {
              await ctxB.runFencedSideEffect!<void>((_) async {
                await DeploymentStore(dir).save(depB);
              });
              return SessionExecResult(
                state: ReceiptState.succeeded,
                snapshot: RuntimeFactsSnapshot.initial(),
                deploymentId: depB.deploymentId,
              );
            },
          );
          expect(takeReply.status, SubmitStatus.accepted);

          // Now unblock coreA.start(): A must detect lost ownership, stop its own orphan core,
          // and NEVER touch sysproxy, TUN, or DeploymentStore!
          coreA.startGate!.complete();
          await connectA;

          expect(coreA.stopCount, 1, reason: 'fenced instance must compensate by stopping its own orphaned core');
          expect(coreA.isRunning, isFalse);
          expect(coreA.sysproxySetCount, 0, reason: 'fenced instance must NOT mutate OS system proxy');
          expect(tunA.startCalls, 0, reason: 'fenced instance must NOT start TUN');

          // Instance B's DeploymentStore record MUST remain completely intact!
          final stored = await DeploymentStore(dir).read();
          expect(stored.status, DeploymentLoadStatus.valid);
          expect(stored.record!.deploymentId, 'dep-owner-B');
          expect(stored.record!.coreInstanceId, 'core-B');
        } finally {
          await coordB.shutdown();
          await sA.close();
          sA.dispose();
        }
      } finally {
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-03-B: stale instance calling disconnect after ownership takeover is completely fenced', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f403-b');
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.sysProxy': true,
          'desktop.tun': true,
        });
        final prefs = await SharedPreferences.getInstance();

        final coreA = _ControlledCore(ctl.port, 'core-A');
        final tunA = _CountingV6TunService();
        final sA = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: coreA,
          prefs: prefs,
          dataDir: dir,
          tunService: tunA,
          tunSupportedOverride: true,
        );
        final coordB = SessionCoordinator(dataDir: dir);
        try {
          final pid = (await sA.createLocalProfile('F403B', _yaml))!;
          await sA.setActive(pid);
          await sA.connect();
          expect(sA.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          final depAId = sA.activeDeployment!.deploymentId;

          // Instance B takes over ownership on disk.
          final takeReply = await coordB.submit(
            CommandEnvelope(
              clientId: 'instance-B',
              requestId: 'takeover-b',
              catalogEpoch: sA.session.catalogEpoch,
              command: 'connect',
              payload: const {'forceTakeover': true},
            ),
            (ctxB) async => SessionExecResult(
              state: ReceiptState.succeeded,
              snapshot: RuntimeFactsSnapshot.initial(),
              deploymentId: 'dep-B',
            ),
          );
          expect(takeReply.status, SubmitStatus.accepted);

          final stopBefore = coreA.stopCount;
          final sysClearBefore = coreA.sysproxyClearCount;
          final tunStopBefore = tunA.stopCalls;

          // Stale Instance A attempts disconnect(): MUST be blocked by ownershipConflict!
          await sA.disconnect();

          expect(coreA.stopCount, stopBefore);
          expect(coreA.sysproxyClearCount, sysClearBefore);
          expect(tunA.stopCalls, tunStopBefore);
          final stored = await DeploymentStore(dir).read();
          expect(stored.status, DeploymentLoadStatus.valid);
          expect(stored.record!.deploymentId, depAId);
        } finally {
          await coordB.shutdown();
          await sA.close();
          sA.dispose();
        }
      } finally {
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-03-C: ownership lost mid-disconnect fences remaining TUN stop, core stop, and DeploymentStore clear', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f403-c');
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.sysProxy': true,
          'desktop.tun': true,
        });
        final prefs = await SharedPreferences.getInstance();

        final coreA = _ControlledCore(ctl.port, 'core-A');
        final tunA = _CountingV6TunService();
        final sA = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: coreA,
          prefs: prefs,
          dataDir: dir,
          tunService: tunA,
          tunSupportedOverride: true,
        );
        final coordB = SessionCoordinator(dataDir: dir);
        await coordB.open();
        try {
          final pid = (await sA.createLocalProfile('F403C', _yaml))!;
          await sA.setActive(pid);
          await sA.connect();
          expect(sA.runtimeFacts.deploymentPhase, DeploymentPhase.active);

          // Pause inside sysproxy clear during disconnect while another owner takes over.
          // Note: sysproxy clear holds the cross-process lock, so we release it immediately
          // after letting B queue up, OR simulate takeover via revoke/forceTakeover between
          // sysproxy clear and TUN stop by injecting takeover in onSysproxyClearEntered -> wait:
          // Since _runFenced holds the OS lock during sysproxyClear, we test fencing right after
          // sysproxyClear returns by running coordB takeover concurrently (it awaits the lock and
          // grabs ownership BEFORE disconnect's next _runFenced step acquires the lock!).
          coreA.onSysproxyClearEntered = Completer<void>();
          coreA.sysproxyClearGate = Completer<void>();

          final discFuture = sA.disconnect();
          await coreA.onSysproxyClearEntered!.future;

          // Queue B's forceTakeover right behind A's sysproxy step.
          final takeFuture = coordB.submit(
            CommandEnvelope(
              clientId: 'instance-B',
              requestId: 'takeover-mid-disc',
              catalogEpoch: sA.session.catalogEpoch,
              command: 'connect',
              payload: const {'forceTakeover': true},
            ),
            (ctxB) async {
              return SessionExecResult(
                state: ReceiptState.succeeded,
                snapshot: RuntimeFactsSnapshot.initial(),
                deploymentId: 'dep-B-mid',
              );
            },
          );
          // Give takeFuture a microtask to enqueue on the lock, then release sysproxy clear.
          await Future<void>.delayed(const Duration(milliseconds: 20));
          coreA.sysproxyClearGate!.complete();

          final takeReply = await takeFuture;
          await discFuture;
          expect(takeReply.status, SubmitStatus.accepted);
          expect(tunA.stopCalls, 0, reason: 'fenced disconnect must NOT stop TUN after B took over');
          expect(coreA.stopCount, 0, reason: 'fenced disconnect must NOT stop core after B took over');
          final stored = await DeploymentStore(dir).read();
          expect(stored.status, DeploymentLoadStatus.valid, reason: 'fenced disconnect must NOT clear DeploymentStore');
        } finally {
          await coordB.shutdown();
          await sA.close();
          sA.dispose();
        }
      } finally {
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-03-D: fenced setSystemProxy refuses to mutate OS system proxy after ownership loss', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f403-d');
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.sysProxy': true,
        });
        final prefs = await SharedPreferences.getInstance();

        final coreA = _ControlledCore(ctl.port, 'core-A');
        final sA = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: coreA,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        final coordB = SessionCoordinator(dataDir: dir);
        try {
          final pid = (await sA.createLocalProfile('F403D', _yaml))!;
          await sA.setActive(pid);
          await sA.connect();
          expect(coreA.sysproxySetCount, 1);

          final takeReply = await coordB.submit(
            CommandEnvelope(
              clientId: 'instance-B',
              requestId: 'takeover-sysproxy',
              catalogEpoch: sA.session.catalogEpoch,
              command: 'connect',
              payload: const {'forceTakeover': true},
            ),
            (_) async => SessionExecResult(
              state: ReceiptState.succeeded,
              snapshot: RuntimeFactsSnapshot.initial(),
              deploymentId: 'dep-B-sys',
            ),
          );
          expect(takeReply.status, SubmitStatus.accepted);

          await sA.setSystemProxy(false);
          expect(coreA.sysproxyClearCount, 0, reason: 'fenced instance must NOT clear system proxy');
          expect(sA.lastError, isNotNull);
        } finally {
          await coordB.shutdown();
          await sA.close();
          sA.dispose();
        }
      } finally {
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-03-E: superseded platform revoke cleanup is fenced and preserves newer owner DeploymentStore', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f403-e');
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.sysProxy': true,
        });
        final prefs = await SharedPreferences.getInstance();

        final coreA = _ControlledCore(ctl.port, 'core-A');
        final sA = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: coreA,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        final coordB = SessionCoordinator(dataDir: dir);
        await coordB.open();
        try {
          final pid = (await sA.createLocalProfile('F403E', _yaml))!;
          await sA.setActive(pid);
          await sA.connect();

          coreA.onSysproxyClearEntered = Completer<void>();
          coreA.sysproxyClearGate = Completer<void>();

          // Trigger platform revoke on A; pause inside revoke's sysproxy clear.
          coreA.emitStatus(const CoreStatus(CoreState.idle, revoked: true, error: 'vpn revoked'));
          await coreA.onSysproxyClearEntered!.future;

          // While revoke is paused, Instance B connects & persists a newer deployment record!
          final depB = PersistedDeploymentRecord(
            deploymentId: 'dep-after-revoke-B',
            profileId: 77,
            phase: DeploymentPhase.active,
            configVersion: 1,
            contentHash: 'hash-B2',
            coreInstanceId: 'core-B2',
            catalogEpoch: sA.session.catalogEpoch,
            mixedPort: 7890,
            sysproxyRequested: true,
            tunMode: 'none',
            tunIpv6: false,
            processFilterEnabled: false,
            processFilterRuleCount: 0,
            deployedAtMs: DateTime.now().millisecondsSinceEpoch,
            updatedAtMs: DateTime.now().millisecondsSinceEpoch,
          );
          final takeFuture = coordB.submit(
            CommandEnvelope(
              clientId: 'instance-B',
              requestId: 'connect-after-revoke',
              catalogEpoch: sA.session.catalogEpoch,
              command: 'connect',
              payload: const {'forceTakeover': true},
            ),
            (ctxB) async {
              await ctxB.runFencedSideEffect!<void>((_) async {
                await DeploymentStore(dir).save(depB);
              });
              return SessionExecResult(
                state: ReceiptState.succeeded,
                snapshot: RuntimeFactsSnapshot.initial(),
                deploymentId: depB.deploymentId,
              );
            },
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
          coreA.sysproxyClearGate!.complete();

          final takeReply = await takeFuture;
          await sA.close();
          sA.dispose();

          expect(takeReply.status, SubmitStatus.accepted);
          final stored = await DeploymentStore(dir).read();
          expect(stored.status, DeploymentLoadStatus.valid);
          expect(stored.record!.deploymentId, 'dep-after-revoke-B',
              reason: 'superseded revoke cleanup must NEVER clear newer owner DeploymentStore');
        } finally {
          await coordB.shutdown();
          await sA.close();
          sA.dispose();
        }
      } finally {
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });
  });
}
