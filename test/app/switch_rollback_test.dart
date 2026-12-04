// M1-WIN-01 (docs/architecture/implementation.md, runtime-contract R1/R2):
// switching A → B must come back to the deployment that was actually
// serving (A), never to a newer "last good" row of another profile (C), and
// the screen must say what really runs after a failed restore.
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
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _profile(String tag) =>
    '''
proxies:
  - {name: $tag-node, type: socks5, server: 127.0.0.1, port: 9}
proxy-groups:
  - {name: Proxy, type: select, proxies: [$tag-node]}
rules:
  - MATCH,Proxy
''';

/// Which of the test profiles a generated config is.
String? _tagOf(String yaml) {
  for (final t in ['A', 'B', 'C']) {
    if (yaml.contains('$t-node')) return t;
  }
  return null;
}

/// A core whose reload / health results are chosen per profile. It records
/// every config it was asked to start or reload, in order.
class _ScriptedCore extends CoreController {
  _ScriptedCore(this._apiPort);
  final int _apiPort;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool _running = false;

  /// What the core is serving right now (the last config it accepted).
  String? loaded;
  final targets = <String>[];

  /// Reload error by profile tag (null: accepted).
  final reloadErrors = <String, String>{};

  /// Profiles whose controller never comes up after loading (health check fails).
  final unhealthy = <String>{};

  /// Profiles whose cold start fails.
  final startErrors = <String, String>{};

  /// A failed start still left a core process running (one that came up
  /// after its start was given up on).
  bool startLeavesRunning = false;

  /// stop() throws this.
  Object? stopThrows;

  /// stop() returns without the core going away (exit not confirmed).
  bool stopIgnored = false;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => _running;

  /// Like DesktopCore: a stop that threw still holds the process.
  bool _exitPending = false;
  @override
  bool get exitUnconfirmed => _exitPending;

  @override
  Future<bool> start(StartRequest req) async {
    if (_exitPending) await stop();
    final tag = _tagOf(req.configYaml) ?? '?';
    targets.add('start:$tag');
    final err = startErrors[tag];
    if (err != null) {
      if (startLeavesRunning) _running = true;
      scheduleMicrotask(
        () => _ctrl.add(CoreStatus(CoreState.error, error: err)),
      );
      return true;
    }
    loaded = req.configYaml;
    _running = true;
    scheduleMicrotask(() => _ctrl.add(const CoreStatus(CoreState.running)));
    return true;
  }

  @override
  Future<void> stop() async {
    targets.add('stop');
    if (stopThrows != null) {
      _running = false; // like DesktopCore: no endpoint while the exit is awaited
      _exitPending = true;
      throw stopThrows!;
    }
    if (stopIgnored) return;
    _running = false;
    _exitPending = false;
    loaded = null;
    _ctrl.add(CoreStatus.idle);
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async {
    final tag = _tagOf(configYaml) ?? '?';
    targets.add('reload:$tag');
    final err = reloadErrors[tag];
    if (err != null) return err;
    loaded = configYaml;
    return null;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async =>
      const {};

  @override
  Future<ControllerEndpoint?> endpoint() async {
    if (!_running) return null;
    final tag = loaded == null ? null : _tagOf(loaded!);
    if (unhealthy.contains(tag)) return null;
    return TcpEndpoint('127.0.0.1', _apiPort, 'test-secret');
  }

  @override
  void dispose() => _ctrl.close();
}

/// The MimoX service as the tests need it: installed, nothing started.
class _FakeTun extends TunService {
  _FakeTun();
  int starts = 0;
  @override
  Future<TunStatus> status() async =>
      const TunStatus(installed: true, version: TunStatus.wantVersion);
  @override
  Future<TunStatus> stop({Duration? budget}) async =>
      const TunStatus(installed: true, version: TunStatus.wantVersion);
  @override
  Future<TunStatus> stopProxify({Duration? budget}) async =>
      const TunStatus(installed: true, version: TunStatus.wantVersion);
}

Future<HttpServer> _mockMihomo() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    req.response.headers.contentType = ContentType.json;
    switch (req.uri.path) {
      case '/version':
        req.response.write(jsonEncode({'version': 'test'}));
      case '/proxies':
        req.response.write(jsonEncode({'proxies': {}}));
      case '/connections':
        req.response.write(
          jsonEncode({'uploadTotal': 0, 'downloadTotal': 0, 'connections': []}),
        );
      default:
        req.response.statusCode = 404;
    }
    await req.response.close();
  });
  return server;
}

class _Fixture {
  _Fixture(this.state, this.core, this.ids, this.proxyPort);
  final AppState state;
  final _ScriptedCore core;
  final Map<String, int> ids;

  /// The app's proxy port the first deployments listen on.
  final ServerSocket proxyPort;
}

/// A loopback port nothing listens on.
Future<int> _closedPort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}

Future<_Fixture> _open() async {
  final api = await _mockMihomo();
  addTearDown(() => api.close(force: true));
  // The health check also connects to the app's proxy port on desktop.
  final proxyPort = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  proxyPort.listen((s) => s.destroy());
  addTearDown(proxyPort.close);

  final dir = await Directory.systemTemp.createTemp('mimox-switch-');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
  SharedPreferences.setMockInitialValues({
    'update.onConnect': false,
    'desktop.sysProxy': false,
  });
  final prefs = await SharedPreferences.getInstance();
  final db = AppDb(NativeDatabase.memory());
  final core = _ScriptedCore(api.port);
  final state = await AppState.openForTest(
    db: db,
    core: core,
    prefs: prefs,
    dataDir: dir,
  );
  state.tunService = _FakeTun();
  state.settings.mixedPort = proxyPort.port;
  addTearDown(state.dispose);

  final ids = <String, int>{};
  for (final t in ['A', 'B', 'C']) {
    ids[t] = await state.repo.createLocalProfile(t, _profile(t));
  }
  return _Fixture(state, core, ids, proxyPort);
}

/// A serving, and C has a "last good" row newer than A's (it ran later in
/// some earlier session, e.g. through another device's restored backup).
Future<String> _serveAWithNewerC(_Fixture f) async {
  final s = f.state;
  await s.setActive(f.ids['C']!);
  await s.connect();
  expect(f.core.loaded, isNotNull);
  final cYaml = f.core.loaded!;
  await s.disconnect();

  await s.setActive(f.ids['A']!);
  await s.connect();
  expect(s.running, isTrue);
  final aYaml = f.core.loaded!;
  expect(_tagOf(aYaml), 'A');

  // C's success is the most recent one in the database.
  final rel = 'applied/c-newer.yaml';
  await File('${s.dataDir.path}/$rel').writeAsString(cYaml);
  await s.db
      .into(s.db.appliedConfigs)
      .insert(
        AppliedConfigsCompanion.insert(
          profileId: f.ids['C']!,
          createdAt: DateTime.now().millisecondsSinceEpoch + 60000,
          contentHash: 'c',
          relPath: rel,
          status: 'last_good',
        ),
      );
  f.core.targets.clear();
  return aYaml;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  test('R1: B fails to load → the exact A deployment comes back, never the newer C', () async {
    final f = await _open();
    final aYaml = await _serveAWithNewerC(f);
    f.core.reloadErrors['B'] = 'B is broken';

    await f.state.setActive(f.ids['B']!);

    expect(f.core.targets, ['reload:B', 'reload:A']);
    expect(
      f.core.loaded,
      aYaml,
      reason: 'byte-identical A, not a regenerated or other config',
    );
    expect(f.state.active?.id, f.ids['A']);
    expect(f.state.lastError, contains('B is broken'));

    final facts = f.state.runtimeFacts;
    expect(facts.core, ResourceState.on);
    expect(facts.serving?.profileId, f.ids['A']);
    expect(facts.outcome, SessionOutcome.active);
    expect(facts.recovery?.restored, isTrue);
  });

  test('R1: B loads but is unhealthy → A is restored and re-checked', () async {
    final f = await _open();
    final aYaml = await _serveAWithNewerC(f);
    f.core.unhealthy.add('B');

    await f.state.setActive(f.ids['B']!);

    expect(f.core.targets, ['reload:B', 'reload:A']);
    expect(f.core.loaded, aYaml);
    expect(f.state.active?.id, f.ids['A']);
    expect(f.state.runtimeFacts.serving?.profileId, f.ids['A']);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
  });

  test(
    'R1: restoring A fails too → both failures shown, what runs is unknown',
    () async {
      final f = await _open();
      await _serveAWithNewerC(f);
      f.core.reloadErrors['B'] = 'B is broken';
      f.core.reloadErrors['A'] = 'A cannot come back';

      await f.state.setActive(f.ids['B']!);

      expect(f.core.targets, [
        'reload:B',
        'reload:A',
      ], reason: 'C is never tried');
      final facts = f.state.runtimeFacts;
      expect(facts.core, ResourceState.unknown);
      expect(facts.serving, isNull);
      expect(facts.outcome, SessionOutcome.degraded);
      expect(facts.recovery?.restored, isFalse);
      expect(
        f.state.lastError,
        allOf(contains('B is broken'), contains('A cannot come back')),
      );
      expect(f.state.lastError, isNot(contains('仍在使用原来的配置')));
    },
  );

  test('R1: first connect with no previous deployment never loads C', () async {
    final f = await _open();
    final s = f.state;
    await s.setActive(f.ids['C']!);
    await s.connect();
    await s.disconnect();
    f.core.targets.clear();
    f.core.startErrors['B'] = 'B will not start';

    await s.setActive(f.ids['B']!);
    await s.connect();

    // Never C; the failed start is stopped (round M1/M2 final audit item 2).
    expect(f.core.targets, ['start:B', 'stop']);
    expect(s.running, isFalse);
    expect(s.runtimeFacts.outcome, SessionOutcome.idle);
    expect(s.runtimeFacts.serving, isNull);
  });

  test(
    'R1: core running without evidence (attached) → no guessed rollback',
    () async {
      final f = await _open();
      final s = f.state;
      await s.setActive(f.ids['A']!);
      // The core was started outside this UI (tile, boot, UI restarted): this
      // process never saw what it loaded.
      await f.core.start(StartRequest(configYaml: _profile('C')));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(s.running, isTrue);
      f.core.targets.clear();
      f.core.reloadErrors['B'] = 'B is broken';

      await s.setActive(f.ids['B']!);

      expect(f.core.targets, ['reload:B'], reason: 'nothing known to restore');
      expect(s.runtimeFacts.core, ResourceState.on);
      expect(
        s.runtimeFacts.serving,
        isNull,
        reason: 'the core reports the old config kept running, but which one is unproven',
      );
      expect(s.runtimeFacts.outcome, SessionOutcome.degraded);
    },
  );

  test('R2: core healthy, capture driver missing → local proxy stays, capture unavailable', () async {
    final f = await _open();
    final s = f.state;
    s.tunSupportedOverride = true;
    s.ndisProbe = () async => false;
    s.settings.desktopProxify = true;

    await s.setActive(f.ids['A']!);
    await s.connect();

    expect(
      s.running,
      isTrue,
      reason: 'the existing partial-success path is kept',
    );
    final facts = s.runtimeFacts;
    expect(facts.core, ResourceState.on);
    expect(facts.serving?.profileId, f.ids['A']);
    expect(facts.capture.requested, isTrue);
    expect(facts.capture.observed, ResourceState.unavailable);
    expect(facts.capture.reason, isNotNull);
    expect(facts.outcome, SessionOutcome.degraded);
  });

  test('disconnect releases everything → idle', () async {
    final f = await _open();
    final s = f.state;
    await s.setActive(f.ids['A']!);
    await s.connect();
    expect(s.runtimeFacts.outcome, SessionOutcome.active);
    await s.disconnect();
    expect(s.runtimeFacts.outcome, SessionOutcome.idle);
    expect(s.runtimeFacts.serving, isNull);
    expect(s.runtimeFacts.core, ResourceState.off);
  });

  // M1/M2 final audit, item 1: the restore is checked on the bindings of
  // the deployment it restores, not on the settings the failed one used.
  group('rollback checked on the old deployment\'s own proxy port', () {
    test('A listens on its port, B moves to a new port and fails to load: A restored and reported so', () async {
      final f = await _open();
      final aYaml = await _serveAWithNewerC(f);
      f.state.settings.mixedPort = await _closedPort(); // B's port: nothing will listen there
      f.core.reloadErrors['B'] = 'B is broken';

      await f.state.setActive(f.ids['B']!);

      expect(f.core.targets, ['reload:B', 'reload:A']);
      expect(f.core.loaded, aYaml);
      final facts = f.state.runtimeFacts;
      expect(facts.recovery?.restored, isTrue, reason: 'A answers on its own port ${f.proxyPort.port}');
      expect(facts.serving?.profileId, f.ids['A']);
      expect(facts.outcome, SessionOutcome.active);
      expect(f.state.lastError, contains('B is broken'));
    });

    test('A\'s port no longer listens: the restore is reported as failed, never as serving A', () async {
      final f = await _open();
      await _serveAWithNewerC(f);
      f.state.settings.mixedPort = await _closedPort();
      f.core.reloadErrors['B'] = 'B is broken';
      await f.proxyPort.close(); // A's listener is gone

      await f.state.setActive(f.ids['B']!);

      final facts = f.state.runtimeFacts;
      expect(facts.recovery?.restored, isFalse);
      expect(facts.serving, isNull, reason: 'what runs is not proven');
      expect(facts.outcome, isNot(SessionOutcome.active));
    });
  });

  // M1/M2 final audit, item 2: a failed cold start keeps its error and the
  // cleanup's, and is recorded as stopped only once the core is.
  group('cold start failure', () {
    Future<_Fixture> failingStart() async {
      final f = await _open();
      f.core.startErrors['A'] = 'A did not start';
      await f.state.setActive(f.ids['A']!);
      return f;
    }

    test('the core is stopped even when it never reported running, and recorded stopped', () async {
      final f = await failingStart();
      await f.state.connect();
      expect(f.core.targets, ['start:A', 'stop'], reason: 'a start given up on can still come up');
      expect(f.state.applier.lastAttempt?.phase, DeployPhase.stopped);
      expect(f.state.lastError, contains('A did not start'));
      expect(f.state.runtimeFacts.core, ResourceState.off);
    });

    test('stop throws: the start error and the cleanup error are both reported, never "stopped"', () async {
      final f = await failingStart();
      f.core
        ..startLeavesRunning = true
        ..stopThrows = StateError('stop broke');
      await f.state.connect();
      expect(f.state.applier.lastAttempt?.phase, DeployPhase.stopUnconfirmed);
      expect(f.state.lastError, allOf(contains('A did not start'), contains('stop broke')));
      expect(f.state.runtimeFacts.core, ResourceState.unknown);
      expect(f.state.runtimeFacts.serving, isNull);
    });

    test('stop returns but the core still runs: exit not confirmed, never "stopped"', () async {
      final f = await failingStart();
      f.core
        ..startLeavesRunning = true
        ..stopIgnored = true;
      await f.state.connect();
      expect(f.state.applier.lastAttempt?.phase, DeployPhase.stopUnconfirmed);
      expect(f.state.lastError, allOf(contains('A did not start'), contains('内核没有确认退出')));
      expect(f.state.runtimeFacts.core, ResourceState.unknown);
    });
  });

  test(
    'disconnect whose stop cannot confirm the exit: handles dropped, error kept, core unknown until it runs again',
    () async {
      final f = await _open();
      await f.state.setActive(f.ids['A']!);
      await f.state.connect();
      expect(f.state.runtimeFacts.core, ResourceState.on);
      f.core.stopThrows = StateError('exit not seen');
      await f.state.disconnect();
      expect(f.state.lastError, contains('exit not seen'));
      expect(f.state.runtimeFacts.serving, isNull);
      expect(f.state.api, isNull);
      expect(f.state.runtimeFacts.core, ResourceState.unknown, reason: 'never "off" without a confirmed exit');
      f.core.stopThrows = null;
      await f.state.connect();
      expect(f.state.runtimeFacts.core, ResourceState.on);
    },
  );
}
