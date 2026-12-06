import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Core extends AndroidCore {
  final events = StreamController<CoreStatus>.broadcast(sync: true);
  final requests = <({String method, Map<String, Object?> params})>[];
  bool running = false;
  int stops = 0;
  Completer<Map<String, Object?>>? preparation;
  final entered = Completer<void>();

  @override
  Stream<CoreStatus> get status => events.stream;
  @override
  bool get isRunning => running;
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<bool> isEmbedded() async => true;
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  Future<Map<String, Object?>> rpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    requests.add((method: method, params: params));
    if (!entered.isCompleted) entered.complete();
    return preparation == null ? {'ok': true} : await preparation!.future;
  }

  @override
  Future<void> stop({String? traceId}) async {
    stops++;
    running = false;
    events.add(CoreStatus.idle);
  }

  @override
  void dispose() => unawaited(events.close());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState state;
  late _Core core;
  late Directory dir;
  var disposed = false;

  setUp(() async {
    disposed = false;
    dir = await Directory.systemTemp.createTemp('mimox-prepare-test-');
    SharedPreferences.setMockInitialValues({});
    core = _Core();
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    final id = await state.repo.createSubscription(
      url: 'https://example.invalid/sub',
      name: 'test',
    );
    await state.repo.applySubscriptionContent(
      id,
      const FetchResult(
        body: '''
proxies:
  - {name: Test, type: socks5, server: 127.0.0.1, port: 12345}
proxy-groups:
  - {name: Select, type: select, proxies: [Test, DIRECT]}
rules:
  - MATCH,Select
''',
      ),
    );
    await state.repo.setActive(id);
    await state.refreshProfiles();
    await state.loadOfflineGroups();
  });
  tearDown(() async {
    if (!disposed) state.dispose();
    await Future<void>.delayed(Duration.zero);
    await dir.delete(recursive: true);
  });

  test('idle preparation only sends config preparation and preserves disconnected UI', () async {
    state.lastError = 'previous error';
    final active = state.active!;
    final expected = await state.applier.build(active.id, managed: state.settings.managed);
    final before = await state.db.select(state.db.appliedConfigs).get();
    await state.prepareCore();
    expect(core.requests.map((r) => r.method), ['engine.prepare']);
    expect(core.requests.single.params['config'], expected.gen!.yaml);
    expect(state.active!.id, active.id);
    expect(state.busy, isFalse);
    expect(state.running, isFalse);
    expect(state.api, isNull);
    expect(state.lastError, 'previous error');
    expect(await state.db.select(state.db.appliedConfigs).get(), before);
    expect(core.stops, 0);
  });

  test(
    'running, transitioning and background sessions are not prepared',
    () async {
      core.running = true;
      await state.prepareCore();
      core.running = false;
      state.status = const CoreStatus(CoreState.starting);
      await state.prepareCore();
      state.status = const CoreStatus(CoreState.stopping);
      await state.prepareCore();
      state.status = CoreStatus.idle;
      state.setUiBackground(true);
      await state.prepareCore();
      expect(core.requests, isEmpty);
    },
  );

  test('a stop requested before queued preparation runs cancels it', () async {
    final pending = state.prepareCore();
    final stop = state.disconnect();
    await Future.wait([pending, stop]);
    expect(core.requests, isEmpty);
    expect(core.stops, 1);
  });

  test('a stop does not queue behind in-flight preparation', () async {
    core.preparation = Completer<Map<String, Object?>>();
    final pending = state.prepareCore();
    await core.entered.future;
    expect(state.busy, isFalse);
    // The native worker serializes the calls; the Dart guard queue must not
    // hold the user's tap until the warm-up finishes.
    await state.disconnect();
    expect(core.stops, 1);
    core.preparation!.complete({'ok': true});
    await pending;
    expect(state.running, isFalse);
    expect(state.busy, isFalse);
  });

  test('a changed setting invalidates an already queued preparation', () async {
    final pending = state.prepareCore();
    state.settings.mixedPort = 18765;
    await pending;
    expect(core.requests, isEmpty);
    await state.prepareCore();
    expect(core.requests.single.params['config'], contains('18765'));
  });

  test(
    'preparation errors stay best-effort and do not block a later stop',
    () async {
      core.preparation = Completer<Map<String, Object?>>();
      final pending = state.prepareCore();
      await core.entered.future;
      core.preparation!.completeError(StateError('preparation failed'));
      await pending;
      expect(state.lastError, isNull);
      await state.disconnect();
      expect(core.stops, 1);
    },
  );

  test('disposing before preparation runs drops the request', () async {
    final pending = state.prepareCore();
    state.dispose();
    disposed = true;
    await pending;
    expect(core.requests, isEmpty);
  });
}
