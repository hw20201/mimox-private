import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Core extends CoreController {
  Completer<void>? gate;
  Completer<void>? entered;
  int builds = 0;

  @override
  Future<bool> isEmbedded() async {
    builds++;
    if (entered case final entry? when !entry.isCompleted) entry.complete();
    await gate?.future;
    return false;
  }

  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => false;
  @override
  Future<bool> start(StartRequest request) async => false;
  @override
  Future<void> stop({String? traceId}) async {}
  @override
  Future<String?> validate(String yaml) async => null;
  @override
  Future<String?> reload(String yaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState state;
  late _Core core;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mimox-offline-preview-');
    core = _Core();
    SharedPreferences.setMockInitialValues({});
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    final id = await state.repo.createSubscription(
      url: 'https://example.invalid/sub',
    );
    await state.repo.applySubscriptionContent(
      id,
      const FetchResult(
        body: '''
proxies:
  - {name: Japan test, type: socks5, server: 192.0.2.1, port: 1080}
proxy-groups:
  - {name: Exit, type: select, proxies: [Japan test, DIRECT]}
rules:
  - MATCH,Exit
''',
      ),
    );
    await state.repo.setActive(id);
    await state.refreshProfiles();
    await state.loadOfflineGroups();
    core.builds = 0;
    core.gate = Completer<void>();
    core.entered = Completer<void>();
  });

  tearDown(() async {
    if (!core.gate!.isCompleted) core.gate!.complete();
    await state.loadOfflineGroups();
    state.dispose();
    await Future<void>.delayed(Duration.zero);
    await dir.delete(recursive: true);
  });

  test(
    'concurrent offline previews share one generation and publish together',
    () async {
      final pending = state.loadOfflineGroups();
      await core.entered!.future;
      final duplicate = state.loadOfflineGroups();
      expect(core.builds, 1);
      core.gate!.complete();
      await Future.wait([pending, duplicate]);
      expect(core.builds, 1);
      expect(state.primaryGroup!.members, contains('Japan test'));
      expect(state.nodeByName.keys, contains('Japan test'));
    },
  );

  test(
    'a settings change automatically replaces the pending offline preview',
    () async {
      final before = state.gen;
      final pending = state.loadOfflineGroups();
      await core.entered!.future;
      state.settings.mixedPort = 18765;
      await Future<void>.delayed(Duration.zero);
      core.gate!.complete();
      await pending;
      expect(state.gen, isNot(same(before)));
      expect(core.builds, 2);
      expect(state.gen!.yaml, contains('18765'));
      expect(state.nodeByName.keys, contains('Japan test'));
    },
  );

  for (final change in ['background/resume', 'appearance']) {
    test('cold preview survives $change without another UI request', () async {
      state.gen = null;
      state.groups = const [];
      state.nodeByName = {};
      final pending = state.loadOfflineGroups();
      final duplicate = state.loadOfflineGroups();
      await core.entered!.future;
      if (change == 'background/resume') {
        state.setUiBackground(true);
        state.setUiBackground(false);
      } else {
        state.settings.palette = 'ocean';
      }
      await Future<void>.delayed(Duration.zero);
      core.gate!.complete();
      await Future.wait([pending, duplicate]);
      expect(core.builds, 2);
      expect(state.primaryGroup!.members, contains('Japan test'));
      expect(state.nodeByName.keys, contains('Japan test'));
    });
  }
}
