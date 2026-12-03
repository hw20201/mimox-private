import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeCore extends CoreController {
  _FakeCore(this._port);
  final int _port;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool _running = false;

  int stopCalls = 0;
  int reloadCalls = 0;

  void emitRunning() {
    _running = true;
    _ctrl.add(const CoreStatus(CoreState.running));
  }

  void emitIdle() {
    _running = false;
    _ctrl.add(CoreStatus.idle);
  }

  @override
  Stream<CoreStatus> get status => _ctrl.stream;

  @override
  bool get isRunning => _running;

  @override
  Future<bool> start(StartRequest req) async {
    emitRunning();
    return true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    emitIdle();
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async {
    reloadCalls++;
    return null;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};

  @override
  Future<ControllerEndpoint?> endpoint() async =>
      _running ? TcpEndpoint('127.0.0.1', _port, 'test-secret') : null;

  @override
  void dispose() {
    _ctrl.close();
  }
}

Future<({HttpServer server, int Function() trafficHits, int Function() proxiesHits, void Function() resetHits})>
    _startMockMihomo() async {
  var trafficCount = 0;
  var proxiesCount = 0;
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final path = req.uri.path;
    if (path == '/proxies') {
      proxiesCount++;
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'proxies': {
            'Proxy': {
              'name': 'Proxy',
              'type': 'Selector',
              'now': 'HK-1',
              'all': ['HK-1', 'JP-1'],
            },
          },
        }));
      await req.response.close();
    } else if (path == '/traffic') {
      trafficCount++;
      req.response.headers.contentType = ContentType.json;
      req.response.writeln('{"up":128,"down":256}');
      await req.response.flush();
      await req.response.close();
    } else if (path == '/logs') {
      req.response.headers.contentType = ContentType.json;
      req.response.writeln('{"type":"info","payload":"ok"}');
      await req.response.flush();
      await req.response.close();
    } else if (path == '/connections') {
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'uploadTotal': 10, 'downloadTotal': 20, 'connections': []}));
      await req.response.close();
    } else {
      req.response.statusCode = 404;
      await req.response.close();
    }
  });
  return (
    server: server,
    trafficHits: () => trafficCount,
    proxiesHits: () => proxiesCount,
    resetHits: () {
      trafficCount = 0;
      proxiesCount = 0;
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  test('background sleep pauses UI streams and cold-reattach never reloads or stops core', () async {
    final mock = await _startMockMihomo();
    addTearDown(() => mock.server.close(force: true));

    final dir = await Directory.systemTemp.createTemp('mimox-lifecycle-');
    // Windows: a write still ending after dispose may hold the session lock;
    // the folder is a temporary one (as in the M1 fixtures).
    addTearDown(() => dir.delete(recursive: true).catchError((Object _) => dir));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDb(NativeDatabase.memory());
    final core = _FakeCore(mock.server.port);
    final state = await AppState.openForTest(db: db, core: core, prefs: prefs, dataDir: dir);
    addTearDown(state.dispose);

    // Simulate UI process launching while `:core` VPN is already running
    // (e.g., reopening MimoX after lightweight mode or swiping away Recents).
    core.emitRunning();
    await Future<void>.delayed(const Duration(milliseconds: 120));

    expect(state.running, isTrue);
    expect(state.api, isNotNull);
    expect(state.liveStreamsActive, isTrue);
    expect(state.groups.map((g) => g.name), ['Proxy']);
    // Critical: attaching to an already-running core must NOT reload or stop
    // mihomo (keeps Spotify / long-lived streams unbroken).
    expect(core.reloadCalls, 0);
    expect(core.stopCalls, 0);

    // Going to background stops UI traffic/log/stats streams immediately
    // without touching the VPN core or dropping API reference.
    mock.resetHits();
    state.setUiBackground(true);
    expect(state.uiBackground, isTrue);
    expect(state.liveStreamsActive, isFalse);
    expect(state.api, isNotNull);
    expect(core.reloadCalls, 0);
    expect(core.stopCalls, 0);

    // Returning to foreground resumes live streams and refreshes groups cleanly.
    state.setUiBackground(false);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(state.uiBackground, isFalse);
    expect(state.liveStreamsActive, isTrue);
    expect(mock.proxiesHits(), greaterThanOrEqualTo(1));
    expect(core.reloadCalls, 0);
    expect(core.stopCalls, 0);
  });

  test('lightweight background mode respects toggle, connection state, cancel-on-resume, and busy guard', () async {
    final mock = await _startMockMihomo();
    addTearDown(() => mock.server.close(force: true));

    final dir = await Directory.systemTemp.createTemp('mimox-lightweight-');
    // Windows: a write still ending after dispose may hold the session lock;
    // the folder is a temporary one (as in the M1 fixtures).
    addTearDown(() => dir.delete(recursive: true).catchError((Object _) => dir));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDb(NativeDatabase.memory());
    final core = _FakeCore(mock.server.port);
    final state = await AppState.openForTest(db: db, core: core, prefs: prefs, dataDir: dir);
    addTearDown(state.dispose);

    var exitCalls = 0;
    state.lightweightDelayOverride = const Duration(milliseconds: 60);
    state.onLightweightExit = () async {
      exitCalls++;
      return true;
    };

    // 1. Default off: never exits even when connected + backgrounded.
    expect(state.settings.androidLightweight, isFalse);
    core.emitRunning();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    state.setUiBackground(true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(exitCalls, 0);
    state.setUiBackground(false);

    // 2. Enabled, but disconnected: never exits UI.
    state.settings.androidLightweight = true;
    core.emitIdle();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    state.setUiBackground(true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(exitCalls, 0);
    state.setUiBackground(false);

    // 3. Enabled + connected, but user returns before delay: cancelled.
    core.emitRunning();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    state.setUiBackground(true);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    state.setUiBackground(false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(exitCalls, 0);

    // 4. Enabled + connected + delay test in progress: deferred until clear.
    state.testing.add('HK-1');
    state.setUiBackground(true);
    await Future<void>.delayed(const Duration(milliseconds: 90));
    expect(exitCalls, 0);
    state.testing.clear();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(exitCalls, 1);

    // 5. suspendLightweight defers exit across external system pickers (normal,
    // cancelled, and thrown errors), then resumes normal exit if still backgrounded.
    state.setUiBackground(false);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final picked = await state.suspendLightweight(() async {
      state.setUiBackground(true);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(exitCalls, 1);
      state.setUiBackground(false);
      return 'backup.mimoxbak';
    });
    expect(picked, 'backup.mimoxbak');
    await Future<void>.delayed(const Duration(milliseconds: 90));
    expect(exitCalls, 1);

    await expectLater(
      state.suspendLightweight(() async {
        state.setUiBackground(true);
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(exitCalls, 1);
        throw StateError('picker failed');
      }),
      throwsStateError,
    );
    // Still backgrounded after picker threw -> hold released, timer fires normally.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(exitCalls, 2);

    // Core was never stopped or reloaded throughout the entire lifecycle.
    expect(core.stopCalls, 0);
    expect(core.reloadCalls, 0);
  });
}
