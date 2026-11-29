import '../data/db.dart';
import '../data/profile_repo.dart';

/// F-PRX-12 auto engine: of the nodes that just failed a test, the ones
/// worth retrying on the Xray plugin — on the auto engine, currently run by
/// mihomo, with an Xray outbound, and not tried within [retryAfter].
Map<String, Node> xrayRetryCandidates(
  Iterable<String> failed,
  Map<String, Node> nodeByName,
  Map<int, DateTime> triedAt, {
  DateTime? now,
  Duration retryAfter = const Duration(minutes: 30),
}) {
  final t = now ?? DateTime.now();
  return {
    for (final name in failed)
      if (nodeByName[name] case final n?)
        if (n.engine == engineAuto && n.xrayOutbound != null && !runsOnXray(n) &&
            t.difference(triedAt[n.id] ?? DateTime(2000)) > retryAfter)
          name: n,
  };
}

/// Moves [cands] to Xray ([engineAutoXray]), re-applies, tests them again,
/// and moves the ones Xray does not reach back to [engineAuto] (one more
/// re-apply only if any went back). Returns the delays of the nodes that
/// stay on Xray, by name.
Future<Map<String, int>> tryOnXray(
  Map<String, Node> cands, {
  required Future<void> Function(int id, String engine) setEngine,
  required Future<bool> Function() reapply,
  required Future<int?> Function(String name) delay,
}) async {
  if (cands.isEmpty) return const {};
  final switched = <Node>[];
  try {
    for (final n in cands.values) {
      await setEngine(n.id, engineAutoXray);
      switched.add(n);
    }
    if (!await reapply()) {
      for (final n in switched) {
        await setEngine(n.id, engineAuto);
      }
      return const {};
    }
    final names = cands.keys.toList();
    final results = await Future.wait([for (final name in names) delay(name)]);
    final ok = <String, int>{};
    var back = false;
    for (final (i, name) in names.indexed) {
      final d = results[i];
      if (d != null && d > 0) {
        ok[name] = d;
      } else {
        await setEngine(cands[name]!.id, engineAuto);
        back = true;
      }
    }
    if (back) await reapply();
    return ok;
  } catch (_) {
    for (final n in switched) {
      try {
        await setEngine(n.id, engineAuto);
      } catch (_) {}
    }
    try {
      await reapply();
    } catch (_) {}
    rethrow;
  }
}
