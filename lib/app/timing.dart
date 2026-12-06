import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Timing marks are diagnostics: off in a normal build, on with
/// `--dart-define=MIMOX_TIMING=true`. Nothing they record drives behavior.
const bool timingEnabled = bool.fromEnvironment('MIMOX_TIMING');

/// One correlated connect/stop trace.
///
/// Marks go to the platform log (logcat tag `flutter`) and stay in a bounded
/// in-memory buffer that the diagnostics export can include. Only phase names,
/// durations and small counters are recorded: never config text, node names,
/// subscription URLs or credentials.
class TimingTrace {
  TimingTrace(this.id, this.kind) : _clock = Stopwatch()..start();

  /// Empty when timing is off: the platform side skips a trace it cannot
  /// name, so a release build logs nothing.
  final String id;
  final String kind;
  final Stopwatch _clock;

  /// The marks of this trace, oldest first.
  final List<Map<String, Object?>> marks = [];

  int get elapsedMs => _clock.elapsedMilliseconds;

  void mark(String name, [Map<String, Object?>? data]) {
    if (!timingEnabled) return;
    final at = elapsedMs;
    marks.add({
      'name': name,
      'atMs': at,
      'wallMs': DateTime.now().millisecondsSinceEpoch,
      ...?data,
    });
    final extra = data == null || data.isEmpty
        ? ''
        : ' ${data.entries.map((e) => '${e.key}=${e.value}').join(' ')}';
    debugPrint('MimoXT $id $kind +${at}ms $name$extra');
  }

  Map<String, Object?> toJson() => {'id': id, 'kind': kind, 'marks': marks};
}

/// Keeps the recent traces for the diagnostics export.
///
/// Diagnostics only: the buffer is bounded and in memory, and clearing the
/// app clears it. A trace is never used to drive behavior.
class TimingLog {
  TimingLog({this.maxTraces = 16});

  final int maxTraces;
  final Queue<TimingTrace> _traces = Queue();
  int _seq = 0;

  TimingTrace begin(String kind) {
    final id = timingEnabled
        ? '$kind-${DateTime.now().millisecondsSinceEpoch}-${_seq++}'
        : '';
    final trace = TimingTrace(id, kind);
    if (!timingEnabled) return trace;
    _traces.addLast(trace);
    while (_traces.length > maxTraces) {
      _traces.removeFirst();
    }
    return trace;
  }

  /// The recent traces, oldest first; empty when timing is off.
  List<Map<String, Object?>> snapshot() =>
      timingEnabled ? [for (final t in _traces) t.toJson()] : const [];
}
