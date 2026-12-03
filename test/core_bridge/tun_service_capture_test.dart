// M4-WIN-01: how the session host's read of the service's capture is
// classified, and that it is bounded. `mimox-core svc` is a fake process;
// nothing talks to a real service.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/tun_service.dart';

/// A `mimox-core svc` that prints [out] and exits with [code], or never
/// exits by itself when [code] is null ([endsOnKill]: until it is killed).
class _Proc implements Process {
  _Proc(String out, int? code, {this.endsOnKill = true}) {
    _out.add(utf8.encode(out));
    if (code != null) _end(code);
  }

  final bool endsOnKill;
  final _out = StreamController<List<int>>();
  final _exit = Completer<int>();
  var killed = 0;
  var reaped = false;

  void _end(int code) {
    if (_exit.isCompleted) return;
    _out.close();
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
    if (endsOnKill) _end(1);
    return true;
  }

  @override
  IOSink get stdin => throw UnimplementedError();
  @override
  int get pid => 1;
}

Future<String> _read(_Proc p, {Duration budget = const Duration(seconds: 5)}) =>
    TunService(startProcess: (exe, args) async => p).captureState(budget: budget);

void main() {
  for (final (name, out, code, want) in [
    ('nothing captured', '{"ok":true,"running":false,"version":5}', 0, 'off'),
    ('TUN', '{"ok":true,"running":true,"version":5}', 0, 'tun'),
    ('process proxy', '{"ok":true,"running":false,"proxify":true,"version":5}', 0, 'proxify'),
    ('the service reports an error but still its state', '{"ok":false,"running":true,"error":"x"}', 0, 'tun'),
    ('the pipe does not exist', '{"ok":false,"error":"service not running","absent":true}', 3, 'off'),
    (
      'the pipe refused (access denied)',
      '{"ok":false,"error":"open \\\\\\\\.\\\\pipe\\\\x: Access is denied."}',
      3,
      'unknown',
    ),
    ('an older core: unreachable without saying why', '{"ok":false,"error":"service not running"}', 3, 'unknown'),
    ('the command failed', 'ERROR access is denied', 1, 'unknown'),
    ('not JSON', 'garbage', 0, 'unknown'),
    ('not a status', '{"ok":true}', 0, 'unknown'),
    ('a status of the wrong type', '{"ok":true,"running":"yes"}', 0, 'unknown'),
  ]) {
    test('$name: $want', () async {
      expect(await _read(_Proc('$out\n', code)), want);
    });
  }

  test('mimox-core cannot be started: unknown', () async {
    final s = TunService(
      startProcess: (exe, args) async => throw const ProcessException('mimox-core', [], 'not found'),
    );
    expect(await s.captureState(), 'unknown');
  });

  test('no answer within the budget: the process is killed and reaped, unknown', () async {
    final p = _Proc('', null);
    expect(await _read(p, budget: const Duration(milliseconds: 50)), 'unknown');
    expect(p.killed, 1);
    expect(p.reaped, isTrue);
  });

  test('a process that does not end even when killed is not waited for forever', () async {
    final p = _Proc('', null, endsOnKill: false);
    final sw = Stopwatch()..start();
    expect(await _read(p, budget: const Duration(milliseconds: 50)), 'unknown');
    expect(p.killed, 1);
    expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
  });
}
