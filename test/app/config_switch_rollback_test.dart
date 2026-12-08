import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Core extends CoreController {
  final events = StreamController<CoreStatus>.broadcast(sync: true);
  final reloads = <String>[];
  bool running = true;
  bool healthy = true;
  bool rejectOriginal = false;
  bool failStop = false;
  bool throwEndpoint = false;
  int? throwEndpointAt;
  int? throwEndpointFrom;
  bool failProxy = false;
  bool silentStop = false;
  int endpointCalls = 0;
  bool rejectCandidate = false;
  Completer<void>? stopReceipt;
  final stopSubmitted = Completer<void>();
  bool pendingStart = false;
  bool silentStart = false;
  bool grantStart = true;
  CoreStatus latest = const CoreStatus(CoreState.running);
  int stops = 0;
  late int port;
  late String original;
  late String live;

  @override
  Stream<CoreStatus> get status => events.stream;
  @override
  bool get isRunning => running;
  @override
  CoreStatus get currentStatus => latest;

  void emit(CoreState next) {
    running = next == CoreState.running;
    latest = CoreStatus(next);
    events.add(latest);
  }

  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<bool> start(StartRequest req) async {
    if (!grantStart) return false;
    live = req.configYaml;
    if (!silentStart) emit(pendingStart ? CoreState.starting : CoreState.running);
    return true;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => {};
  @override
  Future<ControllerEndpoint?> endpoint() async {
    if (throwEndpoint ||
        ++endpointCalls == throwEndpointAt ||
        (throwEndpointFrom != null && endpointCalls >= throwEndpointFrom!)) {
      throw StateError('injected endpoint failure');
    }
    return healthy && running ? TcpEndpoint('127.0.0.1', port, '') : null;
  }

  @override
  Future<String?> reload(String configYaml) async {
    reloads.add(configYaml);
    if (rejectOriginal && configYaml == original) return 'injected restore failure';
    if (rejectCandidate && configYaml != original) return 'injected reload rejection';
    live = configYaml;
    return null;
  }

  @override
  Future<void> stop({String? traceId}) async {
    stops++;
    if (failStop) throw StateError('injected stop failure');
    if (!stopSubmitted.isCompleted) stopSubmitted.complete();
    if (!silentStop) emit(CoreState.stopping);
    if (stopReceipt != null) {
      unawaited(stopReceipt!.future.then((_) => emit(CoreState.idle)));
    } else {
      emit(CoreState.idle);
    }
  }

  @override
  bool get supportsSystemProxy => failProxy;
  @override
  Future<void> setSystemProxy(bool enabled, {int port = 7890}) async {
    if (failProxy) throw StateError('injected proxy failure');
  }

  @override
  void dispose() => unawaited(events.close());
}

String _profile(String name) =>
    '''
proxies:
  - {name: $name, type: socks5, server: 127.0.0.1, port: 12345}
proxy-groups:
  - {name: Select, type: select, proxies: [$name, DIRECT]}
rules:
  - MATCH,Select
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState state;
  late _Core core;
  late Directory dir;
  late HttpServer server;
  late int originalId;
  late int candidateId;
  late int historicalId;

  setUp(() async {
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(switch (request.uri.path) {
          '/version' => {'version': 'test'},
          '/proxies' => {
            'proxies': {
              'Select': {
                'type': 'Selector',
                'all': [core.live.contains('Candidate-B') ? 'Candidate-B' : 'Original-A'],
                'now': core.live.contains('Candidate-B') ? 'Candidate-B' : 'Original-A',
              },
            },
          },
          '/connections' => {'uploadTotal': 0, 'downloadTotal': 0, 'connections': []},
          _ => <String, Object?>{},
        }),
      );
      await request.response.close();
    });
    dir = await Directory.systemTemp.createTemp('mimox-switch-rollback-');
    SharedPreferences.setMockInitialValues({'net.mixedPort': server.port});
    core = _Core()..port = server.port;
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    Future<int> addProfile(String name) async {
      final id = await state.repo.createSubscription(url: 'https://example.invalid/$name', name: name);
      await state.repo.applySubscriptionContent(id, FetchResult(body: _profile(name)));
      return id;
    }

    originalId = await addProfile('Original-A');
    candidateId = await addProfile('Candidate-B');
    historicalId = await addProfile('Historical-C');
    await state.repo.setActive(originalId);
    await state.refreshProfiles();
    final built = await state.applier.build(originalId, managed: state.settings.managed);
    state.gen = built.gen;
    core.original = core.live = '# exact deployed snapshot, including formatting\n${built.gen!.yaml!}';
    state.status = const CoreStatus(CoreState.running);
    // A connected UI already has a controller; offline generation must not
    // accidentally change gen and mask the failed-commit rollback defect.
    state.api = MihomoApi(TcpEndpoint('127.0.0.1', server.port, ''));
    state.setUiBackground(true);
    await Directory('${dir.path}/applied').create();
    await File('${dir.path}/applied/original.yaml').writeAsString(core.original);
    await File('${dir.path}/applied/historical.yaml').writeAsString('historical C must never be restored');
    for (final row in [(originalId, 1, 'applied/original.yaml'), (historicalId, 2, 'applied/historical.yaml')]) {
      await state.db
          .into(state.db.appliedConfigs)
          .insert(
            AppliedConfigsCompanion.insert(
              profileId: row.$1,
              createdAt: row.$2,
              contentHash: 'fixture',
              relPath: row.$3,
              status: 'last_good',
            ),
          );
    }
  });

  tearDown(() async {
    state.dispose();
    await server.close(force: true);
    await Future<void>.delayed(Duration.zero);
    await dir.delete(recursive: true);
  });

  Future<void> failCommit([int? profileId]) => state.db.customStatement('''
CREATE TRIGGER fail_candidate_commit BEFORE UPDATE OF status ON applied_configs
WHEN NEW.profile_id = ${profileId ?? candidateId} AND NEW.status = 'last_good' AND OLD.status = 'candidate'
BEGIN SELECT RAISE(ABORT, 'injected commit failure'); END
''');

  Future<int?> selectedId() async => (await state.repo.activeProfile())?.id;

  test('a DB commit failure after candidate acceptance restores exact active A', () async {
    await failCommit();
    final previousGen = state.gen;
    await state.setActive(candidateId);

    expect(core.reloads, hasLength(2));
    expect(core.reloads.first, contains('Candidate-B'));
    expect(core.reloads.last, core.original);
    expect(core.live, core.original);
    expect(state.active?.id, originalId);
    expect(await selectedId(), originalId);
    expect(state.gen, same(previousGen));
    expect(state.lastError, contains('injected commit failure'));
    expect(core.stops, 0);
    final attempt = await (state.db.select(
      state.db.appliedConfigs,
    )..where((c) => c.profileId.equals(candidateId))).getSingle();
    expect(attempt.status, 'failed');
  });

  test('health failure restores A even when C has a newer last_good', () async {
    core.healthy = false;
    await state.setActive(candidateId);

    expect(core.reloads.last, core.original);
    expect(core.live, core.original);
    expect(state.active?.id, originalId);
    expect(await selectedId(), originalId);
    expect(state.lastError, contains('仍在使用原来的配置'));
    expect(core.stops, 0);
  });

  test('failed recovery retains both causes and stops the unhealthy candidate', () async {
    core
      ..healthy = false
      ..rejectOriginal = true;
    await state.setActive(candidateId);

    expect(state.lastError, contains('控制端点不可用'));
    expect(state.lastError, contains('injected restore failure'));
    expect(state.lastError, isNot(contains('仍在使用原来的配置')));
    expect(core.stops, 1);
    expect(core.isRunning, isFalse);
    expect(state.running, isFalse);
    expect(await selectedId(), originalId);
  });

  test('commit and recovery failures both remain visible', () async {
    await failCommit();
    core.rejectOriginal = true;
    await state.setActive(candidateId);

    expect(state.lastError, contains('injected commit failure'));
    expect(state.lastError, contains('injected restore failure'));
    expect(state.lastError, isNot(contains('仍在使用原来的配置')));
    expect(core.isRunning, isFalse);
  });

  test('an exception after acceptance also restores A', () async {
    core.throwEndpoint = true;
    await state.setActive(candidateId);

    expect(core.reloads, hasLength(2));
    expect(core.live, core.original);
    expect(await selectedId(), originalId);
    expect(state.lastError, contains('injected endpoint failure'));
  });

  test('a missing original snapshot cancels before changing the running core', () async {
    await File('${dir.path}/applied/original.yaml').delete();
    await state.setActive(candidateId);

    expect(core.reloads, isEmpty);
    expect(core.live, core.original);
    expect(await selectedId(), originalId);
    expect(state.lastError, isNotNull);
  });

  test('post-commit attach failure restores A controller and node projection', () async {
    core.throwEndpointAt = 2; // health succeeds, the first attach fails once.
    final previousGen = state.gen;
    await state.setActive(candidateId);

    expect(core.reloads, hasLength(2));
    expect(core.live, core.original);
    expect(await selectedId(), originalId);
    expect(state.gen, same(previousGen));
    expect(state.api, isNotNull);
    expect(state.nodeByName.keys, contains('Original-A'));
    expect(state.nodeByName.keys, isNot(contains('Candidate-B')));
    expect(state.groups.single.now, 'Original-A');
    expect(state.lastError, contains('injected endpoint failure'));
    expect(await state.runningConfig(), core.original);
  });

  test('recovery preserves the apply error when system proxy sync also fails', () async {
    core
      ..throwEndpointAt = 2
      ..failProxy = true;
    state.settings.systemProxy = true;
    await state.setActive(candidateId);

    expect(core.live, core.original);
    expect(await selectedId(), originalId);
    expect(state.api, isNotNull);
    expect(state.groups.single.now, 'Original-A');
    expect(state.lastError, contains('injected endpoint failure'));
    expect(state.lastError, contains('injected proxy failure'));
  });

  test('failed controller reattach keeps A restored and clears stale projection', () async {
    core.throwEndpointFrom = 2;
    await state.setActive(candidateId);

    expect(core.reloads, hasLength(2));
    expect(core.live, core.original);
    expect(await selectedId(), originalId);
    expect(await state.runningConfig(), core.original);
    expect(state.api, isNull);
    expect(state.groups, isEmpty);
    expect(state.nodeByName, isEmpty);
    expect(state.lastError, contains('injected endpoint failure'));
    expect(state.lastError, contains('重新连接原配置控制端点失败'));
  });

  test('stop failure retains apply, restore and stop errors with candidate selected', () async {
    core
      ..healthy = false
      ..rejectOriginal = true
      ..failStop = true;
    await state.setActive(candidateId);

    expect(state.lastError, contains('控制端点不可用'));
    expect(state.lastError, contains('injected restore failure'));
    expect(state.lastError, contains('injected stop failure'));
    expect(state.lastError, contains('当前连接状态无法确认'));
    expect(state.lastError, isNot(contains('连接已停止')));
    expect(state.lastError, isNot(contains('仍在使用原来的配置')));
    expect(await selectedId(), candidateId);
    expect(core.live, contains('Candidate-B'));
    expect(state.api, isNull);
  });

  test('STOPPING is not a stop receipt even though isRunning is false', () async {
    core
      ..healthy = false
      ..rejectOriginal = true
      ..stopReceipt = Completer<void>();
    var completed = false;
    final switching = state.setActive(candidateId).then((_) => completed = true);
    await core.stopSubmitted.future;
    await Future<void>.delayed(Duration.zero);

    expect(core.isRunning, isFalse);
    expect(core.currentStatus.state, CoreState.stopping);
    expect(completed, isFalse);
    core.stopReceipt!.complete();
    await switching;
    expect(core.currentStatus.state, CoreState.idle);
    expect(state.lastError, contains('连接已停止'));
    expect(await selectedId(), originalId);
  });

  test('missing terminal stop receipt reports uncertainty instead of stopped', () async {
    core
      ..healthy = false
      ..rejectOriginal = true
      ..stopReceipt = Completer<void>();
    final applier = ConfigApplier(state.repo, core, dir, recoveryTimeout: const Duration(milliseconds: 30));
    final out = await applier.apply(candidateId, previousConfig: await applier.snapshot(originalId));

    expect(out.ok, isFalse);
    expect(out.recovery.state, ApplyRecoveryState.failed);
    expect(out.failureMessage, contains('当前连接状态无法确认'));
    expect(out.failureMessage, isNot(contains('连接已停止')));
    expect(core.currentStatus.state, CoreState.stopping);
    core.stopReceipt!.complete();
    await Future<void>.delayed(Duration.zero);
  });

  test('explicit reload rejection leaves A running without another reload', () async {
    core.rejectCandidate = true;
    await state.setActive(candidateId);
    expect(core.reloads, hasLength(1));
    expect(core.live, core.original);
    expect(core.stops, 0);
    expect(await selectedId(), originalId);
    expect(state.lastError, contains('injected reload rejection'));
  });

  test('same-profile commit failure restores the exact deployed snapshot', () async {
    await failCommit(originalId);
    await state.setActive(originalId);
    expect(core.reloads, hasLength(2));
    expect(core.reloads.first, isNot(core.original));
    expect(core.reloads.last, core.original);
    expect(core.live, core.original);
    expect(await state.runningConfig(), core.original);
    expect(state.lastError, contains('injected commit failure'));
    expect(core.stops, 0);
  });

  for (final silent in [false, true]) {
    test('cold-start timeout cancels ${silent ? 'a queued start with cached IDLE' : 'STARTING'}', () async {
      core.emit(CoreState.idle);
      core
        ..pendingStart = true
        ..silentStart = silent
        ..silentStop = silent
        ..stopReceipt = Completer<void>();
      final applier = ConfigApplier(state.repo, core, dir, startTimeout: const Duration(milliseconds: 30));
      var completed = false;
      final applying = applier.apply(candidateId, startRequest: (yaml) => StartRequest(configYaml: yaml)).then((out) {
        completed = true;
        return out;
      });
      await core.stopSubmitted.future;
      await Future<void>.delayed(Duration.zero);
      expect(core.stops, 1);
      expect(core.currentStatus.state, silent ? CoreState.idle : CoreState.stopping);
      expect(completed, isFalse);
      core.stopReceipt!.complete();
      final out = await applying;
      expect(out.ok, isFalse);
      expect(out.error, contains('内核启动超时'));
      expect(out.recovery.state, ApplyRecoveryState.stopped);
      expect(core.currentStatus.state, CoreState.idle);
    });
  }

  test('declined start permission does not need a runtime rollback', () async {
    core.emit(CoreState.idle);
    core.grantStart = false;
    final out = await state.applier.apply(candidateId, startRequest: (yaml) => StartRequest(configYaml: yaml));
    expect(out.ok, isFalse);
    expect(out.error, contains('没有获得 VPN 权限'));
    expect(out.recovery.state, ApplyRecoveryState.unchanged);
    expect(core.stops, 0);
  });

  test('successful switch keeps B live and commits its selection', () async {
    await state.setActive(candidateId);

    expect(core.reloads, hasLength(1));
    expect(core.live, contains('Candidate-B'));
    expect(state.active?.id, candidateId);
    expect(await selectedId(), candidateId);
    expect(state.gen!.yaml, contains('Candidate-B'));
    expect(state.lastError, isNull);
    final committed = await (state.db.select(
      state.db.appliedConfigs,
    )..where((c) => c.profileId.equals(candidateId))).getSingle();
    expect(committed.status, 'last_good');
    expect(core.stops, 0);
  });
}
