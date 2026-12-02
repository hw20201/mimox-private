import '../data/db.dart';
import '../data/profile_repo.dart';

/// F-PRX-12 auto engine: of the nodes that just failed a test, the ones
/// worth retrying on the Xray plugin — on the auto engine, currently run by
/// mihomo, with an Xray outbound, and not tried within [retryAfter]. None
/// while the core reports the plugin missing ([xrayPluginMissing]): an
/// outbound alone does not make Xray able to run it (M2-ENG-01).
Map<String, Node> xrayRetryCandidates(
  Iterable<String> failed,
  Map<String, Node> nodeByName,
  Map<int, DateTime> triedAt, {
  DateTime? now,
  Duration retryAfter = const Duration(minutes: 30),
  bool xrayPluginMissing = false,
}) {
  if (xrayPluginMissing) return const {};
  final t = now ?? DateTime.now();
  return {
    for (final name in failed)
      if (nodeByName[name] case final n?)
        if (n.engine == engineAuto && canRunOnXray(n) && !runsOnXray(n) &&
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
    final reverted = <Node>[];
    for (final (i, name) in names.indexed) {
      final d = results[i];
      if (d != null && d > 0) {
        ok[name] = d;
      } else {
        final node = cands[name]!;
        await setEngine(node.id, engineAuto);
        reverted.add(node);
      }
    }
    if (reverted.isNotEmpty) {
      // If rollback reload fails, the core is still running those nodes on Xray;
      // keep DB state consistent with the live core instead of diverging.
      if (!await reapply()) {
        for (final n in reverted) {
          await setEngine(n.id, engineAutoXray);
        }
      }
    }
    return ok;
  } catch (e, st) {
    // Put the nodes back on the auto engine and the core on that; whatever
    // fails here is reported with the first failure, never dropped.
    final rollback = <Object>[];
    for (final n in switched) {
      try {
        await setEngine(n.id, engineAuto);
      } catch (r) {
        rollback.add(r);
      }
    }
    try {
      if (!await reapply()) rollback.add(StateError('re-apply after the rollback failed'));
    } catch (r) {
      rollback.add(r);
    }
    if (rollback.isEmpty) rethrow;
    Error.throwWithStackTrace(AutoEngineRollbackError(e, rollback), st);
  }
}

/// [tryOnXray] failed, and so did putting the nodes back (M2-ENG-01).
class AutoEngineRollbackError implements Exception {
  AutoEngineRollbackError(this.cause, this.rollback);
  final Object cause;
  final List<Object> rollback;

  @override
  String toString() => '$cause; rollback: ${rollback.join('; ')}';
}
