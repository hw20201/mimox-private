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

class _ControlledCore extends CoreController {
  _ControlledCore(this._ctlPort);

  final int _ctlPort;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool _running = false;

  final List<String> startedYamls = [];
  final List<String> reloadedYamls = [];
  int stopCalls = 0;

  String? Function(String yaml)? onReload;
  Future<bool> Function(StartRequest req)? onStart;
  Future<SystemProxyResult> Function(bool enabled, int port, bool force)? onSysProxy;
  Future<SystemProxyResult> Function(bool force)? onRestoreStale;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;

  @override
  bool get isRunning => _running;

  @override
  bool get supportsSystemProxy => true;

  @override
  Future<bool> start(StartRequest req) async {
    startedYamls.add(req.configYaml);
    if (onStart != null) {
      return onStart!(req);
    }
    _running = true;
    _ctrl.add(const CoreStatus(CoreState.running));
    return true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _running = false;
    _ctrl.add(CoreStatus.idle);
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async {
    reloadedYamls.add(configYaml);
    if (onReload != null) return onReload!(configYaml);
    return null;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};

  @override
  Future<ControllerEndpoint?> endpoint() async =>
      _running ? TcpEndpoint('127.0.0.1', _ctlPort, 'test-secret') : null;

  @override
  Future<SystemProxyResult> setSystemProxyDetailed(bool enabled, {int port = 7890, bool force = false}) async {
    if (onSysProxy != null) return onSysProxy!(enabled, port, force);
    return enabled ? SystemProxyResult.applied : SystemProxyResult.noop;
  }

  @override
  Future<SystemProxyResult> restoreStaleSystemProxyDetailed({bool force = false}) async {
    if (onRestoreStale != null) return onRestoreStale!(force);
    return SystemProxyResult.noop;
  }

  @override
  void dispose() {
    _ctrl.close();
  }
}

class _FakeTunService extends TunService {
  const _FakeTunService();

  @override
  Future<TunStatus> status() async => TunStatus.notInstalled;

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
      TunStatus.notInstalled;

  @override
  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async =>
      const TunStatus(installed: true, version: 5, running: false);

  @override
  Future<TunStatus> stopProxify({String? owner, String? leaseId, int? generation}) async =>
      const TunStatus(installed: true, version: 5, proxify: false);
}

Future<({HttpServer ctl, ServerSocket mixed})> _startMockCoreServers() async {
  final ctl = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  ctl.listen((req) async {
    final path = req.uri.path;
    if (path == '/version') {
      req.response
        ..headers.contentType = ContentType.json
        ..write('{"version":"mihomo-test"}');
      await req.response.close();
    } else if (path == '/proxies') {
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'proxies': {
            'Proxy': {
              'name': 'Proxy',
              'type': 'Selector',
              'now': 'NodeA',
              'all': ['NodeA'],
            },
          },
        }));
      await req.response.close();
    } else if (path == '/traffic') {
      req.response.headers.contentType = ContentType.json;
      req.response.writeln('{"up":0,"down":0}');
      await req.response.close();
    } else if (path == '/logs') {
      req.response.headers.contentType = ContentType.json;
      req.response.writeln('{"type":"info","payload":"ok"}');
      await req.response.close();
    } else {
      req.response
        ..headers.contentType = ContentType.json
        ..write('{}');
      await req.response.close();
    }
  });
  final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  mixed.listen((socket) => socket.destroy());
  return (ctl: ctl, mixed: mixed);
}

String _profileYaml(String nodeName, String serverIp) => '''
proxies:
  - name: $nodeName
    type: ss
    server: $serverIp
    port: 443
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - $nodeName
rules:
  - MATCH,Proxy
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  test('M1-WIN-01 / R1: failed switch A->B restores exact A (not newer C) and exposes double failure', () async {
    final srv = await _startMockCoreServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });

    final dir = await Directory.systemTemp.createTemp('mimox-m1-r1-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port, 'desktop.sysProxy': false});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDb(NativeDatabase.memory());
    final core = _ControlledCore(srv.ctl.port);
    final state = await AppState.openForTest(
      db: db,
      core: core,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    state.applier.healthTimeout = const Duration(milliseconds: 400);
    addTearDown(state.dispose);

    // Create three identifiable profiles: A, B, C
    final idA = (await state.createLocalProfile('Profile-A', _profileYaml('Node-A', '10.0.0.1')))!;
    final idB = (await state.createLocalProfile('Profile-B', _profileYaml('Node-B', '10.0.0.2')))!;
    final idC = (await state.createLocalProfile('Profile-C', _profileYaml('Node-C', '10.0.0.3')))!;

    // Start serving A
    await state.setActive(idA);
    await state.connect();
    expect(state.running, isTrue);
    expect(state.active?.id, idA);
    expect(state.activeDeployment?.profileId, idA);
    expect(state.activeDeployment?.planId, startsWith('plan-'));
    expect(state.session.generation, greaterThanOrEqualTo(1));
    expect(state.runtimeFacts.outcome, SessionOutcome.active);
    expect(state.runtimeFacts.confirmedProfileId, idA);
    expect(await state.runningConfig(), contains('Node-A'));

    // Seed DB with a NEWER historical `last_good` for C (the exact trap in old _rollback!)
    final newerYamlC = _profileYaml('Node-C', '10.0.0.3');
    final fileC = File('${dir.path}/applied/newer-c.yaml')..createSync(recursive: true);
    fileC.writeAsStringSync(newerYamlC);
    await db.into(db.appliedConfigs).insert(AppliedConfigsCompanion.insert(
          profileId: idC,
          createdAt: DateTime.now().millisecondsSinceEpoch + 999999,
          contentHash: 'hash-c',
          relPath: 'applied/newer-c.yaml',
          status: 'last_good',
        ));

    // Inject reload failure for B; allow rollback reload of A to succeed
    core.onReload = (yaml) {
      if (yaml.contains('Node-B')) return 'simulated B reload failure';
      return null;
    };

    await state.setActive(idB);

    // Must have attempted B, then rolled back strictly to A (NEVER C!)
    expect(core.reloadedYamls.length, 2);
    expect(core.reloadedYamls[0], contains('Node-B'));
    expect(core.reloadedYamls[1], contains('Node-A'));
    expect(core.reloadedYamls[1], isNot(contains('Node-C')));

    // UI selection & runtime facts accurately reflect A is serving
    expect(state.active?.id, idA);
    expect(state.activeDeployment?.profileId, idA);
    expect(state.runtimeFacts.confirmedProfileId, idA);
    expect(state.runtimeFacts.lastRollback?.attempted, isTrue);
    expect(state.runtimeFacts.lastRollback?.succeeded, isTrue);
    expect(state.runtimeFacts.lastRollback?.targetProfileId, idA);
    expect(state.runtimeFacts.core.observed, ResourceState.on);
    // runningConfig must still return exact A, NEVER newer C from DB!
    expect(await state.runningConfig(), contains('Node-A'));
    expect(await state.runningConfig(), isNot(contains('Node-C')));

    // Now inject DOUBLE FAILURE: B fails AND restoring A fails!
    core.reloadedYamls.clear();
    core.onReload = (yaml) {
      if (yaml.contains('Node-B')) return 'B reload boom';
      if (yaml.contains('Node-A')) return 'A rollback boom';
      return null;
    };

    await state.setActive(idB);

    expect(core.reloadedYamls.length, 2);
    expect(core.reloadedYamls[0], contains('Node-B'));
    expect(core.reloadedYamls[1], contains('Node-A'));

    // Must NOT lie and say still running A; must expose BOTH errors and degraded/unknown facts
    expect(state.activeDeployment, isNull);
    expect(state.runtimeFacts.outcome, SessionOutcome.degraded);
    expect(state.runtimeFacts.confirmedProfileId, isNull);
    expect(state.runtimeFacts.confirmedDeploymentId, isNull);
    expect(state.runtimeFacts.core.observed, ResourceState.unknown);
    expect(state.runtimeFacts.lastRollback?.attempted, isTrue);
    expect(state.runtimeFacts.lastRollback?.succeeded, isFalse);
    expect(state.runtimeFacts.errors.length, greaterThanOrEqualTo(2));
    expect(state.lastError, contains('B reload boom'));
    expect(state.lastError, contains('A rollback boom'));
  });

  test('R1 cold start failure with newer C in DB never loads C', () async {
    final srv = await _startMockCoreServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });

    final dir = await Directory.systemTemp.createTemp('mimox-m1-cold-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port, 'desktop.sysProxy': false});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDb(NativeDatabase.memory());
    final core = _ControlledCore(srv.ctl.port);
    final state = await AppState.openForTest(
      db: db,
      core: core,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(state.dispose);

    final idB = (await state.createLocalProfile('Profile-B', _profileYaml('Node-B', '10.0.0.2')))!;
    final idC = (await state.createLocalProfile('Profile-C', _profileYaml('Node-C', '10.0.0.3')))!;
    final fileC = File('${dir.path}/applied/cold-c.yaml')..createSync(recursive: true);
    fileC.writeAsStringSync(_profileYaml('Node-C', '10.0.0.3'));
    await db.into(db.appliedConfigs).insert(AppliedConfigsCompanion.insert(
          profileId: idC,
          createdAt: DateTime.now().millisecondsSinceEpoch + 999999,
          contentHash: 'hash-c',
          relPath: 'applied/cold-c.yaml',
          status: 'last_good',
        ));

    core.onStart = (req) async {
      core._ctrl.add(const CoreStatus(CoreState.error, error: 'cold start failed'));
      return true;
    };

    await state.setActive(idB);
    await state.connect();

    expect(core.reloadedYamls, isEmpty);
    expect(state.activeDeployment, isNull);
    expect(state.runtimeFacts.confirmedProfileId, isNull);
    expect(state.runtimeFacts.core.observed, ResourceState.off);
  });

  test('R2: core healthy + missing NDIS driver keeps local proxy on and reports Degraded takeover', () async {
    final srv = await _startMockCoreServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });

    final dir = await Directory.systemTemp.createTemp('mimox-m1-r2-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({
      'net.mixedPort': srv.mixed.port,
      'desktop.sysProxy': false,
      'desktop.proxify': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final db = AppDb(NativeDatabase.memory());
    final core = _ControlledCore(srv.ctl.port);
    final state = await AppState.openForTest(
      db: db,
      core: core,
      prefs: prefs,
      dataDir: dir,
      tunService: const _FakeTunService(),
      ndisInstalledCheck: () async => false,
      tunSupportedOverride: true,
    );
    addTearDown(state.dispose);

    final idA = (await state.createLocalProfile('Profile-A', _profileYaml('Node-A', '10.0.0.1')))!;
    // Add a process rule forcing a group that no longer exists -> must record problem & REJECT
    await state.processRules.add(
      name: 'Game',
      matchKind: 'exe_name',
      pattern: 'game.exe',
      action: 'force_group',
      targetProfileId: idA,
      targetGroup: 'DeletedGroup',
    );

    await state.setActive(idA);
    await state.connect();

    // Core & local proxy remain healthy and usable
    expect(state.running, isTrue);
    expect(state.runtimeFacts.core.observed, ResourceState.on);
    expect(state.runtimeFacts.localProxy.observed, ResourceState.on);
    // Takeover accurately reports unavailable due to missing NDIS driver
    expect(state.runtimeFacts.takeover.requested, isTrue);
    expect(state.runtimeFacts.takeover.observed, ResourceState.unavailable);
    expect(state.runtimeFacts.outcome, SessionOutcome.degraded);
    expect(state.runtimeFacts.errors.any((e) => e.code == 'DRIVER_MISSING'), isTrue);
    // Missing forced group still flagged in tunProblems (REJECT fallback preserved)
    expect(state.tunProblems, isNotEmpty);
  });

  test('R3: startup external sysproxy modification is surfaced as unknown and repairable', () async {
    final srv = await _startMockCoreServers();
    addTearDown(() async {
      await srv.ctl.close(force: true);
      await srv.mixed.close();
    });

    final dir = await Directory.systemTemp.createTemp('mimox-m1-r3-');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({'net.mixedPort': srv.mixed.port});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDb(NativeDatabase.memory());
    final core = _ControlledCore(srv.ctl.port)
      ..onRestoreStale = (force) async {
        if (!force) {
          return const SystemProxyResult(
            status: 'preserved_external',
            classification: 'externally_modified',
            restored: false,
            preservedExternal: true,
            conflicts: [
              {'field': 'ProxyServer', 'reason': 'externally_modified'},
            ],
          );
        }
        return const SystemProxyResult(
          status: 'restored',
          classification: 'externally_modified',
          restored: true,
        );
      };

    final state = await AppState.openForTest(
      db: db,
      core: core,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(state.dispose);

    expect(state.runtimeFacts.systemProxy.observed, ResourceState.unknown);
    expect(state.runtimeFacts.outcome, SessionOutcome.degraded);
    expect(state.runtimeFacts.errors.any((e) => e.code == 'SYSPROXY_EXTERNAL_MODIFIED'), isTrue);

    final repaired = await state.forceRepairSystemProxy();
    expect(repaired.restored, isTrue);
    expect(state.runtimeFacts.systemProxy.observed, ResourceState.off);
    expect(state.runtimeFacts.outcome, SessionOutcome.idle);
  });
}
