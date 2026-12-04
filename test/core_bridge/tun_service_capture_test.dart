// M4-WIN-01: the session host's read of the service's capture. The decoding
// boundary keeps what each state was decided on; starting `mimox-core svc`,
// its exit, reading its output and reaping it share one budget. The process
// is a fake; nothing talks to a real service.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/tun_service.dart';

/// A `mimox-core svc` that prints [out] and exits with [code] after
/// [exitAfter], or never by itself when [code] is null ([endsOnKill]: not
/// even when killed). [closeOut] false keeps its output open after exit (a
/// child holding it).
class _Proc implements Process {
  _Proc(String out, int? code, {Duration exitAfter = Duration.zero, this.endsOnKill = true, bool closeOut = true}) {
    _out.add(utf8.encode(out));
    if (code != null) Timer(exitAfter, () => _end(code, closeOut: closeOut));
  }

  final bool endsOnKill;
  final _out = StreamController<List<int>>();
  final _exit = Completer<int>();
  var killed = 0;
  var reaped = false;

  void _end(int code, {bool closeOut = true}) {
    if (_exit.isCompleted) return;
    if (closeOut) _out.close();
    _exit.complete(code);
  }

  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode => _exit.future.then((c) {
    reaped = true;
    return c;
  });
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed++;
    if (endsOnKill) {
      if (!_out.isClosed) _out.close();
      _end(1);
    }
    return true;
  }

  @override
  IOSink get stdin => throw UnimplementedError();
  @override
  int get pid => 1;
}

TunService _svc(_Proc p, {Duration startAfter = Duration.zero}) =>
    TunService(startProcess: (exe, args) => Future.delayed(startAfter, () => p));

const _short = Duration(milliseconds: 100);

void main() {
  group('the decoding boundary', () {
    for (final (name, code, out, state, evidence) in [
      (
        'nothing captured',
        0,
        '{"ok":true,"running":false,"version":5}',
        'off',
        'status: running=false proxify=false version=5',
      ),
      ('TUN', 0, '{"ok":true,"running":true,"version":5}', 'tun', 'status: running=true proxify=false version=5'),
      (
        'process proxy',
        0,
        '{"ok":true,"running":false,"proxify":true,"version":5}',
        'proxify',
        'status: running=false proxify=true version=5',
      ),
      (
        'an error with the state',
        0,
        '{"ok":false,"running":true,"error":"x"}',
        'tun',
        'status: running=true proxify=false version=null',
      ),
      (
        'the pipe does not exist',
        3,
        '{"ok":false,"error":"service not running","absent":true}',
        'off',
        'exit 3: the service pipe does not exist',
      ),
      (
        'the pipe refused',
        3,
        '{"ok":false,"error":"open pipe: Access is denied."}',
        'unknown',
        'exit 3: open pipe: Access is denied.',
      ),
      ('an older core', 3, '{"ok":false,"error":"service not running"}', 'unknown', 'exit 3: service not running'),
      ('the command failed', 1, 'ERROR access is denied', 'unknown', 'exit 1, not a reply: ERROR access is denied'),
      ('not JSON', 0, 'garbage', 'unknown', 'exit 0, not a reply: garbage'),
      ('not a status', 0, '{"ok":true}', 'unknown', 'exit 0, not a status: {"ok":true}'),
      (
        'a status of the wrong type',
        0,
        '{"ok":true,"running":"yes"}',
        'unknown',
        'exit 0, not a status: {"ok":true,"running":"yes"}',
      ),
      (
        'the last line counts',
        0,
        'warming up\n{"ok":true,"running":true}\n',
        'tun',
        'status: running=true proxify=false version=null',
      ),
    ]) {
      test('$name: $state', () {
        final r = TunService.decodeCapture(code, out);
        expect(r.state, state);
        expect(r.evidence, evidence);
      });
    }

    test('a long reply is cut in the evidence', () {
      final r = TunService.decodeCapture(0, 'x' * 1000);
      expect(r.state, 'unknown');
      expect(r.evidence.length, 160);
    });
  });

  // The replies of core/svc/testdata/status_replies.json as `mimox-core svc`
  // prints them: CallRaw passes them through the pipe unchanged
  // (core/svc/reply_test.go), so a field the service left out reaches the
  // read-back missing and it says unknown, never off.
  group('service replies through the pipe, as printed', () {
    final cases = jsonDecode(File('core/svc/testdata/status_replies.json').readAsStringSync()) as List;
    for (final c in cases.cast<Map<String, Object?>>()) {
      test('${c['name']}: ${c['capture']}', () async {
        final r = await _svc(_Proc('${c['reply']}\n', 0)).captureState(budget: const Duration(seconds: 5));
        expect(r.state, c['capture']);
        if (r.state == 'unknown') expect(r.evidence, startsWith('exit 0, not a'));
      });
    }
  });

  group('one budget for start, exit, output and reaping', () {
    test('an answer within the budget', () async {
      final p = _Proc('{"ok":true,"running":true,"version":5}\n', 0);
      final r = await _svc(p).captureState(budget: const Duration(seconds: 5));
      expect(r.state, 'tun');
      expect(p.killed, 0);
    });

    test('mimox-core cannot be started: unknown, with the reason', () async {
      final s = TunService(
        startProcess: (exe, args) async => throw const ProcessException('mimox-core', [], 'not found'),
      );
      final r = await s.captureState(budget: _short);
      expect(r.state, 'unknown');
      expect(r.evidence, contains('not started'));
    });

    test('a start slower than the budget: unknown, and the late process is killed', () async {
      final p = _Proc('', null);
      final r = await _svc(p, startAfter: const Duration(milliseconds: 150)).captureState(budget: _short);
      expect(r.state, 'unknown');
      expect(r.evidence, contains('not started within'));
      await until(() => p.reaped);
      expect(p.killed, 1);
      expect(p.reaped, isTrue);
    });

    test('start and exit each within the budget but not together: killed, reaped, unknown', () async {
      late _Proc p;
      final s = TunService(
        startProcess: (exe, args) => Future.delayed(
          const Duration(milliseconds: 500),
          () => p = _Proc('{"ok":true,"running":true}\n', 0, exitAfter: const Duration(milliseconds: 500)),
        ),
      );
      final r = await s.captureState(budget: const Duration(seconds: 1));
      expect(r.state, 'unknown');
      expect(r.evidence, startsWith('no answer within 1000 ms'));
      expect(p.killed, 1);
      expect(p.reaped, isTrue);
    });

    test('no exit within the budget: killed and reaped within it', () async {
      final p = _Proc('', null);
      final clock = Stopwatch()..start();
      final r = await _svc(p).captureState(budget: _short);
      expect(r.state, 'unknown');
      expect(r.evidence, 'no answer within 100 ms');
      expect(p.killed, 1);
      expect(p.reaped, isTrue);
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
    });

    test('exited but its output held open: killed, unknown', () async {
      final p = _Proc('{"ok":true,"running":true}\n', 0, closeOut: false);
      final r = await _svc(p).captureState(budget: _short);
      expect(r.state, 'unknown');
      expect(p.killed, 1);
    });

    test('a process that does not end even when killed: the read still ends with the budget', () async {
      final p = _Proc('', null, endsOnKill: false);
      final clock = Stopwatch()..start();
      final r = await _svc(p).captureState(budget: _short);
      expect(r.state, 'unknown');
      expect(r.evidence, 'no answer within 100 ms; not reaped');
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
    });
  });

  group('capture writes with a budget (M4-WIN-02)', () {
    test('answered in time: the reply, as without a budget', () async {
      final p = _Proc('{"ok":true,"running":false,"version":"7"}\n', 0);
      final t = await _svc(p).stop(budget: _short);
      expect(t.running, isFalse);
      expect(p.killed, 0);
    });

    test('not answered in time: the call is killed and throws; whether the service acted is not known', () async {
      final p = _Proc('', null);
      await expectLater(_svc(p).stop(budget: _short), throwsA(isA<TimeoutException>()));
      expect(p.killed, 1);
      expect(p.reaped, isTrue);
    });

    test('one deadline for the whole call: a slow start and a slow exit together run out', () async {
      final p = _Proc('{"ok":true}', 0, exitAfter: const Duration(milliseconds: 120));
      final clock = Stopwatch()..start();
      await expectLater(
        _svc(p, startAfter: const Duration(milliseconds: 50)).stop(budget: _short),
        throwsA(isA<TimeoutException>()),
      );
      expect(clock.elapsed, lessThan(const Duration(milliseconds: 300)));
    });

    test('a process that starts after the deadline is killed and reaped when it does', () async {
      final p = _Proc('', null);
      await expectLater(
        _svc(p, startAfter: const Duration(milliseconds: 150)).stop(budget: _short),
        throwsA(isA<TimeoutException>().having((e) => e.message, 'message', 'not started within 100 ms')),
      );
      await until(() => p.reaped);
      expect(p.killed, 1);
      expect(p.reaped, isTrue);
    });

    const secret = 's3cr3t-pass';
    Future<Object?> startError(TunService svc) async {
      try {
        await svc.start(corePort: 1, user: 'mimox-u1', pass: secret, rules: const [], budget: _short);
      } catch (e) {
        return e;
      }
      return null;
    }

    test('a start that cannot run: the error names the command, not the credentials', () async {
      final svc = TunService(startProcess: (exe, args) async => throw ProcessException(exe, args, 'access denied', 5));
      final e = '${await startError(svc)}';
      expect(e, contains('mimox-core svc start: not started: access denied'));
      expect(e, isNot(contains(secret)));
      expect(e, isNot(contains('mimox-u1')));
    });

    test('a service error that echoes the request: the credentials are removed', () async {
      final p = _Proc('ERROR bad request user=mimox-u1 pass=$secret', 1);
      final e = '${await startError(_svc(p))}';
      expect(e, contains('bad request user=*** pass=***'));
      expect(e, isNot(contains(secret)));
    });
  });
}

Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 200 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
