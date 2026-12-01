import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/runtime_facts.dart';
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
  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  String? get instanceId => running ? 'inst-f405' : null;
  @override
  Future<bool> start(StartRequest req) async {
    running = true;
    _ctrl.add(const CoreStatus(CoreState.running, instanceId: 'inst-f405', generation: 1));
    return true;
  }
  @override
  Future<void> stop() async => running = false;
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => running ? TcpEndpoint('127.0.0.1', ctlPort, '') : null;
  @override
  void dispose() => _ctrl.close();
}

class _LegacyV5TunService extends TunService {
  const _LegacyV5TunService();

  @override
  Future<TunStatus> status() async => const TunStatus(
        installed: true,
        running: false,
        version: 5,
        build: '99.0.0', // even with a high build number, v5 protocol lacks strict lease capability!
      );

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
  }) async =>
      const TunStatus(
        installed: true,
        running: true,
        version: 5,
        build: '99.0.0',
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  group('F4-05 strict Windows Service v6 protocol client enforcement', () {
    test('F4-05-A: wantVersion is v6 and v5 service is refused as strict ownership service (never Active)', () async {
      expect(TunStatus.wantVersion, 6);
      const v5Status = TunStatus(installed: true, running: true, version: 5, build: '99.0.0');
      expect(v5Status.outdated, isTrue);
      expect(v5Status.ownershipProvable, isFalse);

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
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await ctl.close(force: true);
        await mixed.close();
      });

      final dir = await Directory.systemTemp.createTemp('mimox-f405-a-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      SharedPreferences.setMockInitialValues({
        'net.mixedPort': mixed.port,
        'desktop.tun': true,
      });
      final prefs = await SharedPreferences.getInstance();

      final state = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: _CoreStub(ctl.port),
        prefs: prefs,
        dataDir: dir,
        tunService: const _LegacyV5TunService(),
        tunSupportedOverride: true,
      );
      addTearDown(() async {
        await state.close();
        state.dispose();
      });

      final pid = (await state.createLocalProfile('V5Test', _yaml))!;
      await state.setActive(pid);
      await state.connect();

      // Must NOT enter Active when service is legacy v5 without strict ownership verification!
      expect(state.runtimeFacts.deploymentPhase, isNot(DeploymentPhase.active));
      expect(state.runtimeFacts.takeover.observed, ResourceState.unavailable);
      expect(state.runtimeFacts.takeover.userAction, 'update_service');
      expect(state.runtimeFacts.errors.any((e) => e.code == 'SERVICE_OUTDATED'), isTrue);
    });
  });
}
