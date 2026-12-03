// M1/M2 review: DesktopCore holds the core process until its exit is seen.
// A failed READY, a kill and a retried stop share one exit confirmation; a
// stop that cannot see the exit keeps the handle, so a retry ends the same
// process, a new start waits for it, and its late exit brings the runtime
// facts to off / Idle. The process is a fake: no real core runs, and the
// system proxy is never touched (the core here does not support it).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/desktop_core.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/m1_fakes.dart';

/// A core process the test drives: READY (or ERROR) on stdout, and whether
/// closing stdin or a kill makes it exit.
class _FakeProcess implements Process {
  _FakeProcess({required String firstLine}) {
    _out.add(utf8.encode('$firstLine\n'));
    _in.stream.listen(
      (_) {},
      onDone: () {
        if (exitsOnStdinClose) exit(0);
      },
    );
  }

  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();
  final _in = StreamController<List<int>>();
  final _exit = Completer<int>();
  late final IOSink _stdin = IOSink(_in.sink);

  bool exitsOnStdinClose = true;
  bool exitsOnKill = true;
  int kills = 0;
  bool get exited => _exit.isCompleted;

  /// The process exits by itself (the late evidence).
  void exit(int code) {
    if (_exit.isCompleted) return;
    _exit.complete(code);
    unawaited(_out.close());
    unawaited(_err.close());
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    if (exitsOnKill) exit(1);
    return true;
  }

  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => _err.stream;
  @override
  IOSink get stdin => _stdin;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  int get pid => 4242;
}

/// DesktopCore with every call that would run the real `mimox-core`
/// (checks, scripts, the system proxy) answered here.
class _Core extends DesktopCore {
  _Core({required super.startProcess, required super.dir})
    : super(exitWait: const Duration(milliseconds: 100), killWait: const Duration(milliseconds: 100));

  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  bool get supportsSystemProxy => false;
  @override
  Future<void> setSystemProxy(bool enabled, {int port = 7890}) async {}
  @override
  Future<SysProxyRelease> releaseSystemProxy() async => SysProxyRelease.nothing;
  @override
  Future<SysProxyRelease> restoreStaleSystemProxy() async => SysProxyRelease.nothing;
  @override
  Future<SysProxyObservation?> observeSystemProxy() async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
}

class _Fixture {
  _Fixture(this.state, this.procs, this.ready) : next = ready;
  final AppState state;

  /// Every process started, in order.
  final List<_FakeProcess> procs;

  /// A process that comes up READY on the fake controller.
  final _FakeProcess Function() ready;

  /// Makes the next process ([ready] unless a test says otherwise).
  _FakeProcess Function() next;
}

Future<_Fixture> _open() async {
  HttpOverrides.global = null;
  final mihomo = await FakeMihomo.start();
  addTearDown(() => mihomo.server.close(force: true));
  final proxyPort = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  proxyPort.listen((s) => s.destroy());
  addTearDown(proxyPort.close);
  final dir = await Directory.systemTemp.createTemp('mimox-desktop-exit-');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
  SharedPreferences.setMockInitialValues({'update.onConnect': false, 'desktop.sysProxy': false});

  final procs = <_FakeProcess>[];
  late final _Fixture f;
  final core = _Core(
    dir: () async => dir,
    startProcess: (exe, args) async {
      mihomo.load(await File(args[args.indexOf('-config') + 1]).readAsString());
      final p = f.next();
      procs.add(p);
      return p;
    },
  );
  final state = await AppState.openForTest(
    db: AppDb(NativeDatabase.memory()),
    core: core,
    prefs: await SharedPreferences.getInstance(),
    dataDir: dir,
  );
  state.tunService = FakeTun();
  state.settings.mixedPort = proxyPort.port;
  addTearDown(state.dispose);
  final id = await state.repo.createLocalProfile('A', simpleProfile('A'));
  f = _Fixture(state, procs, () => _FakeProcess(firstLine: 'READY 127.0.0.1:${mihomo.port}'));
  await state.setActive(id);
  return f;
}

/// Connected, with the first process ignoring every request to end.
Future<_Fixture> _servingStubborn() async {
  final f = await _open();
  await f.state.connect();
  expect(f.state.runtimeFacts.core, ResourceState.on);
  f.procs.single
    ..exitsOnStdinClose = false
    ..exitsOnKill = false;
  return f;
}

void expectUnknownNotOff(AppState s) {
  expect(s.runtimeFacts.core, ResourceState.unknown, reason: 'never "off" without the exit');
  expect(s.core.exitUnconfirmed, isTrue);
  expect(s.runtimeFacts.outcome, isNot(SessionOutcome.idle));
}

/// After the exit, once its status reached AppState.
Future<void> expectOffIdle(AppState s) async {
  await pumpEventQueue();
  expect(s.core.exitUnconfirmed, isFalse);
  expect(s.runtimeFacts.core, ResourceState.off);
  expect(s.runtimeFacts.outcome, SessionOutcome.idle);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a normal disconnect ends the process and is off / Idle', () async {
    final f = await _open();
    await f.state.connect();
    await f.state.disconnect();
    expect(f.procs.single.exited, isTrue);
    expect(f.procs.single.kills, 0, reason: 'closing stdin was enough');
    await expectOffIdle(f.state);
  });

  test('disconnect fails to see the exit; a retry kills the same process and converges to off / Idle', () async {
    final f = await _servingStubborn();
    await f.state.disconnect();
    expect(f.state.lastError, contains('内核没有确认退出'));
    expectUnknownNotOff(f.state);

    f.procs.single.exitsOnKill = true;
    await f.state.disconnect();
    expect(f.procs.single.kills, 2, reason: 'the same process, killed again');
    await expectOffIdle(f.state);
  });

  test('the exit seen later (no retry) is the evidence: off / Idle', () async {
    final f = await _servingStubborn();
    await f.state.disconnect();
    expectUnknownNotOff(f.state);

    f.procs.single.exit(1);
    await pumpEventQueue();
    await expectOffIdle(f.state);
  });

  test('a cold start that fails READY and cannot be ended: unconfirmed; the retry ends it, then starts', () async {
    final f = await _open();
    f.next = () => _FakeProcess(firstLine: 'ERROR bad config')..exitsOnKill = false;
    await f.state.connect();
    // The error status that arrives later does not replace the full message.
    await pumpEventQueue();
    expect(f.state.applier.lastAttempt?.phase, DeployPhase.stopUnconfirmed);
    expect(f.state.lastError, allOf(contains('bad config'), contains('内核没有确认退出')));
    expect(f.procs.single.kills, 2, reason: 'READY failed and the cleanup: one exit confirmation, tried twice');
    expectUnknownNotOff(f.state);

    final first = f.procs.single..exitsOnKill = true;
    f.next = f.ready;
    await f.state.connect();
    expect(first.exited, isTrue, reason: 'ended before anything new started');
    expect(f.procs, hasLength(2));
    expect(f.state.runtimeFacts.core, ResourceState.on);
  });

  test('connecting while the exit is unconfirmed starts nothing new; after the exit it starts', () async {
    final f = await _servingStubborn();
    await f.state.disconnect();
    expectUnknownNotOff(f.state);

    await f.state.connect();
    expect(f.procs, hasLength(1), reason: 'the old process may still hold the ports');
    expect(f.state.lastError, contains('内核没有确认退出'));
    expectUnknownNotOff(f.state);

    f.procs.single.exit(1);
    await pumpEventQueue();
    await expectOffIdle(f.state);
    await f.state.connect();
    expect(f.procs, hasLength(2));
    expect(f.state.runtimeFacts.core, ResourceState.on);
  });
}
