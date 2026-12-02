// M1 R3 (runtime contract §4): the app reports what giving the system proxy
// back actually did. The registry logic itself is tested in
// core/sysproxy/sysproxy_test.go; here the core is a fake and nothing
// touches the OS.
import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';

class _ProxyCore extends CoreController {
  final _ctrl = StreamController<CoreStatus>.broadcast();

  /// What the next stale-receipt check / release / repair returns.
  SysProxyRelease stale = SysProxyRelease.nothing;
  SysProxyRelease release = SysProxyRelease.restored;
  SysProxyRelease repair = SysProxyRelease.restored;
  final calls = <String>[];

  @override
  bool get supportsSystemProxy => true;
  @override
  Future<void> setSystemProxy(bool enabled, {int port = 7890}) async => calls.add('set:$enabled');
  @override
  Future<SysProxyRelease> releaseSystemProxy() async {
    calls.add('release');
    return release;
  }

  @override
  Future<SysProxyRelease> repairSystemProxy({required bool restoreOriginal}) async {
    calls.add('repair:${restoreOriginal ? 'original' : 'keep'}');
    return repair;
  }

  @override
  Future<SysProxyRelease> restoreStaleSystemProxy() async {
    calls.add('stale');
    return stale;
  }

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => false;
  @override
  Future<bool> start(StartRequest req) async => false;
  @override
  Future<void> stop() async {}
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  void dispose() => _ctrl.close();
}

Future<AppState> _open(_ProxyCore core) async {
  final dir = await Directory.systemTemp.createTemp('mimox-sysproxy-');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
  SharedPreferences.setMockInitialValues({'update.onConnect': false});
  final s = await AppState.openForTest(
    db: AppDb(NativeDatabase.memory()),
    core: core,
    prefs: await SharedPreferences.getInstance(),
    dataDir: dir,
  );
  addTearDown(s.dispose);
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('R3: a crash left a mixed state → no "restored" claim, conflict shown, repair on request', () async {
    final core = _ProxyCore()
      ..stale = const SysProxyRelease('conflict', ours: ['ProxyServer'], external: ['ProxyOverride']);
    final notices = <String>[];
    final s = await _open(core);
    s.notices.listen(notices.add);

    expect(core.calls, ['stale']);
    expect(s.sysProxyConflict, isNotNull);
    final facts = s.runtimeFacts;
    expect(facts.systemProxy.observed, ResourceState.unknown);
    expect(facts.systemProxy.reason, allOf(contains('ProxyServer'), contains('ProxyOverride')));
    expect(facts.outcome, SessionOutcome.degraded, reason: 'not idle while ownership is unsettled');

    // The user keeps the current settings: MimoX forgets its takeover.
    core.repair = const SysProxyRelease('kept_external', external: ['ProxyOverride']);
    await s.repairSystemProxy(restoreOriginal: false);
    expect(core.calls.last, 'repair:keep');
    expect(s.sysProxyConflict, isNull);
    expect(s.runtimeFacts.outcome, SessionOutcome.idle);
  });

  test('R3: repair that races again stays a conflict', () async {
    final core = _ProxyCore()..stale = const SysProxyRelease('conflict', ours: ['ProxyEnable'], external: ['ProxyServer']);
    final s = await _open(core);
    core.repair = const SysProxyRelease('conflict', ours: ['ProxyEnable'], external: ['ProxyServer']);
    await s.repairSystemProxy(restoreOriginal: true);
    expect(core.calls.last, 'repair:original');
    expect(s.sysProxyConflict, isNotNull);
    expect(s.lastError, isNotNull);
  });

  test('R3: another client took over before start → kept, said once, idle', () async {
    final core = _ProxyCore()..stale = const SysProxyRelease('kept_external', external: ['ProxyServer']);
    final s = await _open(core);
    expect(s.sysProxyConflict, isNull);
    expect(s.runtimeFacts.systemProxy.observed, ResourceState.off);
    expect(s.runtimeFacts.outcome, SessionOutcome.idle);
  });

  test('R3: nothing left behind → nothing reported', () async {
    final core = _ProxyCore();
    final s = await _open(core);
    expect(s.sysProxyConflict, isNull);
    expect(s.lastError, isNull);
    expect(s.runtimeFacts.outcome, SessionOutcome.idle);
  });
}
