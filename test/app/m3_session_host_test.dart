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

Future<SessionHost> _open(Directory d, SessionExecutor e, {DateTime Function()? clock, Duration? retention}) async {
  final h = await SessionHost.open(d, e, clock: clock, retention: retention ?? const Duration(minutes: 10));
  addTearDown(h.close);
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
      final h = await SessionHost.open(d, e);
      final r = _accepted(await h.submit(_env(h, 'r1', 'connect')));
      final j = _journal(d);
      expect(j['generation'], 1);
      expect((j['receipts'] as List).single, containsPair('requestId', 'r1'));
      expect(r.status, ReceiptStatus.accepted);
      gate.complete();
      await h.settled(r);
      await h.handBack();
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
      final h1 = await SessionHost.open(d, e1);
      final env = _env(h1, 'r1', 'switch', payload: {'profileId': 2});
      final running = h1.changes.firstWhere((e) => e.kind == 'running');
      final r = _accepted(await h1.submit(env));
      await running;
      expect(e1.runs, ['switch2'], reason: 'it started');
      await h1.abandon(); // the process is killed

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
      final h1 = await SessionHost.open(d, _Exec());
      await h1.settled(_accepted(await h1.submit(_env(h1, 'r1', 'connect'))));
      final oldCursor = h1.inspect().cursor;
      await h1.handBack();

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
      expect(ev.events.map((e) => e.kind), ['accepted', 'running', 'settled']);
      expect(ev.events.every((e) => e.instanceId == h2.instanceId), isTrue);

      // Many events later the old position is gone from the buffer.
      for (var i = 0; i < 100; i++) {
        await h2.settled(_accepted(await h2.submit(_env(h2, 'x$i', 'connect'))));
      }
      expect(h2.watch(snap.cursor), isA<SnapshotRequired>());
      expect(h2.watch(h2.inspect().cursor), isA<HostEvents>().having((e) => e.events, 'events', isEmpty));
    });

    test('a second owner of the same data directory gets AlreadyOwned until the first gives it back', () async {
      final d = await _dir();
      final h1 = await SessionHost.open(d, _Exec());
      await expectLater(SessionHost.open(d, _Exec()), throwsA(isA<AlreadyOwned>()));
      await h1.handBack();
      final h2 = await _open(d, _Exec());
      expect(h2.accepting, isTrue);
    });

    test('a journal of another format is not taken over and not overwritten', () async {
      final d = await _dir();
      await Directory('${d.path}/session').create();
      final f = File('${d.path}/session/host.json')..writeAsStringSync('{"format":2,"generation":9}');
      await expectLater(SessionHost.open(d, _Exec()), throwsA(isA<HostJournalError>()));
      expect(f.readAsStringSync(), '{"format":2,"generation":9}');
      // The lock was given back.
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
}

/// The scripted core, recording which writer made each OS change.
class _AttributingCore extends ScriptedCore {
  _AttributingCore(super.mihomo);

  final writes = <({String op, String? writer})>[];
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
  Future<bool> start(StartRequest req) => _w('start:${tagOf(req.configYaml)}', () => super.start(req));
  @override
  Future<String?> reload(String configYaml) => _w('reload:${tagOf(configYaml)}', () => super.reload(configYaml));
  @override
  Future<void> stop() => isRunning ? _w('stop', super.stop) : super.stop();
  @override
  Future<void> setSystemProxy(bool enabled, {int port = 7890}) =>
      _w('proxy:set', () => super.setSystemProxy(enabled, port: port));
  @override
  Future<SysProxyRelease> releaseSystemProxy() =>
      receipt ? _w('proxy:release', super.releaseSystemProxy) : super.releaseSystemProxy();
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
  );
  f.state.sessionHostSupportedOverride = true;
  await f.state.disableSessionHost(); // the suite may run with it on already
  if (enable) expect(await f.state.enableSessionHost(), isTrue);
  return _Hosted(f);
}
