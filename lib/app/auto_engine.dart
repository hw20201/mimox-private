import '../data/db.dart';
import '../data/profile_repo.dart';
import '../l10n/l10n.dart';
import 'runtime_facts.dart' show RecoveryResult;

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
///
/// [reapply] is true when the new deployment runs, false when it failed and
/// the one that ran before still runs ([reapplyResult]); it throws when what
/// runs is unknown. The stored engines always end up matching what runs, or,
/// when that is unknown, the user's choice ([engineAuto]) with every failure
/// reported ([AutoEngineRollbackError]).
Future<Map<String, int>> tryOnXray(
  Map<String, Node> cands, {
  required Future<void> Function(int id, String engine) setEngine,
  required Future<bool> Function() reapply,
  required Future<int?> Function(String name) delay,
}) async {
  if (cands.isEmpty) return const {};
  final switched = <Node>[];
  // Whether the running core has [switched] on Xray (the trial deployment).
  var trialRuns = false;
  try {
    for (final n in cands.values) {
      await setEngine(n.id, engineAutoXray);
      switched.add(n);
    }
    if (!await reapply()) {
      // The core still runs them on mihomo.
      for (final n in switched) {
        await setEngine(n.id, engineAuto);
      }
      return const {};
    }
    trialRuns = true;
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
    if (reverted.isNotEmpty && !await reapply()) {
      // The trial deployment still runs: the stored engines say so.
      for (final n in reverted) {
        await setEngine(n.id, engineAutoXray);
      }
    }
    return ok;
  } catch (e, st) {
    // Back to the auto engine and the core on that; if that cannot be
    // applied either, the stored engines follow what still runs. Whatever
    // fails here is reported with the first failure, never dropped.
    final rollback = <Object>[];
    Future<void> store(String engine) async {
      for (final n in switched) {
        try {
          await setEngine(n.id, engine);
        } catch (r) {
          rollback.add(r);
        }
      }
    }

    await store(engineAuto);
    try {
      if (!await reapply()) {
        rollback.add(StateError(tr('改回自动后重新应用没有成功')));
        if (trialRuns) await store(engineAutoXray);
      }
    } catch (r) {
      rollback.add(r);
    }
    if (rollback.isEmpty) rethrow;
    Error.throwWithStackTrace(AutoEngineRollbackError(e, rollback), st);
  }
}

/// [tryOnXray]'s `reapply` result for a re-apply that returned [ok] and left
/// [recovery]: true applied; false failed and the deployment that ran
/// before still runs (the core was not touched, or it was put back). Throws
/// [AutoEngineUnknownState] when it could not be put back.
bool reapplyResult(bool ok, RecoveryResult? recovery, String? error) {
  if (ok) return true;
  if (recovery != null && !recovery.restored) throw AutoEngineUnknownState(error, recovery.error);
  return false;
}

/// A re-apply failed and what the core runs now cannot be confirmed.
class AutoEngineUnknownState implements Exception {
  AutoEngineUnknownState(this.error, this.recoveryError);
  final String? error;
  final String? recoveryError;

  @override
  String toString() => tr('内核现在运行的配置无法确认：{0}；恢复原来的配置失败：{1}', [error ?? '', recoveryError ?? '']);
}

/// [tryOnXray] failed, and so did putting the nodes back (M2-ENG-01).
class AutoEngineRollbackError implements Exception {
  AutoEngineRollbackError(this.cause, this.rollback);
  final Object cause;
  final List<Object> rollback;

  @override
  String toString() => tr('自动换内核没有完成：{0}；改回时也出错：{1}', [cause, rollback.join('；')]);
}
