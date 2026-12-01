import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/deployment_store.dart';
import 'package:mimox/app/recovery_barrier.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _simpleYaml = '''
proxies:
  - {name: DirectNode, type: socks5, server: 10.0.0.1, port: 1080}
proxy-groups:
  - {name: PROXY, type: select, proxies: [DirectNode, DIRECT]}
rules:
  - MATCH,PROXY
''';

class _LifecycleCore extends CoreController {
  _LifecycleCore(this.ctlPort);
  final int ctlPort;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool _running = false;
  int sysProxyRestores = 0;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => _running;
  @override
  String? get instanceId => _running ? 'core-lifecycle-1' : null;
  @override
  bool get supportsSystemProxy => true;

  @override
  Future<bool> start(StartRequest req) async {
    _running = true;
    _ctrl.add(const CoreStatus(CoreState.running, instanceId: 'core-lifecycle-1', generation: 1));
    return true;
  }

  @override
  Future<void> stop() async {
    _running = false;
    _ctrl.add(const CoreStatus(CoreState.idle, instanceId: 'core-lifecycle-1', generation: 2));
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
    if (!enabled) sysProxyRestores++;
    return enabled
        ? SystemProxyResult.applied
        : const SystemProxyResult(status: 'restored', classification: 'matches_applied', restored: true);
  }

  @override
  void dispose() => _ctrl.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  test('Unified DeploymentPhase state machine enforces legal transitions and blocks direct takeover from recoveryRequired', () {
    // Legal happy path: Idle -> Preparing -> Applying -> Verifying -> Active -> Idle
    expect(DeploymentPhase.idle.canTransitionTo(DeploymentPhase.preparing), isTrue);
    expect(DeploymentPhase.preparing.canTransitionTo(DeploymentPhase.applying), isTrue);
    expect(DeploymentPhase.applying.canTransitionTo(DeploymentPhase.verifying), isTrue);
    expect(DeploymentPhase.verifying.canTransitionTo(DeploymentPhase.active), isTrue);
    expect(DeploymentPhase.active.canTransitionTo(DeploymentPhase.idle), isTrue);

    // Illegal shortcuts
    expect(DeploymentPhase.idle.canTransitionTo(DeploymentPhase.active), isFalse);
    expect(DeploymentPhase.idle.canTransitionTo(DeploymentPhase.applying), isFalse);
    expect(DeploymentPhase.preparing.canTransitionTo(DeploymentPhase.active), isFalse);

    // RecoveryRequired MUST block entering preparing/applying/verifying/active directly!
    expect(DeploymentPhase.recoveryRequired.canTransitionTo(DeploymentPhase.preparing), isFalse);
    expect(DeploymentPhase.recoveryRequired.canTransitionTo(DeploymentPhase.applying), isFalse);
    expect(DeploymentPhase.recoveryRequired.canTransitionTo(DeploymentPhase.verifying), isFalse);
    expect(DeploymentPhase.recoveryRequired.canTransitionTo(DeploymentPhase.active), isFalse);
    expect(DeploymentPhase.recoveryRequired.canTransitionTo(DeploymentPhase.recovering), isTrue);
    expect(DeploymentPhase.recoveryRequired.canTransitionTo(DeploymentPhase.idle), isTrue);
  });

  test('End-to-end normal deploy and clean disconnect clears deployment store and barrier', () async {
    final ctl = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    ctl.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/version') {
        req.response.write('{"version":"mihomo-test"}');
      } else {
        req.response.write('{"proxies":{"PROXY":{"name":"PROXY","type":"Selector","now":"DirectNode","all":["DirectNode","DIRECT"]}}}');
      }
      await req.response.close();
    });
    final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final dir = await Directory.systemTemp.createTemp('mimox-e2e-');
    addTearDown(() async {
      await ctl.close(force: true);
      await mixed.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    SharedPreferences.setMockInitialValues({
      'net.mixedPort': mixed.port,
      'desktop.sysProxy': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final core = _LifecycleCore(ctl.port);
    final state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(() async {
      state.dispose();
      await state.db.close();
    });

    final id = (await state.createLocalProfile('Clean', _simpleYaml))!;
    await state.setActive(id);
    await state.connect();

    expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.active);
    expect(state.runtimeFacts.outcome, SessionOutcome.active);
    expect((await DeploymentStore(dir).read()).status, DeploymentLoadStatus.valid);
    expect(await RecoveryBarrier(dir).isActive(), isFalse);

    await state.disconnect();
    expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.idle);
    expect(state.runtimeFacts.outcome, SessionOutcome.idle);
    expect(state.activeDeployment, isNull);
    expect(core.sysProxyRestores, 1);
    expect((await DeploymentStore(dir).read()).status, DeploymentLoadStatus.missing);
    expect(await RecoveryBarrier(dir).isActive(), isFalse);
  });
}
