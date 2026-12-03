import '../data/db.dart';
import '../data/profile_repo.dart';
import '../domain/engine_policy.dart';
import '../l10n/l10n.dart';
import 'runtime_facts.dart' show Deployment, RecoveryResult;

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
  NodeCapability Function(Node) capability = capabilityOf,
}) {
  if (xrayPluginMissing) return const {};
  final t = now ?? DateTime.now();
  final out = <String, Node>{};
  final seen = <String>{};
  for (final name in failed) {
    if (!seen.add(name)) continue;
    final n = nodeByName[name];
    if (n == null || n.engine != engineAuto) continue;
    if (t.difference(triedAt[n.id] ?? DateTime(2000)) <= retryAfter) continue;
    if (canRetryOnXray(capability(n))) out[name] = n;
  }
  return out;
}

/// True when at least one node in [failed] is eligible for [xrayRetryCandidates],
/// stopping on the first match so callers avoid decoding the rest before
/// waiting for a write turn.
bool hasXrayRetryCandidate(
  Iterable<String> failed,
  Map<String, Node> nodeByName,
  Map<int, DateTime> triedAt, {
  DateTime? now,
  Duration retryAfter = const Duration(minutes: 30),
  bool xrayPluginMissing = false,
  NodeCapability Function(Node) capability = capabilityOf,
}) {
  if (xrayPluginMissing) return false;
  final t = now ?? DateTime.now();
  final seen = <String>{};
  for (final name in failed) {
    if (!seen.add(name)) continue;
    final n = nodeByName[name];
    if (n == null || n.engine != engineAuto) continue;
    if (t.difference(triedAt[n.id] ?? DateTime(2000)) <= retryAfter) continue;
    if (canRetryOnXray(capability(n))) return true;
  }
  return false;
}

/// What a [tryOnXray] trial found, by node name: the delays of the nodes
/// it left on Xray, of the ones its deployment ran on mihomo after all (the
/// plugin found missing, an override that replaced the plugin's proxy),
/// the nodes no confirmed deployment says anything about ([unknown]), and
/// the nodes whose trial measurement no longer matches the final confirmed
/// deployment or backend ([stale]).
typedef XrayTrial = ({
  Map<String, int> onXray,
  Map<String, int> onMihomo,
  Set<String> unknown,
  Set<String> stale,
});

/// Moves [cands] to Xray ([engineAutoXray]), re-applies, tests them again,
/// and moves the ones Xray does not reach back to [engineAuto] (one more
/// re-apply only if any went back).
///
/// [reapply] answers null when the new deployment runs, why not when it
/// failed and the one that ran before still runs ([reapplyResult]); it
/// throws when what runs is unknown, and may throw after the new deployment
/// was committed (attaching to it failed). So what runs is read from
/// [serving], the applier's committed deployment (null: unknown), not from
/// how [reapply] ended, and which nodes run on Xray from that deployment's
/// own record ([Deployment.xrayNodeIds], after the overrides), not from
/// what was asked: a node the trial deployment ran on mihomo was never
/// moved, stays [engineAuto] and is no Xray result. What stays on Xray is
/// decided by the last deployment confirmed after the tests (the trial, or
/// the re-apply that moved others back); with none confirmed, nothing is
/// claimed and the nodes are [XrayTrial.unknown]. The stored engines always end up matching what
/// runs, or, when that is unknown, the user's choice ([engineAuto]) with
/// every failure reported ([AutoEngineRollbackError],
/// [AutoEngineUnknownState]).
Future<XrayTrial> tryOnXray(
  Map<String, Node> cands, {
  required Future<void> Function(int id, String engine) setEngine,
  required Future<String?> Function() reapply,
  required Deployment? Function() serving,
  required Future<int?> Function(String name) delay,
}) async {
  const none = (
    onXray: <String, int>{},
    onMihomo: <String, int>{},
    unknown: <String>{},
    stale: <String>{},
  );
  if (cands.isEmpty) return none;
  final switched = <Node>[];
  // The deployments made here, by applied_configs row: one counts once the
  // applier serves it, whatever failed after. A restored deployment keeps
  // its row.
  final before = serving()?.rowId;
  final madeHere = <int>{};
  var deployed = false;
  Future<String?> deploy() async {
    deployed = true;
    try {
      return await reapply();
    } finally {
      final row = serving()?.rowId;
      if (row != null && row != before) madeHere.add(row);
    }
  }

  try {
    for (final n in cands.values) {
      // Counted before the write: one that threw may still have landed.
      switched.add(n);
      await setEngine(n.id, engineAutoXray);
    }
    if (await deploy() != null) {
      // The core still runs them on mihomo.
      for (final n in switched) {
        await setEngine(n.id, engineAuto);
      }
      return none;
    }
    final trial = serving();
    final names = cands.keys.toList();
    final results = await Future.wait([for (final name in names) delay(name)]);
    final onXray = <String, int>{}, onMihomo = <String, int>{};
    final kept = <String, int>{}, mihomoTried = <String, int>{};
    final unknown = <String>{}, stale = <String>{};
    final reverted = <(String, Node)>[];
    for (final (i, name) in names.indexed) {
      final d = results[i];
      final node = cands[name]!;
      final reached = d != null && d > 0;
      if (trial == null) {
        // What the test ran on is unknown: the user's choice, nothing claimed.
        await setEngine(node.id, engineAuto);
        unknown.add(name);
      } else if (!trial.xrayNodeIds.contains(node.id)) {
        // Not on Xray in what runs: nothing moved, nothing to re-apply.
        await setEngine(node.id, engineAuto);
        if (reached) mihomoTried[name] = d;
      } else if (reached) {
        kept[name] = d;
      } else {
        await setEngine(node.id, engineAuto);
        reverted.add((name, node));
      }
    }
    if (reverted.isNotEmpty && await deploy() != null) {
      // The trial deployment still runs: the stored engines say so.
      for (final (_, n) in reverted) {
        await setEngine(n.id, engineAutoXray);
      }
    }
    // Read again after the tests and the re-apply: the last deployment
    // confirmed decides. When a follow-up deploy changed the deployment row,
    // kept Xray nodes keep engineAutoXray (their effective engine) and are
    // retested on `last` (discarding the old row's sample if the retest fails
    // or the deployment changes again).
    final last = serving();
    bool sameNodeConfig(Deployment a, Deployment b, int id) =>
        a.configKeyByNodeId[id] == b.configKeyByNodeId[id];
    final retestXray = <String>[];
    for (final MapEntry(key: name, value: d) in kept.entries) {
      final node = cands[name]!;
      if (last != null && last.xrayNodeIds.contains(node.id)) {
        if (last.rowId == trial!.rowId && sameNodeConfig(trial, last, node.id)) {
          onXray[name] = d;
        } else {
          retestXray.add(name);
        }
      } else {
        await setEngine(node.id, engineAuto);
        if (last == null) {
          unknown.add(name);
        } else {
          stale.add(name);
        }
      }
    }
    if (retestXray.isNotEmpty) {
      final fresh = await Future.wait([for (final name in retestXray) delay(name)]);
      final after = serving();
      for (final (i, name) in retestXray.indexed) {
        final node = cands[name]!;
        final d = fresh[i];
        if (after == null) {
          await setEngine(node.id, engineAuto);
          unknown.add(name);
        } else if (!after.xrayNodeIds.contains(node.id)) {
          await setEngine(node.id, engineAuto);
          stale.add(name);
        } else if (after.rowId == last!.rowId &&
            sameNodeConfig(last, after, node.id) &&
            d != null &&
            d > 0) {
          onXray[name] = d;
        } else {
          // Discard the old row's Xray sample without reverting the effective
          // engineAutoXray choice because `after` still runs the node on Xray.
          stale.add(name);
        }
      }
    }
    for (final MapEntry(key: name, value: d) in mihomoTried.entries) {
      final node = cands[name]!;
      if (last == null) {
        unknown.add(name);
      } else if (last.rowId == trial!.rowId &&
          !last.xrayNodeIds.contains(node.id) &&
          sameNodeConfig(trial, last, node.id)) {
        onMihomo[name] = d;
      } else {
        stale.add(name);
      }
    }
    if (last == null) {
      for (final (name, _) in reverted) {
        unknown.add(name);
      }
    }
    return (onXray: onXray, onMihomo: onMihomo, unknown: unknown, stale: stale);
  } catch (e, st) {
    // Back to the auto engine, and the core on that only when a deploy here
    // may have changed what runs (the one from before is not known to
    // serve). Then the stored engines follow the deployment that serves:
    // one made here keeps on Xray what it runs there; any other, or an
    // unknown one, has them on auto. Whatever fails here is reported with
    // the first failure, never dropped.
    final rollback = <Object>[];
    Future<void> store(Node n, String engine) async {
      try {
        await setEngine(n.id, engine);
      } catch (r) {
        rollback.add(r);
      }
    }

    for (final n in switched) {
      await store(n, engineAuto);
    }
    if (deployed && (before == null || serving()?.rowId != before)) {
      try {
        if (await deploy() case final failure?) {
          rollback.add(StateError(tr('改回自动后重新应用没有成功：{0}', [failure])));
        }
      } catch (r) {
        rollback.add(r);
      }
    }
    final now = serving();
    final onXray = now != null && madeHere.contains(now.rowId) ? now.xrayNodeIds : const <int>{};
    for (final n in switched) {
      if (onXray.contains(n.id)) await store(n, engineAutoXray);
    }
    if (rollback.isEmpty) rethrow;
    Error.throwWithStackTrace(AutoEngineRollbackError(e, rollback), st);
  }
}

/// [tryOnXray]'s `reapply` result for a re-apply that returned [ok] with
/// [error] and left [recovery]: null applied; the error when it failed and
/// the deployment that ran before still runs (the core was not touched, or
/// it was put back). Throws [AutoEngineUnknownState] when it could not be
/// put back.
String? reapplyResult(bool ok, RecoveryResult? recovery, String? error) {
  if (ok) return null;
  if (recovery != null && !recovery.restored) throw AutoEngineUnknownState(error, recovery.error);
  return error ?? tr('重新应用没有成功');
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
