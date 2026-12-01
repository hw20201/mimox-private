import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/deployment_store.dart';
import 'package:mimox/app/recovery_barrier.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/session_coordinator.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _yamlAlpha = '''
proxies:
  - name: NodeAlpha
    type: ss
    server: 10.0.1.1
    port: 443
    cipher: aes-128-gcm
    password: pass
proxy-groups:
  - name: PROXY
    type: select
    proxies: [NodeAlpha, DIRECT]
rules:
  - MATCH,PROXY
''';

Future<({HttpServer ctl, ServerSocket mixed})> _mockCoreServer() async {
  final ctl = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  ctl.listen((req) async {
    req.response.headers.contentType = ContentType.json;
    if (req.uri.path == '/version') {
      req.response.write('{"version":"mihomo-test"}');
    } else if (req.uri.path == '/proxies') {
      req.response.write(jsonEncode({
        'proxies': {
          'PROXY': {
            'type': 'Selector',
            'now': 'NodeAlpha',
            'all': ['NodeAlpha', 'DIRECT'],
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

class _ScenarioCore extends CoreController {
  _ScenarioCore(this.ctlPort, {required this.instId, this.running = false, this.startDelay});
  final int ctlPort;
  final String instId;
  bool running;
  final Completer<void>? startDelay;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  int startCalls = 0;

  void emitStatus(CoreStatus s) {
    if (s.revoked || s.state == CoreState.idle) running = false;
    _ctrl.add(s);
  }

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  String? get instanceId => running ? instId : null;
  @override
  Future<bool> start(StartRequest req) async {
    startCalls++;
    if (startDelay != null) await startDelay!.future;
    running = true;
    _ctrl.add(CoreStatus(CoreState.running, instanceId: instId, generation: startCalls));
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

  group('Third-stage cross-module integration scenarios (A, C, D, E, F)', () {
    test('Scenario A: Windows dual-session competition prevents takeover, unauthorized stop, and stale overwrite', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-scen-a-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      var clk = DateTime(2026, 12, 1, 18, 0, 0);
      final sessA = SessionCoordinator(dataDir: dir, initialCatalogEpoch: 'e1', now: () => clk);
      final sessB = SessionCoordinator(dataDir: dir, initialCatalogEpoch: 'e1', now: () => clk);
      addTearDown(() {
        sessA.dispose();
        sessB.dispose();
      });

      // 1. A connects
      final aConn = await sessA.submit(
        const CommandEnvelope(clientId: 'win-A', requestId: 'a-conn', catalogEpoch: 'e1', command: 'connect'),
        (ctx) async {
          await ctx.runFencedSideEffect!<void>((_) async {});
          return SessionExecResult(
            state: ReceiptState.succeeded,
            deploymentId: 'dep-A1',
            snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
          );
        },
      );
      expect(aConn.status, SubmitStatus.accepted);

      // 2. B attempts takeover -> ownershipConflict
      final bTakeover = await sessB.submit(
        const CommandEnvelope(clientId: 'win-B', requestId: 'b-conn', catalogEpoch: 'e1', command: 'connect'),
        (ctx) async => SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial()),
      );
      expect(bTakeover.status, SubmitStatus.ownershipConflict);

      // 3. A renews lease cleanly
      clk = clk.add(const Duration(seconds: 30));
      expect(await sessA.renewLease(expectedGeneration: aConn.receipt!.generation), isTrue);

      // 4. B attempts stop/disconnect -> ownershipConflict
      final bStop = await sessB.submit(
        const CommandEnvelope(clientId: 'win-B', requestId: 'b-stop', catalogEpoch: 'e1', command: 'disconnect'),
        (ctx) async => SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial()),
      );
      expect(bStop.status, SubmitStatus.ownershipConflict);

      // 5. A switches node/profile cleanly
      final aSwitch = await sessA.submit(
        const CommandEnvelope(clientId: 'win-A', requestId: 'a-sw', catalogEpoch: 'e1', command: 'switch', payload: {'node': 'N2'}),
        (ctx) async {
          await ctx.runFencedSideEffect!<void>((_) async {});
          return SessionExecResult(
            state: ReceiptState.succeeded,
            deploymentId: 'dep-A2',
            snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
          );
        },
      );
      expect(aSwitch.status, SubmitStatus.accepted);

      // 6. A is revoked -> B can now acquire cleanly, and old A cannot overwrite B!
      await sessA.revoke(
        clientId: 'platform',
        requestId: 'a-rev',
        cleanup: (_) async => SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial()),
      );
      final bWin = await sessB.submit(
        const CommandEnvelope(clientId: 'win-B', requestId: 'b-win', catalogEpoch: 'e1', command: 'connect'),
        (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: 'dep-B1',
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        ),
      );
      expect(bWin.status, SubmitStatus.accepted);
      expect(await sessA.verifyOwnership(), isFalse);
      expect(await sessB.verifyOwnership(expectedGeneration: bWin.receipt!.generation), isTrue);
    });

    test('Scenario C: Android VPN onRevoke bumps generation and blocks delayed deployment callback', () async {
      final srv = await _mockCoreServer();
      addTearDown(() async {
        await srv.ctl.close(force: true);
        await srv.mixed.close();
      });
      final dir = await Directory.systemTemp.createTemp('mimox-scen-c-');
      addTearDown(() async {
        for (var i = 0; i < 10; i++) {
          if (!await dir.exists()) return;
          try {
            await dir.delete(recursive: true);
            return;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      });
      SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port});
      final prefs = await SharedPreferences.getInstance();

      final startGate = Completer<void>();
      final core = _ScenarioCore(srv.ctl.port, instId: 'android-vpn-1', startDelay: startGate);
      final state = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: core,
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await state.db.close();
        state.dispose();
      });
      final pid = (await state.createLocalProfile('AndroidP', _yamlAlpha))!;
      await state.setActive(pid);

      // Start connect (pauses inside core.start while VPN is being established)
      final connectFuture = state.connect();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final genBeforeRevoke = state.session.generation;

      // System invokes onRevoke!
      core.emitStatus(const CoreStatus(
        CoreState.idle,
        revoked: true,
        error: 'VPN revoked by Android',
        instanceId: 'android-vpn-1',
        generation: 99,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(state.session.generation, greaterThan(genBeforeRevoke));

      // Delayed start callback completes AFTER revoke -> MUST NOT resurrect Active or commit deployment!
      startGate.complete();
      await connectFuture;
      expect(state.runtimeFacts.deploymentPhase, isNot(DeploymentPhase.active));
      expect(state.activeDeployment, isNull);
      // Direct late FSM attempt with revoked generation is also rejected!
      final lateFsm = state.attemptDeploymentPhaseTransition(
        DeploymentPhase.active,
        source: 'late_android_cb',
        reason: 'stale_complete',
        generation: genBeforeRevoke,
      );
      expect(lateFsm.accepted, isFalse);
    });

    test('Scenario D: Android restore process death mid-file-swap preserves barrier & blocks old config restart', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-scen-d-');
      final home = await Directory('${dir.path}/mihomo').create();
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final srcDir = await Directory.systemTemp.createTemp('mimox-scen-d-src-');
      final srcHome = await Directory('${srcDir.path}/mihomo').create();
      final srcDb = AppDb(NativeDatabase.memory());
      final srcRepo = ProfileRepo(srcDb, srcDir);
      final subId = await srcRepo.createSubscription(url: 'https://sub.example/d', name: 'RestoredSub');
      await srcRepo.applySubscriptionContent(subId, FetchResult(body: _yamlAlpha));
      final backup = readBackup(await buildBackup(
        db: srcDb,
        dataDir: srcDir,
        mihomoHome: srcHome,
        settings: {'net.mixedPort': 7897},
        repo: srcRepo,
      ));
      await srcDb.close();
      await srcDir.delete(recursive: true);

      // Simulate Android channel tracking barrier state across process death!
      var androidBarrierActive = false;
      const channel = MethodChannel('mimox/core');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          if (call.method == 'setRestoreBarrier') {
            androidBarrierActive = call.arguments['active'] == true;
            return true;
          }
          if (call.method == 'clearSnapshot') return true;
          return null;
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      });

      final dbFile = File('${dir.path}/live.sqlite');
      final db1 = AppDb(NativeDatabase(dbFile));
      await AndroidCore().setRestoreBarrier(true);
      expect(androidBarrierActive, isTrue);

      // Simulate hard process death mid-file-swap after DB commit
      await expectLater(
        restoreBackup(
          backup,
          db: db1,
          dataDir: dir,
          mihomoHome: home,
          targetEpoch: 'epoch-d-crash',
          verifySystemState: () async => null,
          injectCrashAt: (stage) {
            if (stage == 'during_files_swap') simulateRestoreCrash(stage);
          },
        ),
        throwsA(anything),
      );
      await db1.close();

      // Process died: both local RecoveryBarrier AND Android native barrier remain ACTIVE!
      expect(await RecoveryBarrier(dir).isActive(), isTrue);
      expect(androidBarrierActive, isTrue);

      // Process restarts -> AppState._init rolls forward with real system verification!
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final restarted = await AppState.openForTest(
        db: AppDb(NativeDatabase(dbFile)),
        core: AndroidCore(),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await restarted.db.close();
        restarted.dispose();
      });

      expect((await restarted.repo.catalogMeta()).catalogEpoch, 'epoch-d-crash');
      expect(await RecoveryBarrier(dir).isActive(), isFalse);
      final profiles = await restarted.db.select(restarted.db.profiles).get();
      expect(profiles.any((p) => p.name == 'RestoredSub'), isTrue);
    });

    test('Scenario E: DB modified to B without redeploying -> restart restores immutable snapshot A', () async {
      final srv = await _mockCoreServer();
      addTearDown(() async {
        await srv.ctl.close(force: true);
        await srv.mixed.close();
      });
      final dir = await Directory.systemTemp.createTemp('mimox-scen-e-');
      final dbFile = File('${dir.path}/scen-e.sqlite');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port});
      final prefs = await SharedPreferences.getInstance();

      final s1 = await AppState.openForTest(
        db: AppDb(NativeDatabase(dbFile)),
        core: _ScenarioCore(srv.ctl.port, instId: 'core-e-1'),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      final pid = (await s1.createLocalProfile('P', _yamlAlpha))!;
      await s1.setActive(pid);
      await s1.connect();
      final depA = s1.activeDeployment!;
      final nodeId = depA.gen.nodeIdByName['NodeAlpha']!;
      await s1.repo.setRemark(nodeId, 'NodeBetaEdited');
      await s1.db.close();
      s1.dispose();

      final s2 = await AppState.openForTest(
        db: AppDb(NativeDatabase(dbFile)),
        core: _ScenarioCore(srv.ctl.port, instId: 'core-e-1', running: true),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await s2.db.close();
        s2.dispose();
      });

      expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
      expect(s2.activeDeployment!.planId, depA.planId);
      expect(s2.activeDeployment!.gen.nodeIdByName.containsKey('NodeAlpha'), isTrue);
      expect(s2.activeDeployment!.gen.nodeIdByName.containsKey('NodeBetaEdited'), isFalse);
    });

    test('Scenario F: Truncated session journal on restart enters RecoveryRequired and blocks new deployment', () async {
      final srv = await _mockCoreServer();
      addTearDown(() async {
        await srv.ctl.close(force: true);
        await srv.mixed.close();
      });
      final dir = await Directory.systemTemp.createTemp('mimox-scen-f-');
      final dbFile = File('${dir.path}/scen-f.sqlite');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port});
      final prefs = await SharedPreferences.getInstance();

      final s1 = await AppState.openForTest(
        db: AppDb(NativeDatabase(dbFile)),
        core: _ScenarioCore(srv.ctl.port, instId: 'core-f-1'),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      final pid = (await s1.createLocalProfile('P', _yamlAlpha))!;
      await s1.setActive(pid);
      await s1.connect();
      await s1.db.close();
      s1.dispose();

      // Truncate session/journal.json!
      final jf = File('${dir.path}/session/journal.json');
      final orig = await jf.readAsString();
      final truncated = orig.substring(0, orig.length ~/ 3);
      await jf.writeAsString(truncated, flush: true);

      // Restart with core still running -> MUST NOT claim Active, MUST enter RecoveryRequired, MUST block new deploy!
      final core2 = _ScenarioCore(srv.ctl.port, instId: 'core-f-1', running: true);
      final s2 = await AppState.openForTest(
        db: AppDb(NativeDatabase(dbFile)),
        core: core2,
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );
      addTearDown(() async {
        await s2.db.close();
        s2.dispose();
      });

      expect(s2.session.journalCorrupt, isTrue);
      expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(s2.activeRecoveryBarrier?.reason, 'SESSION_JOURNAL_CORRUPT');
      expect(s2.activeDeployment, isNull);
      expect(await jf.readAsString(), truncated, reason: 'corrupt journal must be preserved untouched');

      await s2.connect();
      expect(core2.startCalls, 0, reason: 'new deployment must be blocked while session journal is corrupt');
    });
  });
}
