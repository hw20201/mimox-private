import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _yaml(String name, String ip) => '''
proxies:
  - {name: $name, type: socks5, server: $ip, port: 1080}
proxy-groups:
  - {name: PROXY, type: select, proxies: [$name, DIRECT]}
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
      req.response.write('{"proxies":{"PROXY":{"name":"PROXY","type":"Selector","now":"NodeB","all":["NodeB","DIRECT"]}}}');
    } else {
      req.response.write('{}');
    }
    await req.response.close();
  });
  final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  return (ctl: ctl, mixed: mixed);
}

class _RevocableCore extends CoreController {
  _RevocableCore(this.ctlPort);
  final int ctlPort;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool _running = false;
  String? _inst;

  Completer<bool>? holdFirstStart;
  final startEntered = Completer<void>();
  int sysProxySetCalls = 0;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => _running;
  @override
  String? get instanceId => _inst;
  @override
  bool get supportsSystemProxy => true;

  void emitStatus(CoreStatus s) {
    _running = s.state == CoreState.running && !s.revoked;
    if (s.instanceId != null) _inst = s.instanceId;
    _ctrl.add(s);
  }

  @override
  Future<bool> start(StartRequest req) async {
    if (holdFirstStart != null) {
      final h = holdFirstStart!;
      holdFirstStart = null;
      if (!startEntered.isCompleted) startEntered.complete();
      final ok = await h.future;
      if (ok) {
        _running = true;
        _inst = 'vpn-session-A';
        _ctrl.add(const CoreStatus(CoreState.running, instanceId: 'vpn-session-A', generation: 1));
      }
      return ok;
    }
    _running = true;
    _inst = 'vpn-session-B';
    _ctrl.add(const CoreStatus(CoreState.running, instanceId: 'vpn-session-B', generation: 3));
    return true;
  }

  @override
  Future<void> stop() async {
    _running = false;
    _ctrl.add(const CoreStatus(CoreState.idle, instanceId: 'vpn-session-B', generation: 4));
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
    if (enabled) sysProxySetCalls++;
    return enabled ? SystemProxyResult.applied : SystemProxyResult.noop;
  }

  @override
  void dispose() => _ctrl.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  test('P1-03: Android onRevoke immediately fences Session A so late return cannot pollute Session B', () async {
    final srv = await _mockServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });
    final dir = await Directory.systemTemp.createTemp('mimox-p103-');
    addTearDown(() => dir.delete(recursive: true));

    SharedPreferences.setMockInitialValues({
      'net.mixedPort': srv.mixed.port,
      'desktop.sysProxy': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final core = _RevocableCore(srv.ctl.port);
    final holdA = Completer<bool>();
    core.holdFirstStart = holdA;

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

    final idA = (await state.createLocalProfile('ProfileA', _yaml('NodeA', '10.0.0.1')))!;
    final idB = (await state.createLocalProfile('ProfileB', _yaml('NodeB', '10.0.0.2')))!;

    await state.setActive(idA);
    final genBeforeA = state.session.generation;

    // 1. Session A begins deploying and pauses inside core.start()
    final futureA = state.connect();
    await core.startEntered.future;
    final genDuringA = state.session.generation;
    expect(genDuringA, greaterThan(genBeforeA));

    // 2. Android fires VpnService.onRevoke() while Session A is in-flight!
    core.emitStatus(const CoreStatus(
      CoreState.error,
      error: 'VPN was revoked by the system or another VPN app',
      revoked: true,
      instanceId: 'vpn-session-A',
      generation: 2,
    ));
    await Future<void>.delayed(Duration.zero);

    // Generation MUST increment immediately to fence Session A!
    expect(state.session.generation, greaterThan(genDuringA));
    expect(
      state.session.acceptCallback(fromInstanceId: state.session.instanceId, fromGeneration: genDuringA),
      isFalse,
    );

    // 3. Session A's delayed start now completes late — MUST be fenced and perform ZERO proxy side effects!
    holdA.complete(true);
    await futureA;
    expect(core.sysProxySetCalls, 0, reason: 'fenced Session A must NOT mutate system proxy');
    expect(state.activeDeployment, isNull, reason: 'fenced Session A must NOT commit activeDeployment');

    // 4. Session B starts cleanly on ProfileB
    await state.setActive(idB);
    await state.connect();
    expect(state.runtimeFacts.outcome, SessionOutcome.active);
    expect(state.activeDeployment?.profileId, idB);
    expect(core.sysProxySetCalls, 1);
    final sessionBDeploymentId = state.activeDeployment!.deploymentId;

    // 5. Out-of-order stale event from Session A (generation 1 < 2 on same instanceId) arrives late
    core.emitStatus(const CoreStatus(
      CoreState.idle,
      instanceId: 'vpn-session-B',
      generation: 1, // older than Session B's generation 3!
    ));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Session B MUST remain completely intact!
    expect(state.activeDeployment?.deploymentId, sessionBDeploymentId);
    expect(state.runtimeFacts.outcome, SessionOutcome.active);
  });

  test('P1-03: Kotlin CoreVpnService and MainActivity wire KEY_REVOKED and generation fencing', () {
    final vpnKt = File('android/app/src/main/kotlin/io/github/seweratian/mimox/core/CoreVpnService.kt').readAsStringSync();
    final protoKt = File('android/app/src/main/kotlin/io/github/seweratian/mimox/core/CoreProtocol.kt').readAsStringSync();
    final mainKt = File('android/app/src/main/kotlin/io/github/seweratian/mimox/MainActivity.kt').readAsStringSync();

    expect(protoKt, contains('KEY_REVOKED'));
    expect(vpnKt, contains('lastRevoked = true'));
    expect(vpnKt, contains('expectedSeq != runSeq'));
    expect(vpnKt, contains('CoreProtocol.KEY_REVOKED'));
    expect(mainKt, contains('CoreProtocol.KEY_REVOKED'));
    expect(mainKt, contains('"revoked" to true'));
  });
}
