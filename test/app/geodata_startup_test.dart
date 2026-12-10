import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Core extends AndroidCore {
  final events = StreamController<CoreStatus>.broadcast(sync: true);
  final requests = <String>[];
  int starts = 0;
  int stops = 0;
  int validations = 0;
  bool running = false;

  @override
  Stream<CoreStatus> get status => events.stream;

  @override
  bool get isRunning => running;

  @override
  Future<String?> validate(String configYaml) async {
    validations++;
    return null;
  }

  @override
  Future<bool> start(StartRequest req) async {
    starts++;
    running = true;
    events.add(const CoreStatus(CoreState.running));
    return true;
  }

  @override
  Future<void> stop({String? traceId}) async {
    stops++;
    running = false;
    events.add(CoreStatus.idle);
  }

  @override
  Future<ControllerEndpoint?> endpoint() async => null;

  @override
  Future<Map<String, Object?>> rpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    requests.add(method);
    return {'ok': true};
  }

  @override
  void dispose() => unawaited(events.close());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState state;
  late _Core core;
  late Directory dir;
  late SharedPreferences prefs;
  var disposed = false;

  Future<void> createState({
    Future<void> Function()? geodataInitializer,
  }) async {
    disposed = false;
    dir = await Directory.systemTemp.createTemp('mimox-geodata-startup-');
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    core = _Core();
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: prefs,
      dataDir: dir,
      geodataInitializer: geodataInitializer,
    );
    addTearDown(() async {
      if (!disposed) state.dispose();
      await Future<void>.delayed(Duration.zero);
      await dir.delete(recursive: true);
    });
  }

  Future<void> addActiveProfile() async {
    // Seed existing user data without invoking the startup gate under test.
    final fixtureRepo = ProfileRepo(state.db, dir);
    final id = await fixtureRepo.createSubscription(
      url: 'https://example.invalid/geodata-startup',
      name: 'startup-test',
    );
    await fixtureRepo.applySubscriptionContent(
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
  }

  for (final fail in [false, true]) {
    test('local YAML validation waits for geodata (failure: $fail)', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      await createState(
        geodataInitializer: () async {
          entered.complete();
          await release.future;
        },
      );
      final importing = state.createLocalProfile('GeoData fixture', '''
proxies:
  - {name: Test, type: socks5, server: 127.0.0.1, port: 12345}
proxy-groups:
  - {name: Select, type: select, proxies: [Test, DIRECT]}
rules:
  - GEOIP,CN,DIRECT
  - GEOSITE,geolocation-!cn,Select
  - MATCH,Select
''');
      await entered.future;
      expect(core.validations, 0);
      if (fail) {
        release.completeError(StateError('geodata unavailable'));
      } else {
        release.complete();
      }
      final id = await importing;
      expect(core.validations, fail ? 0 : 1);
      if (fail) {
        expect(id, isNull);
        expect(state.lastError, contains('geodata unavailable'));
        final rows = await state.db.select(state.db.profiles).get();
        expect(rows.where((row) => row.kind == 'local_yaml'), isEmpty);
      } else {
        expect(id, isNotNull);
        expect(state.lastError, isNull);
      }
    });
  }

  test('prepareGeodata is a cached single-flight future', () async {
    var calls = 0;
    final entered = Completer<void>();
    final release = Completer<void>();
    await createState(
      geodataInitializer: () async {
        calls++;
        if (!entered.isCompleted) entered.complete();
        await release.future;
      },
    );

    final first = state.prepareGeodata();
    final second = state.prepareGeodata();
    await entered.future;
    expect(calls, 1);

    release.complete();
    await Future.wait([first, second]);
    expect(calls, 1);
  });

  test('preparation waits for geodata and drops an invalidated request', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    await createState(
      geodataInitializer: () async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      },
    );
    await addActiveProfile();

    final preparation = state.prepareCore();
    await entered.future;
    expect(core.requests, isEmpty);

    // A user operation invalidates queued preparation while the geodata gate is
    // still pending. Completion must not send a stale engine.prepare request.
    await state.disconnect();
    release.complete();
    await preparation;
    expect(core.requests, isEmpty);
  });

  test('disposing while geodata is pending prevents preparation RPC', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    await createState(
      geodataInitializer: () async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      },
    );
    await addActiveProfile();

    final preparation = state.prepareCore();
    await entered.future;
    state.dispose();
    disposed = true;
    release.complete();
    await preparation;

    expect(core.requests, isEmpty);
  });

  test(
    'connect waits for geodata and does not start core while pending',
    () async {
      final entered = Completer<void>();
      final fail = Completer<void>();
      await createState(
        geodataInitializer: () async {
          if (!entered.isCompleted) entered.complete();
          await fail.future;
        },
      );
      await addActiveProfile();

      final connecting = state.connect();
      await entered.future;
      expect(core.starts, 0);

      fail.completeError(StateError('geodata unavailable'));
      await connecting;
      expect(core.starts, 0);
      expect(state.lastError, contains('geodata unavailable'));
    },
  );
}
