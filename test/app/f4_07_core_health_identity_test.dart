import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/desktop_core.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _yaml1 = '''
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

const _yaml2 = '''
proxies:
  - name: Node2
    type: ss
    server: 2.2.2.2
    port: 8443
    cipher: aes-128-gcm
    password: pass2
proxy-groups:
  - name: PROXY
    type: select
    proxies: [Node2]
rules:
  - MATCH,PROXY
''';

class _TrackingCore extends CoreController {
  _TrackingCore(this.ctlPort, {this.instId = 'core-f407'});

  final int ctlPort;
  final String instId;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool running = false;
  bool failNextReload = false;

  final List<({String deploymentId, String configHash, String? leaseId})> syncedIdentities = [];
  String? _depId;
  String? _cfgHash;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  String? get instanceId => running ? instId : null;
  @override
  String? get activeDeploymentId => running ? _depId : null;
  @override
  String? get activeConfigHash => running ? _cfgHash : null;

  @override
  Future<void> syncDeploymentIdentity({
    required String deploymentId,
    required String configHash,
    String? leaseId,
  }) async {
    syncedIdentities.add((deploymentId: deploymentId, configHash: configHash, leaseId: leaseId));
    _depId = deploymentId;
    _cfgHash = configHash;
  }

  @override
  Future<bool> start(StartRequest req) async {
    running = true;
    _depId = req.deploymentId;
    _cfgHash = req.configHash ?? sha256.convert(utf8.encode(req.configYaml)).toString();
    if (!_ctrl.isClosed) {
      _ctrl.add(CoreStatus(
        CoreState.running,
        instanceId: instId,
        generation: 1,
        deploymentId: _depId,
        configHash: _cfgHash,
        initialized: true,
      ));
    }
    return true;
  }

  @override
  Future<void> stop() async {
    running = false;
    _depId = null;
    _cfgHash = null;
    if (!_ctrl.isClosed) _ctrl.add(const CoreStatus(CoreState.idle, initialized: true));
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async {
    if (failNextReload) {
      failNextReload = false;
      return 'injected reload failure';
    }
    _cfgHash = sha256.convert(utf8.encode(configYaml)).toString();
    return null;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};

  @override
  Future<ControllerEndpoint?> endpoint() async => running ? TcpEndpoint('127.0.0.1', ctlPort, '') : null;

  @override
  void dispose() {
    // Kept open across simulated restart; close via closeStub().
  }

  void closeStub() {
    if (!_ctrl.isClosed) _ctrl.close();
  }
}

class _TamperableV6TunService extends TunService {
  _TamperableV6TunService();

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

  TunStatus _snap() => TunStatus(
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
  }) async =>
      _snap();

  @override
  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async {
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

  const coreChannel = MethodChannel('mimox/core');

  group('F4-07 cross-platform core health and full deployment identity verification', () {
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(coreChannel, null);
    });

    test('F4-07-A: AndroidCore.verifyHealth verifies instanceId, deploymentId, configHash, and generation fail-closed', () async {
      Map<String, dynamic> nativeReply = {
        'state': 'RUNNING',
        'initialized': true,
        'revoked': false,
        'instanceId': 'android-inst-1',
        'generation': 4,
        'deploymentId': 'dep-android-1',
        'configHash': 'sha256-aaa',
      };

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(coreChannel, (call) async {
        if (call.method == 'getInitialState') return nativeReply;
        if (call.method == 'updateDeploymentIdentity') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          nativeReply = {
            ...nativeReply,
            'deploymentId': args['deploymentId'],
            'configHash': args['configHash'],
          };
          return null;
        }
        return null;
      });

      final core = AndroidCore();
      final ok = await core.verifyHealth(
        expectedInstanceId: 'android-inst-1',
        expectedDeploymentId: 'dep-android-1',
        expectedConfigHash: 'sha256-aaa',
        expectedGeneration: 4,
      );
      expect(ok.healthy, isTrue, reason: ok.error);

      // Mismatched deploymentId -> fail closed
      final badDep = await core.verifyHealth(
        expectedInstanceId: 'android-inst-1',
        expectedDeploymentId: 'dep-other',
        expectedConfigHash: 'sha256-aaa',
      );
      expect(badDep.healthy, isFalse);

      // Mismatched configHash -> fail closed
      final badHash = await core.verifyHealth(
        expectedInstanceId: 'android-inst-1',
        expectedDeploymentId: 'dep-android-1',
        expectedConfigHash: 'sha256-zzz',
      );
      expect(badHash.healthy, isFalse);

      // Stale generation -> fail closed
      final staleGen = await core.verifyHealth(
        expectedInstanceId: 'android-inst-1',
        expectedDeploymentId: 'dep-android-1',
        expectedConfigHash: 'sha256-aaa',
        expectedGeneration: 5,
      );
      expect(staleGen.healthy, isFalse);

      // Missing deploymentId on native side -> fail closed
      nativeReply = {
        'state': 'RUNNING',
        'initialized': true,
        'revoked': false,
        'instanceId': 'android-inst-1',
        'generation': 4,
        'configHash': 'sha256-aaa',
      };
      final missingDep = await core.verifyHealth(
        expectedInstanceId: 'android-inst-1',
        expectedDeploymentId: 'dep-android-1',
      );
      expect(missingDep.healthy, isFalse);

      // syncDeploymentIdentity updates native identity & verifies cleanly
      await core.syncDeploymentIdentity(deploymentId: 'dep-android-2', configHash: 'sha256-bbb');
      final afterSync = await core.verifyHealth(
        expectedInstanceId: 'android-inst-1',
        expectedDeploymentId: 'dep-android-2',
        expectedConfigHash: 'sha256-bbb',
      );
      expect(afterSync.healthy, isTrue, reason: afterSync.error);
    });

    test('F4-07-B: DesktopCore.verifyHealthEndpoint enforces bearer auth and exact identity fields', () async {
      const secret = 'super-secret-token';
      Map<String, Object?> payload = {
        'ok': true,
        'app': 'mimox-core',
        'running': true,
        'instance_id': 'desktop-1',
        'deployment_id': 'dep-win-1',
        'config_hash': 'hash-win-1',
        'lease_id': 'lease-win-1',
      };

      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => srv.close(force: true));
      srv.listen((req) async {
        if (req.headers.value('Authorization') != 'Bearer $secret') {
          req.response.statusCode = HttpStatus.unauthorized;
          await req.response.close();
          return;
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(payload));
        await req.response.close();
      });
      final addr = '127.0.0.1:${srv.port}';

      // Full match succeeds
      final ok = await DesktopCore.verifyHealthEndpoint(
        healthAddr: addr,
        secret: secret,
        expectedInstanceId: 'desktop-1',
        expectedDeploymentId: 'dep-win-1',
        expectedConfigHash: 'hash-win-1',
        expectedLeaseId: 'lease-win-1',
      );
      expect(ok.healthy, isTrue, reason: ok.error);

      // Wrong secret -> 401 fail closed
      final badAuth = await DesktopCore.verifyHealthEndpoint(
        healthAddr: addr,
        secret: 'wrong-secret',
        expectedInstanceId: 'desktop-1',
      );
      expect(badAuth.healthy, isFalse);

      // Missing deployment_id -> fail closed
      payload = {...payload, 'deployment_id': ''};
      final emptyDep = await DesktopCore.verifyHealthEndpoint(
        healthAddr: addr,
        secret: secret,
        expectedDeploymentId: 'dep-win-1',
      );
      expect(emptyDep.healthy, isFalse);

      // Wrong config_hash -> fail closed
      payload = {...payload, 'deployment_id': 'dep-win-1', 'config_hash': 'hash-stale'};
      final badHash = await DesktopCore.verifyHealthEndpoint(
        healthAddr: addr,
        secret: secret,
        expectedConfigHash: 'hash-win-1',
      );
      expect(badHash.healthy, isFalse);

      // Wrong lease_id -> fail closed
      payload = {...payload, 'config_hash': 'hash-win-1', 'lease_id': 'other-lease'};
      final badLease = await DesktopCore.verifyHealthEndpoint(
        healthAddr: addr,
        secret: secret,
        expectedLeaseId: 'lease-win-1',
      );
      expect(badLease.healthy, isFalse);
    });

    test('F4-07-C: AppState syncs core deployment identity on start, reload, and rollback even with TUN OFF', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f407-c');
      final core = _TrackingCore(ctl.port);
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'desktop.tun': false,
        });
        final prefs = await SharedPreferences.getInstance();
        final s = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          final p1 = (await s.createLocalProfile('P1', _yaml1))!;
          final p2 = (await s.createLocalProfile('P2', _yaml2))!;
          await s.setActive(p1);
          await s.connect();
          expect(s.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          final dep1 = s.activeDeployment!;
          expect(core.syncedIdentities.length, 1);
          expect(core.syncedIdentities.last.deploymentId, dep1.deploymentId);
          expect(core.syncedIdentities.last.configHash, dep1.contentHash);
          expect(core.syncedIdentities.last.leaseId, s.session.instanceId);

          // Hot reload to P2 (still with TUN OFF!): identity MUST sync to dep2!
          await s.setActive(p2);
          final dep2 = s.activeDeployment!;
          expect(dep2.deploymentId, isNot(dep1.deploymentId));
          expect(core.syncedIdentities.length, 2);
          expect(core.syncedIdentities.last.deploymentId, dep2.deploymentId);
          expect(core.syncedIdentities.last.configHash, dep2.contentHash);

          // Failed reload with exact rollback -> identity MUST re-sync back to dep2!
          core.failNextReload = true;
          await s.reapply();
          expect(core.syncedIdentities.length, 3);
          expect(core.syncedIdentities.last.deploymentId, dep2.deploymentId);
          expect(core.syncedIdentities.last.configHash, dep2.contentHash);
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

    test('F4-07-D/E/F: TUN startup reconciliation fails closed on coreInstanceId, configHash, or zero generation mismatch', () async {
      for (final mode in ['bad_core_inst', 'bad_config_hash', 'zero_gen']) {
        final ctl = await _startMockController();
        final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final dir = await Directory.systemTemp.createTemp('mimox-f407-$mode');
        final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
        final core = _TrackingCore(ctl.port, instId: 'core-f407-$mode');
        try {
          SharedPreferences.setMockInitialValues({
            'net.mixedPort': mixed.port,
            'desktop.tun': true,
          });
          final prefs = await SharedPreferences.getInstance();
          final tun = _TamperableV6TunService();

          final s1 = await AppState.openForTest(
            db: AppDb(NativeDatabase(dbFile)),
            core: core,
            prefs: prefs,
            dataDir: dir,
            tunService: tun,
            tunSupportedOverride: true,
          );
          try {
            final pid = (await s1.createLocalProfile('TunCheck', _yaml1))!;
            await s1.setActive(pid);
            await s1.connect();
            expect(s1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          } finally {
            await s1.close();
            s1.dispose();
          }

          // Tamper TUN reported identity before restart!
          if (mode == 'bad_core_inst') tun.coreInstanceId = 'wrong-core-inst';
          if (mode == 'bad_config_hash') tun.configHash = 'wrong-config-hash';
          if (mode == 'zero_gen') tun.generation = 0;

          final s2 = await AppState.openForTest(
            db: AppDb(NativeDatabase(dbFile)),
            core: core,
            prefs: prefs,
            dataDir: dir,
            tunService: tun,
            tunSupportedOverride: true,
          );
          try {
            expect(
              s2.runtimeFacts.deploymentPhase,
              DeploymentPhase.recoveryRequired,
              reason: 'mode=$mode must fail closed into RecoveryRequired, never Active',
            );
            expect(s2.activeRecoveryBarrier?.reason, 'DEPLOYMENT_INCONSISTENT');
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
      }
    });
  });
}
