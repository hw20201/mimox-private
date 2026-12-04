// M3-WIN-01: the single user-mode session host (runtime contract §1, §2,
// §4; acceptance R4). The protocol is driven with an executor the test
// controls; the integration half drives the real AppState entries (connect,
// switch, disconnect, the settings switch) with the scripted core of the M1
// tests and attributes every OS change to its writer. Nothing touches the
// real system proxy: the core is a fake.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/desktop_shell.dart';
import 'package:mimox/app/dns_guard.dart' show DnsProbeResult;
import 'package:mimox/app/session_host.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/m1_fakes.dart';

/// Runs commands as told; each run is recorded.
class _Exec implements SessionExecutor {
  final runs = <String>[];
  final profiles = {1, 2};
  var core = 'off';
  var observes = 0;

  /// Blocks the next run until completed.
  Completer<void>? gate;
  String? failWith;

  /// The next reads fail.
  bool observeFails = false;

  @override
  Future<String?> unavailable(HostCommand c, Map<String, Object?> p) async =>
      c == HostCommand.switchProfile && !profiles.contains(p['profileId']) ? 'no profile' : null;

  @override
  Future<String?> execute(HostCommand c, Map<String, Object?> p) async {
    runs.add('${c.wire}${p['profileId'] ?? ''}');
    final g = gate;
    gate = null;
    if (g != null) await g.future;
    core = c == HostCommand.disconnect ? 'off' : 'on';
    return failWith;
  }

  @override
  Future<HostObservation> observe() async {
    observes++;
    if (observeFails) throw const FileSystemException('injected: read denied');
    return HostObservation(
      core: core,
      deploymentId: core == 'on' ? 'd1' : null,
      systemProxy: 'off',
      osProxyOwner: 'none',
    );
  }
}

Future<Directory> _dir() async {
  final d = await Directory.systemTemp.createTemp('mimox-m3-');
  addTearDown(() async {
    try {
      await d.delete(recursive: true);
    } catch (_) {}
  });
  return d;
}

/// A host under a lock of its own, as the app holds it; both let go at the end.
Future<SessionHost> _open(Directory d, SessionExecutor e, {DateTime Function()? clock, Duration? retention}) async {
  final lock = await SessionLock.acquire(d);
  final h = await SessionHost.open(d, e, lock: lock, clock: clock, retention: retention ?? const Duration(minutes: 10));
  addTearDown(() async {
    await h.close();
    await lock.release();
  });
  return h;
}

Envelope _env(
  SessionHost h,
  String requestId,
  String command, {
  Map<String, Object?> payload = const {},
  int? generation,
  String client = 'c1',
}) => Envelope(
  clientId: client,
  requestId: requestId,
  catalogEpoch: h.catalogEpoch,
  expectedGeneration: generation ?? h.generation,
  command: command,
  payload: payload,
);

Receipt _accepted(SubmitReply r) => switch (r) {
  Accepted(:final receipt) => receipt,
  Rejected() => throw TestFailure('rejected: $r'),
};

Rejected _rejected(SubmitReply r) => switch (r) {
  Rejected() => r,
  Accepted() => throw TestFailure('accepted'),
};

/// Waits until [ok] holds (bounded).
Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 500 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  expect(ok(), isTrue, reason: 'timed out waiting');
}

/// Holds the first journal write at [point] until `release` completes;
/// `reached` completes when it is held.
({Completer<void> reached, Completer<void> release}) holdAt(SessionHost h, String point) {
  final reached = Completer<void>();
  final release = Completer<void>();
  h.journalFault = (p) async {
    if (p != point || reached.isCompleted) return;
    reached.complete();
    await release.future;
  };
  return (reached: reached, release: release);
}

Map<String, Object?> _journal(Directory d) =>
    jsonDecode(File('${d.path}/session/host.json').readAsStringSync()) as Map<String, Object?>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R4 protocol', () {
    test('a retry of the same request gets the original receipt and runs nothing again', () async {
      final e = _Exec();
      final h = await _open(await _dir(), e);
      final env = _env(h, 'r1', 'connect');
      final first = _accepted(await h.submit(env));
      expect(first.generation, 1);
      final done = await h.settled(first);
      expect(done.status, ReceiptStatus.succeeded);

      final again = await h.submit(env);
      expect(again, isA<Accepted>().having((a) => a.replay, 'replay', isTrue));
      expect(_accepted(again).status, ReceiptStatus.succeeded);
      expect(_accepted(again).generation, 1);
      expect(e.runs, ['connect'], reason: 'run once');
      expect(h.generation, 1);
    });

    test('the same request id with other content is IdConflict', () async {
      final h = await _open(await _dir(), _Exec());
      final g = h.generation;
      _accepted(await h.submit(_env(h, 'r1', 'switch', payload: {'profileId': 1})));
      final r = _rejected(await h.submit(_env(h, 'r1', 'switch', payload: {'profileId': 2}, generation: g)));
      expect(r.code, RejectCode.idConflict);
      expect(r.generation, 1, reason: 'the generation the original got');
    });

    test('fields the host does not read are not part of the request: a retry with one is the same request', () async {
      final e = _Exec();
      final h = await _open(await _dir(), e);
      final g = h.generation;
      final a = _accepted(await h.submit(_env(h, 'r1', 'switch', payload: {'profileId': 1})));
      final b = await h.submit(_env(h, 'r1', 'switch', payload: {'profileId': 1, 'hint': 'x'}, generation: g));
      expect(_accepted(b).digest, a.digest);
      await h.settled(a);
      expect(e.runs, ['switch1']);
    });

    test('response lost, then the target became unavailable: the retry still reads the original receipt', () async {
      final e = _Exec();
      final gate = e.gate = Completer<void>();
      final h = await _open(await _dir(), e);
      final g = h.generation;
      final env = _env(h, 'r1', 'switch', payload: {'profileId': 2});
      await h.submit(env); // the reply is lost
      e.profiles.remove(2); // profile B is deleted meanwhile
      // A new request for it is refused ...
      expect(
        _rejected(await h.submit(_env(h, 'r2', 'switch', payload: {'profileId': 2}))).code,
        RejectCode.unavailable,
      );
      // ... the retry (with the generation it was made at) is not checked
      // again: the original receipt.
      final retry = await h.submit(env);
      expect(retry, isA<Accepted>().having((a) => a.replay, 'replay', isTrue));
      expect(_accepted(retry).generation, g + 1);
      gate.complete();
      final done = await h.settled(_accepted(retry));
      expect(done.status, ReceiptStatus.succeeded);
      expect(e.runs, ['switch2'], reason: 'run once');
      // The final state is read the same way after the result.
      expect(_accepted(await h.submit(env)).status, ReceiptStatus.succeeded);
    });

    test('an old card with an old generation gets StaleGeneration; after Inspect a new request id works', () async {
      final e = _Exec();
      final h = await _open(await _dir(), e);
      final old = h.generation; // the card read 0
      await h.settled(_accepted(await h.submit(_env(h, 'r1', 'switch', payload: {'profileId': 1}))));
      final stale = _rejected(await h.submit(_env(h, 'r2', 'switch', payload: {'profileId': 2}, generation: old)));
      expect(stale.code, RejectCode.staleGeneration);
      expect(stale.generation, 1, reason: 'the current generation, to refresh with');
      final snap = h.inspect();
      final ok = _accepted(
        await h.submit(_env(h, 'r3', 'switch', payload: {'profileId': 2}, generation: snap.generation)),
      );
      await h.settled(ok);
      expect(e.runs, ['switch1', 'switch2']);
    });

    test('a failed attempt keeps its generation; the next command uses a newer one', () async {
      final e = _Exec()..failWith = 'B broke';
      final h = await _open(await _dir(), e);
      final r = await h.settled(_accepted(await h.submit(_env(h, 'r1', 'switch', payload: {'profileId': 2}))));
      expect(r.status, ReceiptStatus.failed);
      expect(r.error, 'B broke');
      expect(r.generation, 1);
      e.failWith = null;
      final n = await h.settled(_accepted(await h.submit(_env(h, 'r2', 'connect'))));
      expect(n.generation, 2);
    });

    test('a retry after its receipt expired is refused with its old generation', () async {
      var now = DateTime(2026, 12, 3);
      final h = await _open(await _dir(), _Exec(), clock: () => now, retention: const Duration(minutes: 1));
      final env = _env(h, 'r1', 'connect');
      await h.settled(_accepted(await h.submit(env)));
      now = now.add(const Duration(minutes: 5));
      // Another accepted request drops what is past the retention.
      await h.settled(_accepted(await h.submit(_env(h, 'r2', 'disconnect'))));
      final r = _rejected(await h.submit(env));
      expect(r.code, RejectCode.expired);
      expect(r.generation, 1);
      expect(h.getResult('c1', 'r1', env.catalogEpoch).expired, 1);
    });

    test('a client retry window longer than the retention extends it (Hello)', () async {
      var now = DateTime(2026, 12, 3);
      final h = await _open(await _dir(), _Exec(), clock: () => now, retention: const Duration(minutes: 1));
      final hello = h.hello(major: hostProtocolMajor, retryWindow: const Duration(minutes: 30));
      expect(hello.compatible, isTrue);
      expect(hello.retention, const Duration(minutes: 30));
      final env = _env(h, 'r1', 'connect');
      await h.settled(_accepted(await h.submit(env)));
      now = now.add(const Duration(minutes: 5));
      await h.settled(_accepted(await h.submit(_env(h, 'r2', 'disconnect'))));
      expect((await h.submit(env)), isA<Accepted>().having((a) => a.replay, 'replay', isTrue));
    });

    test('another protocol major is refused; unknown commands and malformed payloads are rejected', () async {
      final h = await _open(await _dir(), _Exec());
      expect(h.hello(major: hostProtocolMajor + 1).compatible, isFalse);
      expect(h.hello(major: hostProtocolMajor + 1).operations, isEmpty);
      expect(_rejected(await h.submit(_env(h, 'r1', 'format-disk'))).code, RejectCode.unknownCommand);
      expect(
        _rejected(await h.submit(_env(h, 'r2', 'switch', payload: {'profileId': 'B'}))).code,
        RejectCode.badEnvelope,
      );
      expect(_rejected(await h.submit(_env(h, '', 'connect'))).code, RejectCode.badEnvelope);
      expect(
        _rejected(await h.submit(_env(h, 'r4', 'connect', payload: {'x': Object()}))).code,
        RejectCode.badEnvelope,
      );
      expect(
        _rejected(await h.submit(_env(h, 'r3', 'connect', payload: {'pad': 'x' * (SessionHost.maxPayloadBytes + 1)})))
            .code,
        RejectCode.badEnvelope,
      );
      expect(h.generation, 0, reason: 'nothing was accepted');
    });

    test('after the profile data are restored, requests of the earlier epoch cannot act', () async {
      final e = _Exec();
      final h = await _open(await _dir(), e);
      final before = _env(h, 'r1', 'connect');
      await h.rotateEpoch();
      final r = _rejected(await h.submit(before));
      expect(r.code, RejectCode.staleEpoch);
      expect(e.runs, isEmpty);
    });

    test('Accepted is in the journal before it is returned; the generation survives a restart', () async {
      final d = await _dir();
      final e = _Exec();
      final gate = e.gate = Completer<void>();
      final h = await _open(d, e);
      final r = _accepted(await h.submit(_env(h, 'r1', 'connect')));
      final j = _journal(d);
      expect(j['generation'], 1);
      expect((j['receipts'] as List).single, containsPair('requestId', 'r1'));
      expect(r.status, ReceiptStatus.accepted);
      gate.complete();
      await h.settled(r);
      await h.handBack();
      await h.lock.release();
      final h2 = await _open(d, _Exec());
      expect(h2.generation, 1);
      expect(h2.instanceId, isNot(h.instanceId));
    });
  });

  group('R4 old instance', () {
    test('killed after accepting: the next instance marks it interrupted, never runs it again, '
        'and the late result of the old instance is not recorded', () async {
      final d = await _dir();
      final e1 = _Exec();
      final gate = e1.gate = Completer<void>();
      final h1 = await _open(d, e1);
      final env = _env(h1, 'r1', 'switch', payload: {'profileId': 2});
      final running = h1.changes.firstWhere((e) => e.kind == 'running');
      final r = _accepted(await h1.submit(env));
      await running;
      expect(e1.runs, ['switch2'], reason: 'it started');
      await h1.abandon(); // the process is killed
      await h1.lock.drop();

      final e2 = _Exec()..core = 'on';
      final h2 = await _open(d, e2);
      final got = h2.getResult('c1', 'r1', env.catalogEpoch).receipt!;
      expect(got.status, ReceiptStatus.interrupted);
      expect(got.acceptedBy, h1.instanceId);
      expect(got.settledBy, h2.instanceId);
      expect(got.after?.core, 'on', reason: 'the resources were read back instead');
      expect(h2.handoffs.last.unsettled, 1);
      expect(h2.handoffs.last.to, 'host:${h2.instanceId}');

      // The retry reads that receipt; nothing runs on the new instance.
      final retry = await h2.submit(
        Envelope(
          clientId: 'c1',
          requestId: 'r1',
          catalogEpoch: env.catalogEpoch,
          expectedGeneration: 0,
          command: 'switch',
          payload: {'profileId': 2},
        ),
      );
      expect(_accepted(retry).status, ReceiptStatus.interrupted);
      expect(e2.runs, isEmpty);

      // The old instance's work ends now: its result is dropped.
      gate.complete();
      await pumpEventQueue();
      expect(h1.lateResultsDropped, 1);
      final j = (_journal(d)['receipts'] as List).single as Map;
      expect(j['status'], 'interrupted');
      expect(j['settledBy'], h2.instanceId);
      expect(r.generation, 1);
    });

    test('a cursor of the old instance, or one older than the kept events, needs a snapshot; '
        'the snapshot cursor then watches on', () async {
      final d = await _dir();
      final h1 = await _open(d, _Exec());
      await h1.settled(_accepted(await h1.submit(_env(h1, 'r1', 'connect'))));
      final oldCursor = h1.inspect().cursor;
      await h1.handBack();
      await h1.lock.release();

      final h2 = await _open(d, _Exec()..core = 'on');
      final w = h2.watch(oldCursor);
      expect(w, isA<SnapshotRequired>());
      final snap = (w as SnapshotRequired).snapshot;
      expect(snap.instanceId, h2.instanceId);
      expect(snap.generation, 1);
      expect(snap.confirmedDeploymentId, 'd1');

      // Re-read, then watch from the snapshot's cursor.
      final r = _accepted(await h2.submit(_env(h2, 'r2', 'disconnect', generation: snap.generation)));
      await h2.settled(r);
      final ev = h2.watch(snap.cursor) as HostEvents;
      expect(ev.events.map((e) => e.kind), ['accepted', 'running', 'observed', 'settled']);
      expect(ev.events.every((e) => e.instanceId == h2.instanceId), isTrue);

      // Many events later the old position is gone from the buffer.
      for (var i = 0; i < 100; i++) {
        await h2.settled(_accepted(await h2.submit(_env(h2, 'x$i', 'connect'))));
      }
      expect(h2.watch(snap.cursor), isA<SnapshotRequired>());
      expect(h2.watch(h2.inspect().cursor), isA<HostEvents>().having((e) => e.events, 'events', isEmpty));
    });

    test('a second owner of the same data directory gets AlreadyOwned until the first lets go of the lock; '
        'a hand-back keeps it with the old path', () async {
      final d = await _dir();
      final lock = await SessionLock.acquire(d);
      await expectLater(SessionLock.acquire(d), throwsA(isA<AlreadyOwned>()));
      final h1 = await SessionHost.open(d, _Exec(), lock: lock);
      await h1.handBack();
      await expectLater(SessionLock.acquire(d), throwsA(isA<AlreadyOwned>()), reason: 'the old path owns it');
      await lock.release();
      final h2 = await _open(d, _Exec());
      expect(h2.accepting, isTrue);
    });

    test('a journal of another format is not taken over and not overwritten', () async {
      final d = await _dir();
      await Directory('${d.path}/session').create();
      final f = File('${d.path}/session/host.json')..writeAsStringSync('{"format":2,"generation":9}');
      final lock = await SessionLock.acquire(d);
      await expectLater(SessionHost.open(d, _Exec(), lock: lock), throwsA(isA<HostJournalError>()));
      expect(f.readAsStringSync(), '{"format":2,"generation":9}');
      await lock.release();
      await f.writeAsString(
        '{"format":1,"generation":9,"catalogEpoch":"e","receipts":[],"tombstones":[],"handoffs":[]}',
      );
      final h = await _open(d, _Exec());
      expect(h.generation, 9);
    });
  });

  group('single writer in the app', () {
    test('default off: the old path writes and no host or journal exists', () async {
      final f = await openM1();
      expect(f.state.settings.sessionHost, isFalse);
      expect(f.state.sessionHost, isNull);
      await f.state.setActive(f.ids['A']!);
      await f.state.connect();
      expect(f.core.targets, ['start:A']);
      expect(File('${f.state.dataDir.path}/session/host.json').existsSync(), isFalse);
    }, skip: const bool.fromEnvironment('MIMOX_M3_HOST') ? 'the suite runs with the host on' : false);

    test(
      'the switch kept in settings starts the host at launch; where it is not supported the old path stays',
      () async {
        Future<AppState> launch(bool supported) async {
          final d = await _dir();
          SharedPreferences.setMockInitialValues({
            'session.host': true,
            'desktop.sysProxy': false,
            'update.onConnect': false,
          });
          final mihomo = await FakeMihomo.start();
          addTearDown(() => mihomo.server.close(force: true));
          final s = await AppState.openForTest(
            db: AppDb(NativeDatabase.memory()),
            core: ScriptedCore(mihomo),
            prefs: await SharedPreferences.getInstance(),
            dataDir: d,
            sessionHostSupported: supported,
          );
          addTearDown(s.dispose);
          return s;
        }

        final on = await launch(true);
        expect(on.sessionHost?.accepting, isTrue);
        expect(on.lastHandoff?.from, 'legacy');
        final off = await launch(false);
        expect(off.sessionHost, isNull);
      },
    );

    test(
      'every OS change of connect, switch, the system proxy switch and disconnect is made by the host, one at a time',
      () async {
        final f = await _hosted(proxy: true);
        final s = f.state;
        final h = s.sessionHost!;
        await s.setActive(f.ids['A']!);
        // Fired together, as impatient clicks would.
        await Future.wait([s.connect(), s.setActive(f.ids['B']!)]);
        await Future.wait([s.setSystemProxy(false), s.setActive(f.ids['A']!)]);
        await Future.wait([s.setSystemProxy(true), s.disconnect()]);
        expect(f.core.writes.map((w) => w.op), [
          'start:A',
          'proxy:set',
          'reload:B',
          'proxy:release',
          'reload:A',
          'proxy:set',
          'proxy:release',
          'stop',
        ]);
        expect(
          f.core.writes.every((w) => w.writer?.startsWith('host:${h.instanceId}:') ?? false),
          isTrue,
          reason: f.core.writes.join('\n'),
        );
        expect(f.core.maxConcurrent, 1, reason: 'never two writes at once');
        expect(h.generation, greaterThanOrEqualTo(6));
      },
    );

    test(
      'the receipt carries the real read-back of the system proxy; an outside change is read back on refresh',
      () async {
        final f = await _hosted(proxy: true);
        final s = f.state;
        final h = s.sessionHost!;
        final reads = f.core.observeCalls;
        final s0 = h.inspect();
        final env = Envelope(
          clientId: 'card',
          requestId: '1',
          catalogEpoch: s0.catalogEpoch,
          expectedGeneration: s0.generation,
          command: 'connect',
        );
        final r = await h.settled(_accepted(await h.submit(env)));
        expect(r.status, ReceiptStatus.succeeded);
        expect(r.after?.core, 'on');
        expect(r.after?.systemProxy, 'on');
        expect(r.after?.osProxyOwner, 'mimox');
        expect(r.after?.deploymentId, '${s.applier.serving!.rowId}:${s.applier.serving!.contentHash}');
        expect(f.core.observeCalls, greaterThan(reads), reason: 'read from the OS, not from memory');

        f.core.osServer = '10.0.0.1:3128'; // another program takes the setting
        final snap = await h.refresh();
        expect(snap.observed?.osProxyOwner, 'external');
        expect(snap.observed?.systemProxy, 'unknown');
        expect(snap.observed?.verified, isFalse);
      },
    );

    test('R1 through the host: B fails, C is newer, A comes back; the receipt says so', () async {
      final f = await _hosted();
      final s = f.state;
      final h = s.sessionHost!;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final a = s.applier.serving!;
      f.core.reloadErrors['B'] = 'B broke';
      final s0 = h.inspect();
      final r = await h.settled(
        _accepted(
          await h.submit(
            Envelope(
              clientId: 'card',
              requestId: 'b',
              catalogEpoch: s0.catalogEpoch,
              expectedGeneration: s0.generation,
              command: 'switch',
              payload: {'profileId': f.ids['B']},
            ),
          ),
        ),
      );
      expect(f.core.writes.map((w) => w.op), ['start:A', 'reload:B', 'reload:A']);
      expect(r.status, ReceiptStatus.failed);
      expect(r.error, contains('B broke'));
      expect(r.after?.core, 'on');
      expect(r.after?.deploymentId, '${a.rowId}:${a.contentHash}', reason: 'A runs, as before');
      expect(h.inspect().confirmedDeploymentId, '${a.rowId}:${a.contentHash}');
      expect(s.active?.id, f.ids['A']);
    });

    test('a second window on the same data directory gets AlreadyOwned and changes nothing', () async {
      final f = await _hosted();
      final mihomo = await FakeMihomo.start();
      addTearDown(() => mihomo.server.close(force: true));
      final core2 = _AttributingCore(mihomo);
      final s2 = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: core2,
        prefs: await SharedPreferences.getInstance(),
        dataDir: f.state.dataDir,
        sessionHostSupported: true,
      );
      addTearDown(s2.dispose);
      expect(await s2.enableSessionHost(), isFalse);
      expect(s2.sessionHostForeign, isNotNull);
      await s2.connect();
      expect(core2.writes, isEmpty);
      expect(s2.lastError, contains('另一个 MimoX 窗口'));
    });

    test(
      'hand back: writes stop, what was accepted finishes, the resources are checked, the old path takes over',
      () async {
        final f = await _hosted(proxy: true);
        final s = f.state;
        final h = s.sessionHost!;
        await s.setActive(f.ids['A']!);
        await s.connect();
        final genBefore = h.generation;

        // A switch is running when the user turns the host off; another
        // click comes in during the handoff.
        final running = h.changes.firstWhere((e) => e.kind == 'running');
        final b = s.setActive(f.ids['B']!);
        await running;
        final back = s.disableSessionHost();
        final a = s.setActive(f.ids['A']!);
        await Future.wait([b, back, a]);

        final rec = s.lastHandoff!;
        expect(rec.from, 'host:${h.instanceId}');
        expect(rec.to, 'legacy');
        expect(rec.unsettled, 0, reason: 'drained');
        expect(rec.generation, greaterThan(genBefore));
        expect(rec.deploymentId, isNotNull, reason: 'B, which the host finished');
        expect(rec.observed?.osProxyOwner, 'mimox');
        expect(rec.verified, isTrue);
        expect(HandoffRecord.compat, contains('unchanged'));
        final ops = f.core.writes.map((w) => '${w.op}@${w.writer == null ? 'legacy' : 'host'}').toList();
        expect(ops, ['start:A@host', 'proxy:set@host', 'reload:B@host', 'reload:A@legacy']);
        expect(f.core.maxConcurrent, 1);
        expect(s.sessionHost, isNull);
        expect(s.active?.id, f.ids['A']);

        // The old host refuses anything now.
        final late = await h.submit(
          Envelope(
            clientId: 'card',
            requestId: 'z',
            catalogEpoch: h.catalogEpoch,
            expectedGeneration: h.generation,
            command: 'disconnect',
          ),
        );
        expect(_rejected(late).code, RejectCode.notOwner);

        // Enabled again: a new instance, generations continue, the handoff
        // from the old path is recorded with what runs.
        expect(await s.enableSessionHost(), isTrue);
        final h2 = s.sessionHost!;
        expect(h2.instanceId, isNot(h.instanceId));
        expect(h2.generation, greaterThanOrEqualTo(rec.generation));
        expect(s.lastHandoff?.from, 'legacy');
        expect(s.lastHandoff?.deploymentId, '${s.applier.serving!.rowId}:${s.applier.serving!.contentHash}');
        await s.disconnect();
        expect(f.core.writes.last.writer, startsWith('host:${h2.instanceId}:'));
      },
    );

    test('taking over waits for what the old path is doing', () async {
      final f = await _hosted(enable: false);
      final s = f.state;
      await s.setActive(f.ids['A']!);
      final c = s.connect(); // old path
      final on = s.enableSessionHost();
      final d = s.disconnect(); // after the takeover: through the host
      await Future.wait([c, on, d]);
      final ops = f.core.writes.map((w) => '${w.op}@${w.writer == null ? 'legacy' : 'host'}').toList();
      expect(ops, ['start:A@legacy', 'stop@host']);
      expect(s.lastHandoff?.observed?.core, 'on', reason: 'A was running when the host took over');
    });
  });

  // Review of PR #6, round 1. Each test failed on dd8f695.
  group('review 1', () {
    /// The next journal write fails: its temporary file is a directory.
    Future<Directory> blockJournal(Directory d) async {
      final tmp = '${d.path}/session/host.json.tmp';
      await until(() => !File(tmp).existsSync()); // a write in flight ends first
      return Directory(tmp)..createSync(recursive: true);
    }

    // ---------------------------------------------------------- 1. one owner

    for (final hostOn in [false, true]) {
      test('1: host ${hostOn ? 'on' : 'off'}: a second window owns nothing; its startup, the proxy switch '
          'and quitting make no system proxy call; the first window keeps writing', () async {
        final f = await _hosted(proxy: true, enable: hostOn);
        final s1 = f.state;
        await s1.setActive(f.ids['A']!);
        await s1.connect();
        expect(f.core.osServer, isNotNull);

        final mihomo = await FakeMihomo.start();
        addTearDown(() => mihomo.server.close(force: true));
        // What a crash would leave looks the same from here: a receipt to restore.
        final core2 = _AttributingCore(mihomo)
          ..proxySupported = true
          ..stale = SysProxyRelease.restored;
        final s2 = await AppState.openForTest(
          db: AppDb(NativeDatabase.memory()),
          core: core2,
          prefs: await SharedPreferences.getInstance(),
          dataDir: s1.dataDir,
          sessionHostSupported: true,
        );
        addTearDown(s2.dispose);
        expect(s2.sessionHostForeign, isNotNull);
        await s2.setSystemProxy(false);
        await s2.setSystemProxy(true);
        await s2.shutdown();
        expect(core2.calls, isEmpty, reason: 'startup recovery, the switch and quitting');
        expect(s1.settings.systemProxy, isTrue, reason: 'the shared setting is not changed either');

        await s1.disconnect();
        expect(f.core.writes.map((w) => w.op).last, 'stop');
        expect(f.core.osServer, isNull);
      });
    }

    // ---------------------------------------------------------- 2. order

    for (final hostOn in [false, true]) {
      test('2: host ${hostOn ? 'on' : 'off'}: quitting during connect releases after what connect set; '
          'nothing is left set or running', () async {
        final f = await _hosted(proxy: true, enable: hostOn);
        final s = f.state;
        await s.setActive(f.ids['A']!);
        final gate = f.core.startGate = Completer<void>();
        final c = s.connect();
        await until(() => f.core.writes.isNotEmpty);
        final q = s.shutdown();
        await pumpEventQueue();
        gate.complete();
        await Future.wait([c, q]);
        expect(f.core.writes.map((w) => w.op), ['start:A', 'proxy:set', 'proxy:release', 'stop']);
        expect(f.core.osServer, isNull);
        expect(f.core.isRunning, isFalse);
        if (hostOn) {
          expect(f.core.writes.every((w) => w.writer != null), isTrue, reason: f.core.writes.join('\n'));
        }
      });
    }

    test(
      '2: turning the host off and quitting at once: the exit still releases, as the last write of the host',
      () async {
        final f = await _hosted(proxy: true);
        final s = f.state;
        final h = s.sessionHost!;
        await s.setActive(f.ids['A']!);
        await s.connect();
        await Future.wait([s.setSessionHost(false), s.shutdown()]);
        expect(f.core.osServer, isNull);
        expect(f.core.isRunning, isFalse);
        expect(f.core.writes.map((w) => w.op), ['start:A', 'proxy:set', 'proxy:release', 'stop']);
        expect(f.core.writes.every((w) => w.writer?.startsWith('host:${h.instanceId}:') ?? false), isTrue);
        expect(h.handoffs.last.to, 'exit');
      },
    );

    test('2: a request being accepted when the hand-back starts runs before it, never after', () async {
      final e = _Exec();
      final d = await _dir();
      final h = await _open(d, e);
      final hold = Completer<void>();
      h.journalFault = (_) => hold.future;
      final sub = h.submit(_env(h, 'r1', 'connect'));
      await pumpEventQueue();
      h.journalFault = null;
      final back = h.handBack();
      await pumpEventQueue();
      hold.complete();
      final reply = await sub;
      final rec = await back;
      if (reply case Accepted(:final receipt)) {
        expect(e.runs, ['connect']);
        expect(h.getResult('c1', 'r1', receipt.catalogEpoch).receipt?.status, ReceiptStatus.succeeded);
      } else {
        expect(_rejected(reply).code, RejectCode.notOwner);
        expect(e.runs, isEmpty);
      }
      expect(rec.unsettled, 0);
      final left = [for (final r in _journal(d)['receipts'] as List) (r as Map)['status']];
      expect(left.where((s) => s == 'accepted' || s == 'running'), isEmpty);
    });

    test('2: the resources cannot be read back at the hand-back: the host keeps the session', () async {
      final e = _Exec();
      final h = await _open(await _dir(), e);
      e.observeFails = true;
      await expectLater(h.handBack(), throwsA(anything));
      expect(h.accepting, isTrue);
      e.observeFails = false;
      await h.settled(_accepted(await h.submit(_env(h, 'r1', 'connect'))));
      expect(e.runs, ['connect']);
      expect((await h.handBack()).verified, isTrue);
    });

    test(
      '2: the OS read fails at the hand-back through the app: the host keeps the session and the switch stays on',
      () async {
        final f = await _hosted(proxy: true);
        final s = f.state;
        final h = s.sessionHost!;
        await s.setActive(f.ids['A']!);
        await s.connect();
        f.core.observeFails = true;
        await s.setSessionHost(false);
        expect(s.sessionHost, same(h));
        expect(h.accepting, isTrue);
        expect(s.settings.sessionHost, isTrue);
        expect(s.lastError, isNotNull);
        await s.disconnect();
        expect(f.core.writes.last.writer, startsWith('host:${h.instanceId}:'));
        f.core.observeFails = false;
        await s.setSessionHost(false);
        expect(s.sessionHost, isNull);
      },
    );

    test('2: the journal cannot be written at the hand-back: the host keeps the session', () async {
      final d = await _dir();
      final h = await _open(d, _Exec());
      final block = await blockJournal(d);
      await expectLater(h.handBack(), throwsA(anything));
      expect(h.accepting, isTrue);
      block.deleteSync();
      final rec = await h.handBack();
      expect((_journal(d)['handoffs'] as List).last, containsPair('from', 'host:${h.instanceId}'));
      expect(rec.to, 'legacy');
    });

    // ---------------------------------------------------------- 3. persistence

    test('3: concurrent retries wait for the persisted receipt; the accept write fails: none is accepted', () async {
      final d = await _dir();
      final h = await _open(d, _Exec());
      final env = _env(h, 'r1', 'connect');
      final block = await blockJournal(d);
      final replies = await Future.wait([h.submit(env), h.submit(env)]);
      expect(replies.whereType<Accepted>(), isEmpty, reason: '$replies');
      expect(h.getResult('c1', 'r1', env.catalogEpoch).receipt, isNull);
      block.deleteSync();
    });

    test('3: a concurrent retry answers once the receipt is on disk, with that receipt', () async {
      final d = await _dir();
      final e = _Exec();
      final h = await _open(d, e);
      final env = _env(h, 'r1', 'connect');
      final hold = Completer<void>();
      h.journalFault = (_) => hold.future;
      final a = h.submit(env);
      await pumpEventQueue();
      h.journalFault = null;
      var retried = false;
      final b = h.submit(env).whenComplete(() => retried = true);
      await pumpEventQueue();
      expect(retried, isFalse, reason: 'the receipt is not on disk yet');
      hold.complete();
      final (ra, rb) = (_accepted(await a), await b);
      expect(rb, isA<Accepted>().having((x) => x.replay, 'replay', isTrue));
      expect(_accepted(rb).generation, ra.generation);
      await h.settled(ra);
      expect(e.runs, ['connect']);
    });

    test('3: the result is published only once it is on disk; a later write records it', () async {
      final d = await _dir();
      final e = _Exec()..gate = Completer<void>();
      final h = await _open(d, e);
      final gate = e.gate!;
      final r = _accepted(await h.submit(_env(h, 'r1', 'connect')));
      await pumpEventQueue();
      final block = await blockJournal(d);
      gate.complete();
      await expectLater(h.settled(r), throwsA(anything));
      expect(h.getResult('c1', 'r1', r.catalogEpoch).receipt?.status.settled, isFalse);
      expect(((_journal(d)['receipts'] as List).single as Map)['status'], 'accepted');
      expect(h.inspect().journalError, isNotNull);
      expect(_rejected(await h.submit(_env(h, 'r2', 'disconnect'))).code, RejectCode.unavailable);

      block.deleteSync();
      await h.refresh();
      expect(h.getResult('c1', 'r1', r.catalogEpoch).receipt?.status, ReceiptStatus.succeeded);
      expect(((_journal(d)['receipts'] as List).single as Map)['status'], 'succeeded');
      expect(h.inspect().journalError, isNull);
      await h.settled(_accepted(await h.submit(_env(h, 'r3', 'disconnect'))));
      expect(e.runs, ['connect', 'disconnect']);
    });

    // ---------------------------------------------------------- 4. epoch, read-back

    test('4: a request accepted before the profile data were restored has no side effect', () async {
      final e = _Exec();
      final h = await _open(await _dir(), e);
      final gate = Completer<void>();
      final restore = h.runInternal('restore', () async {
        await gate.future;
        await h.rotateEpoch();
      });
      final r = _accepted(await h.submit(_env(h, 's', 'switch', payload: {'profileId': 1})));
      gate.complete();
      await restore;
      final done = await h.settled(r);
      expect(done.status, ReceiptStatus.failed);
      expect(done.error, contains('restored'));
      expect(e.runs, isEmpty);
    });

    for (final hostOn in [false, true]) {
      test(
        '4: host ${hostOn ? 'on' : 'off'}: a click made while a restore waits its turn does not run after it',
        () async {
          final f = await _hosted(enable: hostOn);
          final s = f.state;
          final backup = await s.readBackupBytes(await (await s.exportBackup()).readAsBytes());
          await s.setActive(f.ids['A']!);
          final gate = f.core.startGate = Completer<void>();
          final c = s.connect();
          await until(() => f.core.writes.isNotEmpty);
          final restore = s.restore(backup);
          final b = s.setActive(f.ids['B']!); // on the data the window shows
          await pumpEventQueue();
          gate.complete();
          await Future.wait([c, restore, b]);
          expect(f.core.writes.map((w) => w.op), isNot(anyOf(contains('start:B'), contains('reload:B'))));
          expect(s.active?.id, isNot(f.ids['B']));
          expect(s.lastError, contains('资料已经恢复'));
        },
      );
    }

    test('4: after the system proxy switch and a reload, Inspect and Watch show the new read-back', () async {
      final f = await _hosted(proxy: true);
      final s = f.state;
      final h = s.sessionHost!;
      await s.setActive(f.ids['A']!);
      await s.connect();
      expect(h.inspect().observed?.systemProxy, 'on');
      var cursor = h.inspect().cursor;
      await s.setSystemProxy(false);
      expect(h.inspect().observed?.systemProxy, 'off');
      expect((h.watch(cursor) as HostEvents).events.map((e) => e.kind), contains('observed'));

      f.core.osServer = '10.0.0.1:3128'; // another program
      cursor = h.inspect().cursor;
      await s.reapply();
      expect(h.inspect().observed?.osProxyOwner, 'external');
      expect((h.watch(cursor) as HostEvents).events.map((e) => e.kind), contains('observed'));
    });

    // ---------------------------------------------------------- 5. lifecycle

    test('5: a background diagnosis that ends after the app state is disposed notifies and writes nothing', () async {
      final f = await openM1(profiles: {'A': (t) => simpleProfile(t).replaceFirst('127.0.0.1', 'node.example.com')});
      final s = f.state;
      f.mihomo.onDelay = (_) async => null; // the node in use fails its test
      final probing = Completer<void>();
      final hold = Completer<void>();
      s.dnsProbeOverride = (host) async {
        if (!probing.isCompleted) probing.complete();
        await hold.future;
        return DnsProbeResult(
          host: host,
          systemIps: const ['203.0.113.1'],
          systemError: false,
          cnDohIps: const ['203.0.113.1'],
          overseasDohIps: const ['203.0.113.1'],
          overseasDohReachable: true,
        );
      };
      await s.setActive(f.ids['A']!);
      await s.connect();
      await probing.future.timeout(const Duration(seconds: 5));
      final writes = f.core.targets.length;
      s.dispose();
      hold.complete();
      await pumpEventQueue();
      expect(f.core.targets.length, writes);
    });
  });

  group('review 2', () {
    String? onDisk(Directory d, String requestId) => [
      for (final r in _journal(d)['receipts'] as List)
        if ((r as Map)['requestId'] == requestId) r['status'] as String,
    ].firstOrNull;

    /// The next instance on [d], after [h] was killed.
    Future<SessionHost> restart(Directory d, SessionHost h) async {
      await h.abandon();
      await h.lock.drop();
      return _open(d, _Exec());
    }

    // ---------------------------------------------------------- 1. commit order

    test('1: a request accepted while a result is being written does not undo that result on disk', () async {
      final d = await _dir();
      final e = _Exec();
      final h = await _open(d, e);
      final hold = holdAt(h, 'settle');
      final a = _accepted(await h.submit(_env(h, 'a', 'connect')));
      await hold.reached.future;
      final gateB = e.gate = Completer<void>();
      addTearDown(() => gateB.isCompleted ? null : gateB.complete());
      final subB = h.submit(_env(h, 'b', 'switch', payload: {'profileId': 1}));
      await pumpEventQueue();
      hold.release.complete();
      final doneA = await h.settled(a);
      final b = _accepted(await subB);
      expect(doneA.status, ReceiptStatus.succeeded);
      expect(onDisk(d, 'a'), 'succeeded');
      expect(onDisk(d, 'b'), 'accepted');

      final h2 = await restart(d, h);
      expect(h2.getResult('c1', 'a', a.catalogEpoch).receipt?.status, ReceiptStatus.succeeded);
      expect(h2.getResult('c1', 'b', b.catalogEpoch).receipt?.status, ReceiptStatus.interrupted);
    });

    test('1: a result written while a request is being accepted keeps that receipt on disk', () async {
      final d = await _dir();
      final e = _Exec();
      final gateA = e.gate = Completer<void>();
      final h = await _open(d, e);
      final a = _accepted(await h.submit(_env(h, 'a', 'connect')));
      await until(() => e.runs.isNotEmpty);
      final hold = holdAt(h, 'accept');
      final subB = h.submit(_env(h, 'b', 'switch', payload: {'profileId': 1}));
      await hold.reached.future;
      final gateB = e.gate = Completer<void>();
      addTearDown(() => gateB.isCompleted ? null : gateB.complete());
      gateA.complete(); // A's result is written behind B's receipt
      await pumpEventQueue();
      hold.release.complete();
      final b = _accepted(await subB);
      final doneA = await h.settled(a);
      expect(doneA.status, ReceiptStatus.succeeded);
      expect(onDisk(d, 'a'), 'succeeded');
      expect(onDisk(d, 'b'), anyOf('accepted', 'running'));

      final h2 = await restart(d, h);
      expect(h2.getResult('c1', 'a', a.catalogEpoch).receipt?.status, ReceiptStatus.succeeded);
      expect(h2.getResult('c1', 'b', b.catalogEpoch).receipt?.status, ReceiptStatus.interrupted);
    });

    // ---------------------------------------------------------- 2. one host

    test('2: turning the host on twice at once, or again, takes the session over once', () async {
      final f = await _hosted(enable: false);
      final s = f.state;
      int takeovers() {
        if (!File('${s.dataDir.path}/session/host.json').existsSync()) return 0;
        return (_journal(s.dataDir)['handoffs'] as List).where((h) => (h as Map)['from'] == 'legacy').length;
      }

      final before = takeovers();
      expect(await Future.wait([s.enableSessionHost(), s.enableSessionHost()]), [true, true]);
      final h = s.sessionHost!;
      await Future.wait([s.setSessionHost(true), s.setSessionHost(true)]);
      await s.setSessionHost(true);
      expect(s.sessionHost, same(h));
      expect(takeovers() - before, 1);
      await s.setActive(f.ids['A']!);
      await s.connect();
      expect(f.core.writes.map((w) => w.writer), everyElement(startsWith('host:${h.instanceId}:')));
    });

    // ---------------------------------------------------------- 3. epoch first

    test('3: the new epoch cannot be written: rotateEpoch fails and the old epoch stays', () async {
      final d = await _dir();
      final e = _Exec();
      final h = await _open(d, e);
      final before = h.catalogEpoch;
      h.journalFault = (p) async {
        if (p == 'epoch') throw const FileSystemException('injected: disk full');
      };
      await expectLater(h.rotateEpoch(), throwsA(isA<FileSystemException>()));
      expect(h.catalogEpoch, before);
      expect(_journal(d)['catalogEpoch'], before);
      h.journalFault = null;
      await h.settled(_accepted(await h.submit(_env(h, 'r', 'connect'))));
      expect(e.runs, ['connect']);
    });

    test('3: host on: the epoch cannot be written: the restore stops before the data are replaced', () async {
      final f = await _hosted();
      final s = f.state;
      await s.setActive(f.ids['A']!);
      final backup = await s.readBackupBytes(await (await s.exportBackup()).readAsBytes());
      await s.setActive(f.ids['B']!);
      await s.connect();
      final h = s.sessionHost!;
      h.journalFault = (p) async {
        if (p == 'epoch') throw const FileSystemException('injected: disk full');
      };
      await s.restore(backup);
      h.journalFault = null;
      expect(s.lastError, contains('disk full'));
      expect(s.active?.id, f.ids['B'], reason: 'the data were not replaced');
      expect(f.core.isRunning, isTrue, reason: 'nothing was stopped for it');
      await s.setActive(f.ids['A']!);
      expect(f.core.writes.map((w) => w.op).last, 'reload:A');
    });

    for (final hostOn in [false, true]) {
      test('3: host ${hostOn ? 'on' : 'off'}: a click made during a restore is refused, '
          'and does not run on the restored data', () async {
        final f = await _hosted(enable: hostOn);
        final s = f.state;
        await s.setActive(f.ids['A']!);
        await s.connect();
        final backup = await s.readBackupBytes(await (await s.exportBackup()).readAsBytes());
        final gate = f.core.stopGate = Completer<void>();
        final restore = s.restore(backup);
        await until(() => f.core.writes.any((w) => w.op == 'stop'));
        final click = s.setActive(f.ids['B']!); // the old window's id
        await pumpEventQueue();
        final said = s.lastError;
        gate.complete();
        await Future.wait([restore, click]);
        expect(said, contains('正在恢复资料'));
        await pumpEventQueue();
        expect(f.core.writes.map((w) => w.op), isNot(anyOf(contains('start:B'), contains('reload:B'))));
        expect(s.active?.id, f.ids['A']);
      });

      test('3: host ${hostOn ? 'on' : 'off'}: the tray\'s connect/disconnect during a restore is refused', () async {
        final f = await _hosted(enable: hostOn);
        final s = f.state;
        await s.setActive(f.ids['A']!);
        await s.connect();
        final backup = await s.readBackupBytes(await (await s.exportBackup()).readAsBytes());
        final gate = f.core.stopGate = Completer<void>();
        final restore = s.restore(backup);
        await until(() => f.core.writes.any((w) => w.op == 'stop'));
        final stopped = f.core.writes.length;
        final click = s.running ? s.disconnect() : s.connect(); // DesktopShell 'toggle'
        await pumpEventQueue();
        final said = s.lastError;
        gate.complete();
        await Future.wait([restore, click]);
        expect(said, contains('正在恢复资料'));
        await pumpEventQueue();
        expect(f.core.writes.skip(stopped).map((w) => w.op), isNot(contains(startsWith('start'))));
      });
    }

    // ---------------------------------------------------------- 4. hand-back

    test('4: a release running when the hand-back starts ends first; the hand-back reads after it', () async {
      final e = _Exec()..core = 'on';
      final h = await _open(await _dir(), e);
      final gate = Completer<void>();
      final em = h.emergency('coreExited', () async {
        await gate.future;
        e.core = 'off';
      });
      var handed = false;
      final back = h.handBack().whenComplete(() => handed = true);
      await pumpEventQueue();
      expect(handed, isFalse, reason: 'the release still runs');
      gate.complete();
      await em;
      final rec = await back;
      expect(rec.observed?.core, 'off');
    });

    test('4: the core state is unknown and the OS reads fine: the host keeps the session', () async {
      final e = _Exec()..core = 'unknown';
      final h = await _open(await _dir(), e);
      await expectLater(h.handBack(), throwsA(anything));
      expect(h.accepting, isTrue);
      e.core = 'off';
      expect((await h.handBack()).verified, isTrue);
    });

    test('4: the core exit is not confirmed: turning the host off keeps it, the switch stays on', () async {
      final f = await _hosted(proxy: true);
      final s = f.state;
      final h = s.sessionHost!;
      f.core.unconfirmed = true;
      await s.setSessionHost(false);
      expect(s.sessionHost, same(h));
      expect(h.accepting, isTrue);
      expect(s.settings.sessionHost, isTrue);
      f.core.unconfirmed = false;
      await s.setSessionHost(false);
      expect(s.sessionHost, isNull);
    });

    test('4: quitting while the hand-back is being recorded: one owner releases, the one the journal names', () async {
      final f = await _hosted(proxy: true);
      final s = f.state;
      final h = s.sessionHost!;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final hold = holdAt(h, 'handoff');
      final off = s.setSessionHost(false);
      await hold.reached.future;
      final quit = s.shutdown();
      // A window to observe that nothing is released while the owner changes.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(f.core.writes.map((w) => w.op), isNot(contains('proxy:release')));
      hold.release.complete();
      await Future.wait([off, quit]);
      expect(f.core.osServer, isNull);
      expect(f.core.isRunning, isFalse);
      final ops = f.core.writes.map((w) => w.op).toList();
      expect(ops.where((o) => o == 'proxy:release'), hasLength(1));
      expect(ops.where((o) => o == 'stop'), hasLength(1));
      final last = (_journal(s.dataDir)['handoffs'] as List).last as Map;
      final release = f.core.writes.where((w) => w.op == 'proxy:release' || w.op == 'stop');
      if (last['to'] == 'legacy') {
        expect(release.map((w) => w.writer), everyElement(isNull), reason: 'handed back: the old path releases');
      } else {
        expect(last['to'], 'exit');
        expect(release.map((w) => w.writer), everyElement(startsWith('host:${h.instanceId}:')));
      }
    });

    // ---------------------------------------------------------- 5. lifecycle

    test('5: dispose lets go of the session; the folder can be deleted once it says so', () async {
      final mihomo = await FakeMihomo.start();
      addTearDown(() => mihomo.server.close(force: true));
      final dir = await Directory.systemTemp.createTemp('mimox-m3-closed-');
      final s = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: ScriptedCore(mihomo),
        prefs: await SharedPreferences.getInstance(),
        dataDir: dir,
        sessionHostSupported: true,
      );
      expect(await s.enableSessionHost(), isTrue);
      final h = s.sessionHost!;
      unawaited(s.reapply()); // a write still in the host's loop
      s.dispose();
      await s.closed;
      expect(h.gone, isTrue);
      expect(h.lock.held, isFalse);
      await dir.delete(recursive: true);
    });
  });

  group('review 3', () {
    String? journalText(Directory d) {
      final f = File('${d.path}/session/host.json');
      return f.existsSync() ? f.readAsStringSync() : null;
    }

    // ---------------------------------------------------------- 1. release during the record

    test('1: a core-exit release starting while the hand-back is written: the hand-back waits for it '
        'and its record holds the read after it', () async {
      final d = await _dir();
      final e = _Exec()..core = 'on';
      final h = await _open(d, e);
      final hold = holdAt(h, 'handoff');
      var handed = false;
      final back = h.handBack().then((r) {
        handed = true;
        return r;
      });
      await hold.reached.future;
      final gate = Completer<void>();
      final release = h.emergency('coreExited', () async {
        await gate.future;
        e.core = 'off';
      });
      hold.release.complete();
      await pumpEventQueue();
      expect(handed, isFalse, reason: 'the old path cannot write while the release runs');
      expect(h.gone, isFalse);
      expect(h.handoffs.any((r) => r.to == 'legacy'), isFalse,
          reason: 'stale legacy handoff record is not written while the release still runs');
      gate.complete();
      await release;
      final rec = await back;
      expect(rec.observed?.core, 'off');
      final last = (_journal(d)['handoffs'] as List).last as Map;
      expect(last['to'], 'legacy');
      expect((last['observed'] as Map)['core'], 'off');
    });

    test('1: through the app: the core exits while the hand-back is written; '
        'the old path takes over only after the host released, with the read after it', () async {
      final f = await _hosted(proxy: true);
      final s = f.state;
      final h = s.sessionHost!;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final hold = holdAt(h, 'handoff');
      final off = s.setSessionHost(false);
      await hold.reached.future;
      final gate = f.core.releaseGate = Completer<void>();
      await f.core.crash();
      await until(() => f.core.writes.any((w) => w.op == 'proxy:release'));
      hold.release.complete();
      await pumpEventQueue();
      expect(s.sessionHost, same(h), reason: 'the release still runs under the host');
      expect(h.gone, isFalse);
      expect(
        h.handoffs.any((r) => r.from == 'host:${h.instanceId}' && r.to == 'legacy'),
        isFalse,
        reason: 'stale legacy handoff record is not written while the release still runs',
      );
      expect(h.handoffs.last.to, 'host:${h.instanceId}');
      gate.complete();
      await off;
      expect(s.sessionHost, isNull);
      expect(f.core.osServer, isNull);
      expect(f.core.writes.where((w) => w.op == 'proxy:release').single.writer, startsWith('host:${h.instanceId}:'));
      final last = (_journal(s.dataDir)['handoffs'] as List).last as Map;
      expect(last['to'], 'legacy');
      expect((last['observed'] as Map)['systemProxy'], 'off');
    });

    // ---------------------------------------------------------- 2. enable vs exit, dispose, lock

    test('2: disposed while the host being enabled reads back: after closed another owner gets the lock; '
        'the old instance installs no host, writes no journal and makes no system call', () async {
      final f = await _hosted(proxy: true, enable: false);
      final s = f.state;
      final journal = journalText(s.dataDir);
      final calls = f.core.calls.length;
      final gate = f.core.observeGate = Completer<void>();
      final enabled = s.enableSessionHost();
      await f.core.observing.future;
      s.dispose();
      await s.closed;
      final next = await SessionLock.acquire(s.dataDir);
      addTearDown(next.release);
      gate.complete();
      expect(await enabled, isFalse);
      await pumpEventQueue();
      expect(s.sessionHost, isNull);
      expect(journalText(s.dataDir), journal, reason: 'the journal is the next owner\'s now');
      expect(f.core.calls.skip(calls), isNot(anyOf(contains('set'), contains('release'))));
    });

    test('2: quitting while the host being enabled reads back: the exit releases once, on the old path, '
        'and no host is left serving', () async {
      final f = await _hosted(proxy: true, enable: false);
      final s = f.state;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final gate = f.core.observeGate = Completer<void>();
      final enabled = s.enableSessionHost();
      await f.core.observing.future;
      final quit = s.shutdown();
      await pumpEventQueue();
      gate.complete();
      await quit;
      expect(await enabled, isFalse);
      expect(s.sessionHost, isNull);
      expect(f.core.osServer, isNull);
      expect(f.core.isRunning, isFalse);
      final release = f.core.writes.where((w) => w.op == 'proxy:release' || w.op == 'stop').toList();
      expect(release.map((w) => w.op), ['proxy:release', 'stop']);
      expect(release.map((w) => w.writer), everyElement(isNull), reason: 'no host owned the session at the exit');
    });
  });

  group('review 4', () {
    test('the proxy switch turned off while the host being enabled reads back: it runs after the handoff, '
        'by the host, and the record holds what was on the OS at the handoff', () async {
      final f = await _hosted(proxy: true, enable: false);
      final s = f.state;
      await s.setActive(f.ids['A']!);
      await s.connect();
      expect(f.core.osServer, isNotNull);
      final read = f.core.observeGate = Completer<void>();
      final release = f.core.releaseGate = Completer<void>();
      addTearDown(() {
        if (!read.isCompleted) read.complete();
        if (!release.isCompleted) release.complete();
      });
      final enabled = s.enableSessionHost();
      await f.core.observing.future;
      final off = s.setSystemProxy(false);
      await pumpEventQueue();
      expect(
        f.core.writes.where((w) => w.op == 'proxy:release'),
        isEmpty,
        reason: 'nothing writes while the host takes the session',
      );
      read.complete();
      expect(await enabled, isTrue);
      final h = s.sessionHost!;
      expect(h.handoffs.last.observed?.systemProxy, 'on');
      expect(f.core.osServer, isNotNull, reason: 'the record is what the OS held when the host took over');
      await until(() => f.core.writes.any((w) => w.op == 'proxy:release'));
      expect(f.core.writes.where((w) => w.op == 'proxy:release').single.writer, startsWith('host:${h.instanceId}:'));
      release.complete();
      await off;
      expect(f.core.osServer, isNull);
      expect(s.runtimeFacts.systemProxy.observed.name, 'off');
    });

    test('the proxy switch turned off before the host is enabled: the old path finishes it first, '
        'and the record holds the read after it', () async {
      final f = await _hosted(proxy: true, enable: false);
      final s = f.state;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final release = f.core.releaseGate = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final off = s.setSystemProxy(false);
      await until(() => f.core.writes.any((w) => w.op == 'proxy:release'));
      var opened = false;
      final enabled = s.enableSessionHost().then((ok) => opened = ok);
      await pumpEventQueue();
      expect(opened, isFalse, reason: 'the host waits for the write the old path admitted');
      release.complete();
      await off;
      expect(await enabled, isTrue);
      expect(f.core.writes.where((w) => w.op == 'proxy:release').single.writer, isNull);
      expect(s.sessionHost!.handoffs.last.observed?.systemProxy, 'off');
    });
  });

  group('review 5', () {
    /// The old path's system proxy release has started and not ended.
    bool oldPathReleasing(_Hosted f, Completer<void> gate) =>
        !gate.isCompleted && f.core.writes.any((w) => w.op == 'proxy:release' && w.writer == null);

    test('the core exits while the host being enabled reads back: once enabled, no release runs on the old path; '
        'the record holds the OS at the handoff and the release is the host\'s', () async {
      final f = await _hosted(proxy: true, enable: false);
      final s = f.state;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final read = f.core.observeGate = Completer<void>();
      final release = f.core.releaseGate = Completer<void>();
      addTearDown(() {
        if (!read.isCompleted) read.complete();
        if (!release.isCompleted) release.complete();
      });
      final enabled = s.enableSessionHost();
      await f.core.observing.future;
      await f.core.crash();
      await pumpEventQueue();
      read.complete();
      expect(await enabled, isTrue);
      expect(oldPathReleasing(f, release), isFalse, reason: 'the host took over while the old path released');
      final h = s.sessionHost!;
      expect(h.handoffs.last.observed?.systemProxy, f.core.osServer == null ? 'off' : 'on');
      expect(h.handoffs.last.observed?.core, 'off');
      await until(() => f.core.writes.any((w) => w.op == 'proxy:release'));
      expect(f.core.writes.where((w) => w.op == 'proxy:release').single.writer, startsWith('host:${h.instanceId}:'));
      release.complete();
      await until(() => f.core.osServer == null);
      await h.refresh();
      expect(h.inspect().observed?.systemProxy, 'off');
    });

    test('the core exited and the old path is releasing when the host is enabled: '
        'the host waits for the release and records the read after it', () async {
      final f = await _hosted(proxy: true, enable: false);
      final s = f.state;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final release = f.core.releaseGate = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      await f.core.crash();
      await until(() => f.core.writes.any((w) => w.op == 'proxy:release'));
      var opened = false;
      final enabled = s.enableSessionHost().then((ok) => opened = ok);
      await pumpEventQueue();
      expect(opened, isFalse, reason: 'the host waits for the release the old path started');
      release.complete();
      expect(await enabled, isTrue);
      expect(f.core.writes.where((w) => w.op == 'proxy:release').single.writer, isNull);
      expect(f.core.osServer, isNull);
      expect(s.sessionHost!.handoffs.last.observed?.systemProxy, 'off');
    });
  });

  group('review 6', () {
    String? journalText(Directory d) {
      final f = File('${d.path}/session/host.json');
      return f.existsSync() ? f.readAsStringSync() : null;
    }

    test('enable reads back, the core exits, the old instance is disposed, a new one takes the lock, '
        'then the read-back goes on: the old instance writes nothing more', () async {
      final f = await _hosted(proxy: true, enable: false);
      final s = f.state;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final journal = journalText(s.dataDir);
      final read = f.core.observeGate = Completer<void>();
      addTearDown(() {
        if (!read.isCompleted) read.complete();
      });
      final enabled = s.enableSessionHost();
      await f.core.observing.future;
      await f.core.crash();
      await pumpEventQueue();
      s.dispose();
      await s.closed;
      final next = await SessionLock.acquire(s.dataDir);
      addTearDown(next.release);
      final calls = f.core.calls.length;
      final writes = f.core.writes.length;
      read.complete();
      expect(await enabled, isFalse);
      await pumpEventQueue();
      expect(s.sessionHost, isNull);
      expect(f.core.calls.skip(calls), isEmpty, reason: 'the lock is the next owner\'s');
      expect(f.core.writes.skip(writes), isEmpty);
      expect(journalText(s.dataDir), journal);
    });

    test('an old-path write running when the state is disposed: the lock is let go only after it ended', () async {
      final f = await _hosted(proxy: true, enable: false);
      final s = f.state;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final release = f.core.releaseGate = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final off = s.disconnect();
      await until(() => f.core.writes.any((w) => w.op == 'proxy:release'));
      s.dispose();
      var closed = false;
      unawaited(s.closed.then((_) => closed = true));
      await pumpEventQueue();
      expect(closed, isFalse, reason: 'the release in flight is the old instance\'s');
      await expectLater(SessionLock.acquire(s.dataDir), throwsA(isA<AlreadyOwned>()));
      release.complete();
      await off;
      await s.closed;
      final writes = f.core.writes.length;
      final next = await SessionLock.acquire(s.dataDir);
      addTearDown(next.release);
      await pumpEventQueue();
      expect(f.core.writes.skip(writes), isEmpty);
    });
  });

  group('handoff evidence: failed hand-back never leaves a verified legacy record', () {
    test('release arrives during hand-back commit, then re-read fails: host keeps session and no legacy record exists',
        () async {
      final d = await _dir();
      final e = _Exec()..core = 'on';
      final h = await _open(d, e);
      final hold = holdAt(h, 'handoff');
      final back = h.handBack();
      await hold.reached.future;

      final gate = Completer<void>();
      final release = h.emergency('coreExited', () async {
        await gate.future;
        e.core = 'unknown';
      });
      hold.release.complete();
      await pumpEventQueue();
      expect(h.handoffs.any((r) => r.to == 'legacy'), isFalse,
          reason: 'no premature legacy record while release is still running');
      expect((_journal(d)['handoffs'] as List).any((r) => (r as Map)['to'] == 'legacy'), isFalse);

      gate.complete();
      await release;
      await expectLater(back, throwsA(isA<StateError>()));

      expect(h.accepting, isTrue, reason: 'failed hand-back keeps the session with the host');
      expect(h.handoffs.any((r) => r.to == 'legacy'), isFalse);
      final onDisk = (_journal(d)['handoffs'] as List).cast<Map>();
      expect(onDisk.any((r) => r['to'] == 'legacy'), isFalse,
          reason: 'journal must not contain a verified legacy record after hand-back failed');
      expect(onDisk.last['to'], 'host:${h.instanceId}');

      // Once resources read back cleanly, a subsequent hand-back succeeds and writes one verified legacy record.
      e.core = 'off';
      final rec = await h.handBack();
      expect(rec.verified, isTrue);
      expect(rec.to, 'legacy');
      expect(rec.observed?.core, 'off');
      final finalDisk = (_journal(d)['handoffs'] as List).cast<Map>();
      expect(finalDisk.where((r) => r['to'] == 'legacy'), hasLength(1));
      expect((finalDisk.last['observed'] as Map)['core'], 'off');
    });

    test('release arrives during hand-back commit, then retry journal write fails: no legacy record left on disk',
        () async {
      final d = await _dir();
      final e = _Exec()..core = 'on';
      final h = await _open(d, e);
      final hold = holdAt(h, 'handoff');
      final back = h.handBack();
      await hold.reached.future;

      final gate = Completer<void>();
      final release = h.emergency('coreExited', () async {
        await gate.future;
        e.core = 'off';
      });
      // Next handoff commit fails with disk full.
      h.journalFault = (p) async {
        if (p == 'handoff') throw const FileSystemException('injected: disk full');
      };
      hold.release.complete();
      await pumpEventQueue();
      gate.complete();
      await release;
      await expectLater(back, throwsA(isA<FileSystemException>()));

      expect(h.accepting, isTrue);
      expect(h.handoffs.any((r) => r.to == 'legacy'), isFalse);
      final onDisk = (_journal(d)['handoffs'] as List).cast<Map>();
      expect(onDisk.any((r) => r['to'] == 'legacy'), isFalse,
          reason: 'failed retry commit must not leave an earlier verified legacy record on disk');
    });

    test('through the app: core crashes during hand-back commit and leaves unconfirmed exit: no legacy record on disk',
        () async {
      final f = await _hosted(proxy: true);
      final s = f.state;
      final h = s.sessionHost!;
      await s.setActive(f.ids['A']!);
      await s.connect();
      final hold = holdAt(h, 'handoff');
      final off = s.setSessionHost(false);
      await hold.reached.future;

      final gate = f.core.releaseGate = Completer<void>();
      f.core.unconfirmed = true;
      await f.core.crash();
      await until(() => f.core.writes.any((w) => w.op == 'proxy:release'));
      hold.release.complete();
      await pumpEventQueue();
      gate.complete();
      await off;

      expect(s.sessionHost, same(h), reason: 'host keeps the session when hand-back fails');
      expect(s.settings.sessionHost, isTrue);
      expect(s.lastHandoff?.to, 'host:${h.instanceId}');
      expect(h.handoffs.any((r) => r.from == 'host:${h.instanceId}' && r.to == 'legacy'), isFalse);
      final onDisk = (_journal(s.dataDir)['handoffs'] as List).cast<Map>();
      expect(onDisk.any((r) => r['from'] == 'host:${h.instanceId}' && r['to'] == 'legacy'), isFalse,
          reason: 'failed setSessionHost(false) must not leave a verified legacy handoff record');
      expect(onDisk.last['to'], 'host:${h.instanceId}');

      // After core exit is confirmed, handing back succeeds cleanly.
      f.core.unconfirmed = false;
      await s.setSessionHost(false);
      expect(s.sessionHost, isNull);
      expect(s.lastHandoff?.to, 'legacy');
      expect(s.lastHandoff?.verified, isTrue);
      final after = (_journal(s.dataDir)['handoffs'] as List).cast<Map>();
      expect(after.where((r) => r['from'] == 'host:${h.instanceId}' && r['to'] == 'legacy'), hasLength(1));
    });
  });

  // Windows acceptance of 7a67b7c, step 6: killed during a switch and
  // started again with the host on, the takeover was recorded with the
  // system proxy unknown while the registry held the original values, and
  // the record did not say why. It says so now.
  group('acceptance 1: why the system proxy is unknown at a takeover', () {
    for (final (name, makeCore, state, why) in [
      (
        'a takeover the killed process left unresolved',
        (FakeMihomo m) =>
            _AttributingCore(m)
              ..stale = const SysProxyRelease('unresolved', unknown: ['ProxyServer'], reason: 'killed'),
        'unknown',
        '上次设置系统代理没有完成',
      ),
      ('a restore that was not confirmed', (FakeMihomo m) => _StaleRestoreFails(m), 'unknown', '系统代理没有确认恢复'),
      (
        'a restore that was confirmed',
        (FakeMihomo m) => _AttributingCore(m)..stale = SysProxyRelease.restored,
        'off',
        null,
      ),
    ]) {
      test('$name: the handoff says $state${why == null ? ', no reason' : ' and why'}', () async {
        final f = await openM1(
          prefs: {'desktop.sysProxy': true, 'session.host': true},
          makeCore: (m) => makeCore(m)..proxySupported = true,
          sessionHostSupported: true,
        );
        final h = f.state.sessionHost!;
        final seen = h.handoffs.last.observed!;
        expect(seen.systemProxy, state);
        final onDisk = ((_journal(f.state.dataDir)['handoffs'] as List).last as Map)['observed'] as Map;
        if (why == null) {
          expect(seen.systemProxyReason, isNull);
          expect(onDisk.containsKey('systemProxyReason'), isFalse, reason: 'written only when there is one');
        } else {
          expect(seen.systemProxyReason, contains(why));
          expect(onDisk['systemProxyReason'], seen.systemProxyReason);
          expect(seen.verified, isFalse, reason: 'the reason does not make it verified');
        }
      });
    }
  });

  // Windows acceptance of 7a67b7c, step 11: the tray's quit was clicked
  // again and again while a connect ran.
  group('acceptance 2: quitting again', () {
    for (final hostOn in [false, true]) {
      test('host ${hostOn ? 'on' : 'off'}: quitting again while the first quit waits for a connect '
          'releases once and records one exit', () async {
        final f = await _hosted(proxy: true, enable: hostOn);
        final s = f.state;
        final h = s.sessionHost;
        await s.setActive(f.ids['A']!);
        final gate = f.core.startGate = Completer<void>();
        final c = s.connect();
        await until(() => f.core.writes.isNotEmpty);
        final quits = [s.shutdown(), s.shutdown(), s.shutdown()];
        await pumpEventQueue();
        gate.complete();
        await Future.wait([c, ...quits]);
        expect(f.core.writes.map((w) => w.op), ['start:A', 'proxy:set', 'proxy:release', 'stop']);
        if (h != null) expect(h.handoffs.where((r) => r.to == 'exit'), hasLength(1));
      });

      test('host ${hostOn ? 'on' : 'off'}: the tray quit releases once even when the window and the tray '
          'calls fail', () async {
        final f = await _hosted(proxy: true, enable: hostOn);
        final s = f.state;
        final h = s.sessionHost;
        await s.setActive(f.ids['A']!);
        final gate = f.core.startGate = Completer<void>();
        final c = s.connect();
        await until(() => f.core.writes.isNotEmpty);
        final chrome = _FailingChrome();
        final shell = DesktopShell(s, chrome: chrome);
        final quits = [shell.quit(), shell.quit(), shell.quit()];
        await pumpEventQueue();
        expect(chrome.calls, ['hideWindow', 'trayToolTip', 'trayMenu'], reason: 'each tried, none waits for the connect');
        gate.complete();
        await Future.wait([c, ...quits]);
        expect(f.core.writes.map((w) => w.op), ['start:A', 'proxy:set', 'proxy:release', 'stop']);
        if (h != null) expect(h.handoffs.where((r) => r.to == 'exit'), hasLength(1));
        expect(chrome.calls, ['hideWindow', 'trayToolTip', 'trayMenu', 'destroyTray', 'destroyWindow']);
      });
    }
  });
}

/// Every native call of quitting fails.
class _FailingChrome implements QuitChrome {
  final calls = <String>[];

  Future<void> _fail(String call) async {
    calls.add(call);
    throw StateError('$call: no window');
  }

  @override
  Future<void> hideWindow() => _fail('hideWindow');
  @override
  Future<void> trayToolTip() => _fail('trayToolTip');
  @override
  Future<void> trayMenu() => _fail('trayMenu');
  @override
  Future<void> destroyTray() => _fail('destroyTray');
  @override
  Future<void> destroyWindow() => _fail('destroyWindow');
}

class _StaleRestoreFails extends _AttributingCore {
  _StaleRestoreFails(super.mihomo);

  @override
  Future<SysProxyRelease> restoreStaleSystemProxy() async => throw StateError('the registry refused');
}

/// The scripted core, recording which writer made each OS change.
class _AttributingCore extends ScriptedCore {
  _AttributingCore(super.mihomo);

  final writes = <({String op, String? writer})>[];

  /// Every system proxy call, writes or not (a second window must make none).
  final calls = <String>[];

  /// Holds the next start until completed.
  Completer<void>? startGate;

  /// Holds the next stop until completed.
  Completer<void>? stopGate;

  /// The core exit is not confirmed (the process was not seen to end).
  bool unconfirmed = false;

  /// Holds the next system proxy release until completed.
  Completer<void>? releaseGate;

  /// Holds the next read of the OS system proxy until completed;
  /// [observing] completes when it is held.
  Completer<void>? observeGate;
  Completer<void> observing = Completer<void>();

  /// The core process ends by itself (not asked to).
  Future<void> crash() => super.stop();

  @override
  bool get exitUnconfirmed => unconfirmed;
  var _inFlight = 0;
  var maxConcurrent = 0;

  Future<T> _w<T>(String op, Future<T> Function() body) async {
    writes.add((op: op, writer: Zone.current[sessionWriterKey] as String?));
    _inFlight++;
    if (_inFlight > maxConcurrent) maxConcurrent = _inFlight;
    try {
      // A real write takes time: overlapping writes would show here.
      await Future<void>.delayed(const Duration(milliseconds: 2));
      return await body();
    } finally {
      _inFlight--;
    }
  }

  @override
  Future<bool> start(StartRequest req) => _w('start:${tagOf(req.configYaml)}', () async {
    final g = startGate;
    startGate = null;
    if (g != null) await g.future;
    return super.start(req);
  });
  @override
  Future<String?> reload(String configYaml) => _w('reload:${tagOf(configYaml)}', () => super.reload(configYaml));
  @override
  Future<void> stop() => isRunning
      ? _w('stop', () async {
          final g = stopGate;
          stopGate = null;
          if (g != null) await g.future;
          return super.stop();
        })
      : super.stop();
  @override
  Future<void> setSystemProxy(bool enabled, {int port = 7890}) {
    calls.add('set');
    return _w('proxy:set', () => super.setSystemProxy(enabled, port: port));
  }

  @override
  Future<SysProxyRelease> releaseSystemProxy() {
    calls.add('release');
    return receipt
        ? _w('proxy:release', () async {
            final g = releaseGate;
            releaseGate = null;
            if (g != null) await g.future;
            return super.releaseSystemProxy();
          })
        : super.releaseSystemProxy();
  }

  @override
  Future<SysProxyObservation?> observeSystemProxy() async {
    if (observeGate case final g?) {
      observeGate = null;
      if (!observing.isCompleted) observing.complete();
      await g.future;
    }
    return super.observeSystemProxy();
  }

  @override
  Future<SysProxyRelease> restoreStaleSystemProxy() {
    calls.add('restoreStale');
    return super.restoreStaleSystemProxy();
  }

  @override
  Future<SysProxyRelease> repairSystemProxy({required bool restoreOriginal}) {
    calls.add('repair');
    return super.repairSystemProxy(restoreOriginal: restoreOriginal);
  }
}

class _Hosted {
  _Hosted(this.f);
  final M1Fixture f;
  AppState get state => f.state;
  _AttributingCore get core => f.core as _AttributingCore;
  Map<String, int> get ids => f.ids;
}

/// The M1 fixture with profiles A and B, the host on (unless [enable] is
/// false), and the system proxy switch as [proxy].
Future<_Hosted> _hosted({bool proxy = false, bool enable = true}) async {
  final f = await openM1(
    prefs: {'desktop.sysProxy': proxy},
    makeCore: (m) => _AttributingCore(m)..proxySupported = proxy,
    sessionHostSupported: true,
  );
  await f.state.disableSessionHost(); // the suite may run with it on already
  if (enable) expect(await f.state.enableSessionHost(), isTrue);
  return _Hosted(f);
}
