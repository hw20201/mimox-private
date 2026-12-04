// M4-WIN-02: while the session host owns the session, its writes to the
// MimoX service's capture are noted in the receipt of the host write they
// run in (an internal write that made some gets one of its own), each with
// its result and the capture read after it; they are bounded in time; the
// session is not handed back while the capture reads unknown. Off by
// default. The service is a fake that attributes every write to its writer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/session_host.dart';
import 'package:mimox/core_bridge/tun_service.dart';

import 'support/m1_fakes.dart';

/// The fake service: every write with the writer it ran under and the
/// budget it was given.
class _Svc extends FakeTun {
  final writes = <({String op, Object? writer, Duration? budget})>[];

  /// The next start answers that the opposite capture is still held.
  bool conflictOnce = false;

  /// A stop is not answered in time.
  bool stopHangs = false;

  /// Reading the status fails (the capture reads unknown).
  bool readFails = false;

  /// A stop answers but the capture keeps running.
  bool stopIgnored = false;

  /// Hold the next start or stop until completed.
  Completer<void>? startGate;
  Completer<void>? stopGate;

  void _note(String op, Duration? budget) =>
      writes.add((op: op, writer: Zone.current[sessionWriterKey], budget: budget));

  @override
  Future<TunStatus> status() async {
    if (readFails) throw const ProcessException('mimox-core', ['svc'], 'injected: no answer');
    return current;
  }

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
    Duration? budget,
  }) async {
    _note(proxify ? 'proxify' : 'start', budget);
    await startGate?.future;
    if (conflictOnce) {
      conflictOnce = false;
      // The service still runs the other capture and refuses this one.
      current = TunStatus(installed: true, running: proxify, proxify: !proxify, version: TunStatus.wantVersion);
      return TunStatus(
        installed: true,
        running: proxify,
        proxify: !proxify,
        version: TunStatus.wantVersion,
        error: 'the other capture is running',
      );
    }
    return current = TunStatus(installed: true, running: !proxify, proxify: proxify, version: TunStatus.wantVersion);
  }

  @override
  Future<TunStatus> stop({Duration? budget}) async {
    _note('stop', budget);
    await stopGate?.future;
    if (stopHangs) throw TimeoutException('injected: no answer', budget);
    if (stopIgnored) return current;
    return super.stop(budget: budget);
  }

  @override
  Future<TunStatus> stopProxify({Duration? budget}) async {
    _note('proxify_stop', budget);
    return super.stop(budget: budget);
  }
}

/// The app with the host on, the service, and the TUN chosen; M4-WIN-02 as
/// [capture] says.
Future<(M1Fixture, _Svc)> _open({required bool capture, String mode = 'tun'}) async {
  final f = await openM1(sessionHostSupported: true);
  await f.state.disableSessionHost();
  final svc = _Svc();
  f.state
    ..tunService = svc
    ..tunSupportedOverride = true
    ..ndisProbe = () async => true;
  f.state.settings
    ..desktopTun = mode == 'tun'
    ..desktopProxify = mode == 'proc';
  f.state.setSessionHostCapture(capture);
  expect(await f.state.enableSessionHost(), isTrue);
  await f.state.setActive(f.ids['A']!);
  return (f, svc);
}

/// The receipts as written to disk.
List<Map<String, Object?>> _receipts(M1Fixture f) {
  final j = jsonDecode(File('${f.state.dataDir.path}/session/host.json').readAsStringSync()) as Map;
  return [for (final r in j['receipts'] as List) Map<String, Object?>.from(r as Map)];
}

Map<String, Object?> _last(M1Fixture f, String command) => _receipts(f).lastWhere((r) => r['command'] == command);

List<Map<String, Object?>> _steps(Map<String, Object?> r) => [
  for (final s in (r['captureWrites'] as List? ?? const [])) Map<String, Object?>.from(s as Map),
];

Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 400 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  test('off (the default): the host writes the capture as before, nothing noted, no budget', () async {
    final (f, svc) = await _open(capture: false);
    expect(f.state.settings.sessionHostCapture, isFalse);
    await f.state.connect();
    await f.state.disconnect();
    expect(svc.writes.map((w) => w.op), ['start', 'stop']);
    expect(svc.writes.map((w) => w.budget), everyElement(isNull));
    expect(_receipts(f).where((r) => r.containsKey('captureWrites')), isEmpty);
  });

  test('a connect notes its start: by the host, bounded, read back after it', () async {
    final (f, svc) = await _open(capture: true);
    final h = f.state.sessionHost!;
    await f.state.connect();
    final r = _last(f, 'connect');
    expect(_steps(r), [allOf(containsPair('op', 'start'), containsPair('role', 'apply'), containsPair('read', 'tun'))]);
    expect((r['after']! as Map)['capture'], 'tun');
    expect(svc.writes.single.writer, 'host:${h.instanceId}:connect#${r['generation']}');
    expect(svc.writes.single.budget, f.state.captureWriteBudget);
  });

  test('switching TUN to the process proxy: one host write, the old capture stops before the new one '
      'starts, and the receipt records the gap', () async {
    final (f, svc) = await _open(capture: true);
    final h = f.state.sessionHost!;
    await f.state.connect();
    svc.writes.clear();
    await f.state.setDesktopCapture('proc');
    expect(svc.writes.map((w) => w.op), ['stop', 'proxify']);
    final r = _last(f, 'internal:capture');
    expect(r['status'], 'succeeded');
    final steps = _steps(r);
    expect(steps.map((s) => (s['op'], s['role'], s['read'])), [
      ('stop', 'switch', 'off'),
      ('proxify', 'apply', 'proxify'),
    ]);
    expect(steps.last['gapMs'], isA<int>().having((g) => g, 'gap', greaterThanOrEqualTo(0)));
    expect(svc.writes.map((w) => w.writer).toSet(), {
      'host:${h.instanceId}:capture#${r['generation']}',
    }, reason: 'both writes by the one host write');
  });

  test('a start refused because the other capture is held: the main error, the compensating stop and '
      'the retry are noted in order', () async {
    final (f, svc) = await _open(capture: true);
    svc.conflictOnce = true;
    await f.state.connect();
    final steps = _steps(_last(f, 'connect'));
    expect(steps.map((s) => (s['op'], s['role'])), [
      ('start', 'apply'),
      ('proxify_stop', 'compensate'),
      ('start', 'retry'),
    ]);
    expect(steps.first['serviceError'], 'the other capture is running');
    expect(steps.first['read'], 'proxify', reason: 'read after the refused start');
    expect(steps[1].containsKey('error'), isFalse);
    expect(steps.last['read'], 'tun');
    expect(steps.last['gapMs'], isA<int>());
  });

  test('the compensating stop fails: its error is noted, and the final read-back says what runs', () async {
    final (f, svc) = await _open(capture: true, mode: 'proc');
    svc.current = const TunStatus(installed: true, running: true, version: TunStatus.wantVersion);
    svc.conflictOnce = true;
    svc.stopFails = true;
    await f.state.connect();
    final r = _last(f, 'connect');
    final steps = _steps(r);
    expect(steps.map((s) => (s['op'], s['role'])), [('proxify', 'apply'), ('stop', 'compensate')]);
    expect(steps.first['serviceError'], 'the other capture is running');
    expect(steps.last['error'], contains('service did not answer'));
    expect((r['after']! as Map)['capture'], 'tun', reason: 'the old capture still runs, as read');
  });

  test('a stop that fails is noted with the capture still read as running', () async {
    final (f, svc) = await _open(capture: true);
    await f.state.connect();
    svc.stopFails = true;
    await f.state.disconnect();
    final r = _last(f, 'disconnect');
    expect(
      _steps(r).single,
      allOf(containsPair('op', 'stop'), containsPair('role', 'release'), containsPair('read', 'tun')),
    );
    expect(_steps(r).single['error'], contains('service did not answer'));
    expect((r['after']! as Map)['capture'], 'tun');
  });

  test('a stop not answered in time: noted as such, its outcome left to the read-back', () async {
    final (f, svc) = await _open(capture: true);
    await f.state.connect();
    svc.stopHangs = true;
    await f.state.disconnect();
    final step = _steps(_last(f, 'disconnect')).single;
    expect(step['error'], contains('TimeoutException'));
    expect(svc.writes.last.budget, f.state.captureWriteBudget);
    expect(f.state.runtimeFacts.capture.observed.name, 'unknown');
  });

  test('the capture reads unknown: the session is not handed back; with M4-WIN-02 off it is', () async {
    for (final capture in [true, false]) {
      final (f, svc) = await _open(capture: capture);
      await f.state.connect();
      svc.readFails = true;
      final back = await f.state.disableSessionHost();
      if (capture) {
        expect(back, isNull);
        expect(f.state.lastError, contains('capture could not be read back'));
        expect(f.state.sessionHost?.accepting, isTrue, reason: 'the host keeps the session');
        svc.readFails = false;
        expect(await f.state.disableSessionHost(), isNotNull, reason: 'read again, it can');
      } else {
        expect(back, isNotNull);
      }
    }
  });

  test('quitting releases the capture once, by the host', () async {
    final (f, svc) = await _open(capture: true);
    final h = f.state.sessionHost!;
    await f.state.connect();
    svc.writes.clear();
    await Future.wait([f.state.shutdown(), f.state.shutdown()]);
    expect(svc.writes.map((w) => w.op), ['stop']);
    expect('${svc.writes.single.writer}', startsWith('host:${h.instanceId}:'));
    expect(h.handoffs.last.to, 'exit');
    expect(h.handoffs.last.observed?.capture, 'off');
    final exit = _last(f, 'exit');
    expect(exit['status'], 'succeeded');
    expect(_steps(exit).single, allOf(containsPair('op', 'stop'), containsPair('role', 'release')));
    expect(h.handoffs.last.unsettled, 0, reason: 'the exit receipt is settled before the handoff');
  });

  test('an internal capture write is on disk, pending, before the service is called', () async {
    final (f, svc) = await _open(capture: true);
    await f.state.connect();
    final gate = svc.stopGate = Completer<void>();
    final change = f.state.setDesktopCapture('proc');
    await until(() => svc.writes.isNotEmpty && svc.writes.last.op == 'stop');
    final pending = _last(f, 'internal:capture');
    expect(pending['status'], 'accepted', reason: 'a crash now leaves it for the next host to mark interrupted');
    expect(pending.containsKey('captureWrites'), isFalse);
    gate.complete();
    await change;
    expect(_last(f, 'internal:capture')['status'], 'succeeded');
  });

  test('the core exits: the emergency release of the capture has a receipt of its own', () async {
    final (f, svc) = await _open(capture: true);
    final h = f.state.sessionHost!;
    await f.state.connect();
    svc.writes.clear();
    await f.core.stop(); // the core dies under the app
    await until(() => _receipts(f).any((r) => r['command'] == 'emergency:coreExited' && r['status'] != 'accepted'));
    final r = _last(f, 'emergency:coreExited');
    expect(r['status'], 'succeeded');
    expect(_steps(r).single, allOf(containsPair('op', 'stop'), containsPair('read', 'off')));
    expect('${svc.writes.single.writer}', 'host:${h.instanceId}:emergency:coreExited');
  });

  test('the old capture does not read off after its stop: the new one is not started, the choice stays, '
      'and the receipt fails', () async {
    final (f, svc) = await _open(capture: true);
    await f.state.connect();
    svc
      ..writes.clear()
      ..stopIgnored = true;
    await f.state.setDesktopCapture('proc');
    expect(svc.writes.map((w) => w.op), ['stop'], reason: 'no process proxy over a TUN still running');
    expect(f.state.settings.desktopTun, isTrue);
    expect(f.state.settings.desktopProxify, isFalse);
    expect(f.state.lastError, contains('没有确认关闭'));
    final r = _last(f, 'internal:capture');
    expect(r['status'], 'failed');
    expect(r['error'], 'capture stop: reads tun, wanted off');
  });

  test('a capture switch whose stop fails is recorded as failed, not succeeded', () async {
    final (f, svc) = await _open(capture: true);
    await f.state.connect();
    svc.stopFails = true;
    await f.state.setDesktopCapture('proc');
    final r = _last(f, 'internal:capture');
    expect(r['status'], 'failed');
    expect(r['error'], contains('service did not answer'));
    expect(svc.writes.map((w) => w.op), isNot(contains('proxify')));
  });

  test('the policy is the one the write started with: turning the switch off meanwhile does not drop '
      'its record or its budget', () async {
    final (f, svc) = await _open(capture: true);
    // The start is refused: the compensating stop and the retry come after
    // the switch is turned off, in the same host write.
    svc.conflictOnce = true;
    final gate = svc.startGate = Completer<void>();
    final c = f.state.connect();
    await until(() => svc.writes.isNotEmpty);
    f.state.setSessionHostCapture(false);
    svc.startGate = null;
    gate.complete();
    await c;
    expect(svc.writes.map((w) => w.op), ['start', 'proxify_stop', 'start']);
    expect(svc.writes.map((w) => w.budget), everyElement(f.state.captureWriteBudget));
    expect(_steps(_last(f, 'connect')).map((s) => s['op']), ['start', 'proxify_stop', 'start']);
    await f.state.disconnect();
    expect(svc.writes.last.budget, isNull, reason: 'the next write goes by the switch as it is now');
    expect(_last(f, 'disconnect').containsKey('captureWrites'), isFalse);
  });

  test('receipts keep their capture writes through the journal; older ones have none', () {
    final r = Receipt.fromJson({
      'clientId': 'c',
      'requestId': 'r',
      'catalogEpoch': 'e',
      'digest': 'd',
      'command': 'connect',
      'payload': <String, Object?>{},
      'generation': 3,
      'acceptedBy': 'i',
      'status': 'succeeded',
      'acceptedAt': 1,
      'captureWrites': [
        {'op': 'start', 'role': 'apply', 'at': 2, 'read': 'tun', 'readEvidence': 'status'},
      ],
    });
    expect(Receipt.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map).captureWrites, r.captureWrites);
    final old = Receipt.fromJson({...r.toJson()}..remove('captureWrites'));
    expect(old.captureWrites, isNull);
    expect(old.toJson().containsKey('captureWrites'), isFalse);
  });
}
