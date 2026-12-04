/// Read-only runtime facts (docs/architecture/runtime-contract.md §3,
/// slice M1-WIN-01). The current execution path keeps writing every
/// resource; this module only says what it can prove about them, and
/// "unknown" where it has no evidence.
///
/// Platform scope (M1): the core, the Windows system proxy and the Windows
/// device capture (MimoX service TUN / process proxy). Android's VpnService
/// (permission, foreground service, TUN fd, release) is not modelled yet:
/// on Android [RuntimeFacts.core] says only that the core process reports
/// running, never that the VPN carries traffic. Modelling the VPN belongs
/// to M4 (docs/architecture/implementation.md, R6).
library;

import '../core_bridge/core_controller.dart' show SysProxyObservation;
import '../domain/generator.dart' show NodeConfigKey;

/// `off | starting | on | stopping | unavailable | unknown` (runtime contract §3).
enum ResourceState { off, starting, on, stopping, unavailable, unknown }

/// Active / Degraded / Recovering / Idle (runtime contract §3).
enum SessionOutcome { active, degraded, recovering, idle }

/// A config this app loaded into the core and saw pass the health check:
/// the evidence a failed switch comes back to (runtime contract §4,
/// "前态与回收"). [yaml] is the exact text the core accepted, so a restore
/// never regenerates it or reads a different database row.
class Deployment {
  /// The maps are copied, unmodifiable: what the generator's result holds
  /// later does not change what this deployment runs.
  Deployment({
    required this.rowId,
    required this.profileId,
    required this.contentHash,
    required this.yaml,
    Map<int, String> nameByNodeId = const {},
    Map<int, NodeConfigKey> configKeyByNodeId = const {},
    Set<int> xrayNodeIds = const {},
    this.mixedPort,
  })  : nameByNodeId = Map.unmodifiable(nameByNodeId),
        configKeyByNodeId = Map.unmodifiable(configKeyByNodeId),
        xrayNodeIds = Set.unmodifiable(xrayNodeIds);

  /// `applied_configs.id` of the row recorded for this load.
  final int rowId;
  final int profileId;
  final String contentHash;
  final String yaml;

  /// Node id → generated proxy name in [yaml], to compare the stored
  /// choices (by node id) with what the core selects (by name).
  final Map<int, String> nameByNodeId;

  /// Node id → identity of the stored node its proxy in [yaml] was
  /// generated from (ProfileRepo nodeConfigKey), for the nodes whose proxy
  /// runs as generated (GenResult.configKeyByNodeId, after the overrides):
  /// what this deployment runs, whatever the rows say later. A node without
  /// a key is not trackable.
  final Map<int, NodeConfigKey> configKeyByNodeId;

  /// The nodes [yaml] runs on the Xray plugin, after the overrides
  /// (GenResult.xrayRunIds): the backend each node actually got, whatever
  /// its stored engine asked for or the generator placed.
  final Set<int> xrayNodeIds;

  /// The node [name] stands for in [yaml]; null for a group or a built-in.
  int? nodeIdOf(String name) {
    for (final e in nameByNodeId.entries) {
      if (e.value == name) return e.key;
    }
    return null;
  }

  /// The app's proxy port this deployment listens on and was checked on
  /// (desktop; null on Android, which serves through the VPN). A restore of
  /// it is checked there, whatever the settings say now.
  final int? mixedPort;

  @override
  String toString() => 'Deployment(row $rowId, profile $profileId)';
}

/// What the running core selected, read from its controller right before a
/// switch touched it: the user's latest choices, which may be newer than
/// the `x-mimox-select` written into [Deployment.yaml].
class LiveSelections {
  const LiveSelections({required this.now, required this.fixed});

  /// Select groups: group → selected member.
  final Map<String, String> now;

  /// url-test / fallback groups: group → pinned member, or null (automatic).
  final Map<String, String?> fixed;
}

/// The core's selections as captured before a switch. Three different
/// facts, never folded into a nullable: there was nothing to capture, the
/// capture succeeded (possibly with no groups at all), or a serving
/// deployment existed but its selections could not be read.
sealed class LiveCapture {
  const LiveCapture();
}

/// No deployment was proven to be serving: no previous state to capture.
class LiveNotApplicable extends LiveCapture {
  const LiveNotApplicable();
}

class LiveCaptured extends LiveCapture {
  const LiveCaptured(this.selections);
  final LiveSelections selections;
}

/// A deployment was serving but its selections could not be read.
class LiveUnavailable extends LiveCapture {
  const LiveUnavailable(this.reason);
  final String reason;
}

/// Steps of one deployment attempt, recorded as they happen so a caller
/// can tell after an exception whether the core was touched
/// (runtime contract §4: never infer a side effect from object identity).
enum DeployPhase {
  /// Built and validated; the core was not touched.
  prepared,

  /// The reload / start was sent; its effect is not known yet.
  coreChanging,

  /// The core accepted the new config.
  loaded,

  /// The new config passed the health check.
  healthy,

  /// The new config is recorded as the serving deployment.
  committed,

  /// Putting the previous deployment back.
  rollingBack,

  /// The previous deployment serves again (health-checked).
  rolledBack,

  /// Restoring failed: what the core runs is unknown.
  rollbackFailed,

  /// Cold start failed and the core was stopped; nothing serves.
  stopped,

  /// Cold start failed and stopping the core failed or its exit was not
  /// confirmed: what runs is unknown.
  stopUnconfirmed,
}

/// One deployment attempt and the evidence it collected.
class DeployAttempt {
  DeployAttempt({
    required this.seq,
    required this.rowId,
    required this.profileId,
    this.previous,
    this.previousLive = const LiveNotApplicable(),
  });

  /// Increases with every attempt of one ConfigApplier.
  final int seq;

  /// `applied_configs.id` of the candidate.
  final int rowId;
  final int profileId;

  /// The deployment serving when the attempt began (null: none proven).
  final Deployment? previous;

  /// The core's selections when the attempt began.
  final LiveCapture previousLive;

  DeployPhase phase = DeployPhase.prepared;

  /// The new deployment once committed.
  Deployment? deployment;

  RecoveryResult? recovery;

  /// What the failed candidate row is recorded as together with the
  /// restored deployment ('failed' or 'rolled_back'), and the error text:
  /// kept so the record can be retried.
  String? failedRowStatus;
  String? failedRowError;

  /// Why the core could not be confirmed stopped after a failed cold start
  /// (reported with the start's own error, never in its place).
  String? cleanupError;

  /// The core was (possibly) changed by this attempt.
  bool get coreTouched => phase != DeployPhase.prepared;

  /// True while the core may be running an unconfirmed candidate or rolling
  /// back (between [DeployPhase.coreChanging] and a settled terminal phase).
  bool get isUnsettled => switch (phase) {
        DeployPhase.coreChanging ||
        DeployPhase.loaded ||
        DeployPhase.healthy ||
        DeployPhase.rollingBack =>
          true,
        DeployPhase.prepared ||
        DeployPhase.committed ||
        DeployPhase.rolledBack ||
        DeployPhase.rollbackFailed ||
        DeployPhase.stopped ||
        DeployPhase.stopUnconfirmed =>
          false,
      };

  /// M2-PLAN-01: the semantic plan of the candidate (its runtime bindings
  /// apart), set when the shadow comparison finishes; null before, or
  /// with the comparison off.
  String? planId;

  /// Completes once [planId] is settled for this attempt (at once with the
  /// comparison off). The applier's shadowSettled is about the latest
  /// build, which may finish before this attempt's evidence is written.
  Future<void> planSettled = Future<void>.value();
}

/// What happened when a failed switch tried to put the previous deployment back.
class RecoveryResult {
  const RecoveryResult._(this.target, this.restored, this.error, this.selectionIssues, this.recordError);

  /// No deployment was known to be serving: nothing was loaded.
  const RecoveryResult.noEvidence() : this._(null, false, null, const [], null);
  const RecoveryResult.restored(Deployment target, {List<String> selectionIssues = const [], String? recordError})
    : this._(target, true, null, selectionIssues, recordError);
  const RecoveryResult.failed(Deployment target, String error) : this._(target, false, error, const [], null);

  /// The same core restore with the history record settled (or not).
  RecoveryResult withRecord(String? recordError) =>
      RecoveryResult._(target, restored, error, selectionIssues, recordError);

  /// The deployment that was being restored; null without evidence.
  final Deployment? target;
  final bool restored;

  /// Why restoring [target] failed.
  final String? error;

  /// Groups whose selection after the restore differs from the user's
  /// latest choice or from the stored one (empty: all verified).
  final List<String> selectionIssues;

  /// The core serves [target] but the database could not be brought in
  /// line with it (the failed row and [target]'s row): why. The core
  /// restore itself stands; the record is retried.
  final String? recordError;

  bool get attempted => target != null;

  /// The database records [target] as serving again.
  bool get recorded => restored && recordError == null;

  /// The core serves [target] with every selection verified and the
  /// database agrees.
  bool get complete => restored && selectionIssues.isEmpty && recordError == null;
}

/// One resource as requested by the user and as last observed.
class ResourceFact {
  const ResourceFact({required this.requested, required this.observed, this.reason});

  static const none = ResourceFact(requested: false, observed: ResourceState.off);

  final bool requested;
  final ResourceState observed;

  /// User-facing reason when [observed] differs from what was requested.
  final String? reason;

  /// Proven to match the request: on when requested, off when not.
  bool get satisfied => requested ? observed == ResourceState.on : observed == ResourceState.off;

  /// Neither proven to match nor proven not to.
  bool get uncertain => observed == ResourceState.unknown;
}

/// Snapshot the UI projects from. Built from the existing AppState fields on
/// every read; it never writes a resource.
class RuntimeFacts {
  const RuntimeFacts({
    required this.core,
    required this.serving,
    required this.systemProxy,
    required this.capture,
    this.recovery,
    this.recovering = false,
    this.osSystemProxy,
  });

  static const idle = RuntimeFacts(
    core: ResourceState.off,
    serving: null,
    systemProxy: ResourceFact.none,
    capture: ResourceFact.none,
  );

  /// The user-mode core (on Android: the core process, not the VPN).
  final ResourceState core;

  /// The deployment proven to be serving; null when the core is off or
  /// what it runs cannot be proven.
  final Deployment? serving;

  /// MimoX's takeover of the Windows system proxy: on when the settings
  /// MimoX wrote are in effect, off when MimoX holds none of them (the
  /// receipt proves it), unknown when that cannot be confirmed. It is not
  /// the OS setting as a whole: another program's proxy is not MimoX's
  /// and is in [osSystemProxy] (runtime contract §3: Idle is about what
  /// this app holds).
  final ResourceFact systemProxy;

  /// The OS system proxy as last read, whoever set it; null where there is
  /// none to observe or it has not been read yet. A failed read has
  /// `on == null` (unknown), never off.
  final SysProxyObservation? osSystemProxy;

  /// Windows device capture through the MimoX service: TUN or process proxy.
  final ResourceFact capture;

  /// The last failed switch's restore attempt, while it still describes the
  /// current state (cleared by the next successful apply or a disconnect).
  final RecoveryResult? recovery;

  /// A restore is in progress.
  final bool recovering;

  /// A restore was attempted and did not fully succeed.
  bool get recoveryUnresolved => recovery != null && recovery!.attempted && !recovery!.complete;

  SessionOutcome get outcome {
    if (recovering) return SessionOutcome.recovering;
    final resources = [systemProxy, capture];
    final held = core != ResourceState.off || resources.any((r) => r.observed != ResourceState.off && r.observed != ResourceState.unavailable);
    if (!held && !recoveryUnresolved) return SessionOutcome.idle;
    if (core == ResourceState.on &&
        serving != null &&
        resources.every((r) => r.satisfied) &&
        !recoveryUnresolved) {
      return SessionOutcome.active;
    }
    return SessionOutcome.degraded;
  }
}
