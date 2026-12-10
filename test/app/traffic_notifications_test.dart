import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _eventTimeout = Duration(seconds: 5);

class _FakeCore extends CoreController {
  _FakeCore(this.port);

  final int port;
  final _statuses = StreamController<CoreStatus>.broadcast();
  bool _running = false;
  bool disposed = false;

  void emitRunning() {
    _running = true;
    _statuses.add(const CoreStatus(CoreState.running));
  }

  @override
  Stream<CoreStatus> get status => _statuses.stream;

  @override
  bool get isRunning => _running;

  @override
  Future<bool> start(StartRequest req) async {
    emitRunning();
    return true;
  }

  @override
  Future<void> stop({String? traceId}) async {
    _running = false;
    _statuses.add(CoreStatus.idle);
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async => null;

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async =>
      const {};

  @override
  Future<ControllerEndpoint?> endpoint() async =>
      _running ? TcpEndpoint('127.0.0.1', port, 'test-secret') : null;

  @override
  void dispose() {
    disposed = true;
    unawaited(_statuses.close());
  }
}

/// Keeps /traffic open so each test controls exactly which samples arrive.
class _MockController {
  _MockController(this.server) {
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      switch (request.uri.path) {
        case '/traffic':
          request.response.bufferOutput = false;
          // Send headers immediately; the API ignores blank stream lines.
          request.response.writeln();
          await request.response.flush();
          _trafficResponse.complete(request.response);
          return;
        case '/proxies':
          request.response.write(
            jsonEncode({
              'proxies': {
                'Exit': {
                  'type': 'Selector',
                  'now': 'Test node',
                  'all': ['Test node'],
                },
              },
            }),
          );
        case '/logs':
          break;
        case '/connections':
          request.response.write(
            jsonEncode({
              'uploadTotal': 10,
              'downloadTotal': 20,
              'connections': [<String, Object?>{}],
            }),
          );
        default:
          request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
  }

  final HttpServer server;
  final _trafficResponse = Completer<HttpResponse>();

  Future<void> sendTraffic(Iterable<Traffic> samples) async {
    final response = await _trafficResponse.future.timeout(_eventTimeout);
    for (final sample in samples) {
      response.writeln(jsonEncode({'up': sample.up, 'down': sample.down}));
    }
    await response.flush();
  }

  Future<void> finishTraffic() async {
    final response = await _trafficResponse.future.timeout(_eventTimeout);
    await response.close();
  }
}

Future<void> _attach(AppState state, _FakeCore core) async {
  final attached = Completer<void>();
  void listener() {
    if (state.liveStreamsActive && !state.busy && !attached.isCompleted) {
      attached.complete();
    }
  }

  state.addListener(listener);
  try {
    core.emitRunning();
    await attached.future.timeout(_eventTimeout);
  } finally {
    state.removeListener(listener);
  }
}

Future<void> _waitForTelemetry(
  AppState state,
  bool Function() ready, {
  Future<void> Function()? trigger,
}) async {
  final updated = Completer<void>();
  void listener() {
    if (ready() && !updated.isCompleted) updated.complete();
  }

  state.trafficStatsRevision.addListener(listener);
  try {
    if (trigger != null) await trigger();
    listener();
    await updated.future.timeout(_eventTimeout);
  } finally {
    state.trafficStatsRevision.removeListener(listener);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MockController controller;
  late Directory dir;
  late _FakeCore core;
  late AppState state;
  var stateDisposed = false;

  setUp(() async {
    HttpOverrides.global = null;
    controller = _MockController(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    dir = await Directory.systemTemp.createTemp('mimox-traffic-notifications-');
    SharedPreferences.setMockInitialValues({});
    core = _FakeCore(controller.server.port);
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    stateDisposed = false;
  });

  tearDown(() async {
    if (!stateDisposed) {
      await controller.finishTraffic();
      // Let the client consume the stream's EOF before force-closing its HTTP
      // client; a second controller round-trip provides an observable barrier.
      await state.api!.stats();
      state.dispose();
    }
    await controller.server.close(force: true);
    await dir.delete(recursive: true);
  });

  test(
    'traffic only notifies telemetry and retains equal samples at capacity',
    () async {
      await _attach(state, core);
      var appNotifications = 0;
      var telemetryNotifications = 0;
      void onAppState() => appNotifications++;
      void onTelemetry() => telemetryNotifications++;
      state.addListener(onAppState);
      state.trafficStatsRevision.addListener(onTelemetry);
      addTearDown(() {
        state.removeListener(onAppState);
        state.trafficStatsRevision.removeListener(onTelemetry);
      });

      final initialRevision = state.trafficStatsRevision.value;
      await _waitForTelemetry(
        state,
        () => state.trafficHistory.length == 60,
        trigger: () => controller.sendTraffic([
          for (var rate = 1; rate <= 60; rate++) Traffic(rate, rate * 2),
        ]),
      );
      expect(
        state.trafficHistory.map((t) => t.up),
        List.generate(60, (i) => i + 1),
      );
      expect((state.traffic.up, state.traffic.down), (60, 120));
      expect(telemetryNotifications, 60);
      expect(appNotifications, 0);

      // Identical rates still advance the last-minute chart and notify once per sample.
      await _waitForTelemetry(
        state,
        () => state.trafficHistory.first.up == 3,
        trigger: () => controller.sendTraffic([
          const Traffic(60, 120),
          const Traffic(60, 120),
        ]),
      );
      expect(state.trafficHistory, hasLength(60));
      expect(state.trafficHistory.map((t) => (t.up, t.down)), [
        for (var rate = 3; rate <= 60; rate++) (rate, rate * 2),
        (60, 120),
        (60, 120),
      ]);
      expect(state.trafficStatsRevision.value, initialRevision + 62);
      expect(telemetryNotifications, 62);
      expect(appNotifications, 0);
    },
  );

  test('stats polling only notifies telemetry', () async {
    await _attach(state, core);
    var appNotifications = 0;
    var telemetryNotifications = 0;
    void onAppState() => appNotifications++;
    void onTelemetry() => telemetryNotifications++;
    state.addListener(onAppState);
    state.trafficStatsRevision.addListener(onTelemetry);
    addTearDown(() {
      state.removeListener(onAppState);
      state.trafficStatsRevision.removeListener(onTelemetry);
    });

    // Await the real periodic poll's result rather than sleeping for a guessed delay.
    await _waitForTelemetry(state, () => state.stats.upTotal == 10);
    expect(
      (state.stats.upTotal, state.stats.downTotal, state.stats.connections),
      (10, 20, 1),
    );
    expect(state.trafficHistory, isEmpty);
    expect(telemetryNotifications, 1);
    expect(appNotifications, 0);
  });

  test(
    'traffic provider borrows the AppState notifier across containers',
    () async {
      await _attach(state, core);
      ProviderContainer container() => ProviderContainer(
        overrides: [
          appStateProvider.overrideWith((ref) => state, disposeNotifier: false),
        ],
      );
      final signal = state.trafficStatsRevision;
      final first = container();
      try {
        var firstNotifications = 0;
        first.listen(trafficStatsProvider, (_, _) => firstNotifications++);
        expect(first.read(trafficStatsProvider), same(signal));

        state.displayChanged();
        await first.pump();
        expect(firstNotifications, 0);

        signal.value++;
        expect(firstNotifications, 1);
      } finally {
        first.dispose();
      }
      expect(core.disposed, isFalse);

      final second = container();
      try {
        var secondNotifications = 0;
        second.listen(trafficStatsProvider, (_, _) => secondNotifications++);
        expect(second.read(trafficStatsProvider), same(signal));
        expect(() => signal.value++, returnsNormally);
        expect(secondNotifications, 1);
        expect(core.disposed, isFalse);
      } finally {
        second.dispose();
      }
      void listener() {}
      expect(() => signal.addListener(listener), returnsNormally);
      signal.removeListener(listener);
    },
  );

  test(
    'AppState disposal owns the telemetry notifier and stops live streams',
    () async {
      await _attach(state, core);
      await _waitForTelemetry(
        state,
        () => state.trafficHistory.isNotEmpty,
        trigger: () => controller.sendTraffic([const Traffic(128, 256)]),
      );
      final signal = state.trafficStatsRevision;
      var notificationsDuringDispose = 0;
      signal.addListener(() => notificationsDuringDispose++);

      state.dispose();
      stateDisposed = true;

      expect(state.liveStreamsActive, isFalse);
      expect(state.api, isNull);
      expect(state.trafficHistory, isEmpty);
      expect((state.traffic.up, state.traffic.down), (0, 0));
      expect(state.stats, same(NetStats.zero));
      expect(notificationsDuringDispose, 0);
      expect(core.disposed, isTrue);
      expect(() => signal.addListener(() {}), throwsFlutterError);
    },
  );
}
