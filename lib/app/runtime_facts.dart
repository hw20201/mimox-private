/// Read-only runtime facts (docs/architecture/runtime-contract.md §3,
/// slice M1-WIN-01). The current execution path keeps writing every
/// resource; this module only says what it can prove about them, and
/// "unknown" where it has no evidence.
library;

/// `off | starting | on | stopping | unavailable | unknown` (runtime contract §3).
enum ResourceState { off, starting, on, stopping, unavailable, unknown }

/// Active / Degraded / Recovering / Idle (runtime contract §3).
enum SessionOutcome { active, degraded, recovering, idle }

/// A config this app loaded into the core and saw pass the health check:
/// the evidence a failed switch comes back to (runtime contract §4,
/// "前态与回收"). [yaml] is the exact text the core accepted, so a restore
/// never regenerates it or reads a different database row.
class Deployment {
  const Deployment({
    required this.rowId,
    required this.profileId,
    required this.contentHash,
    required this.yaml,
  });

  /// `applied_configs.id` of the row recorded for this load.
  final int rowId;
  final int profileId;
  final String contentHash;
  final String yaml;

  @override
  String toString() => 'Deployment(row $rowId, profile $profileId)';
}

/// What happened when a failed switch tried to put the previous deployment back.
class RecoveryResult {
  const RecoveryResult._(this.target, this.restored, this.error);

  /// No deployment was known to be serving: nothing was loaded.
  const RecoveryResult.noEvidence() : this._(null, false, null);
  const RecoveryResult.restored(Deployment target) : this._(target, true, null);
  const RecoveryResult.failed(Deployment target, String error)
    : this._(target, false, error);

  /// The deployment that was being restored; null without evidence.
  final Deployment? target;
  final bool restored;

  /// Why restoring [target] failed.
  final String? error;

  bool get attempted => target != null;
}

/// One resource as requested by the user and as last observed.
class ResourceFact {
  const ResourceFact({
    required this.requested,
    required this.observed,
    this.reason,
  });

  static const none = ResourceFact(
    requested: false,
    observed: ResourceState.off,
  );

  final bool requested;
  final ResourceState observed;

  /// User-facing reason when [observed] differs from what was requested.
  final String? reason;

  /// Requested but not confirmed on.
  bool get short => requested && observed != ResourceState.on;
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
  });

  static const idle = RuntimeFacts(
    core: ResourceState.off,
    serving: null,
    systemProxy: ResourceFact.none,
    capture: ResourceFact.none,
  );

  /// The user-mode core.
  final ResourceState core;

  /// The deployment proven to be serving; null when the core is off or
  /// what it runs cannot be proven.
  final Deployment? serving;

  /// Windows system proxy (the user's Internet Settings).
  final ResourceFact systemProxy;

  /// Device capture through the MimoX service: the TUN or the process proxy.
  final ResourceFact capture;

  /// The last failed switch's restore attempt, while it still describes the
  /// current state (cleared by the next successful apply or a disconnect).
  final RecoveryResult? recovery;

  /// A restore is in progress.
  final bool recovering;

  SessionOutcome get outcome {
    if (recovering) return SessionOutcome.recovering;
    final held =
        core != ResourceState.off ||
        systemProxy.observed != ResourceState.off ||
        capture.observed == ResourceState.on ||
        capture.observed == ResourceState.unknown;
    if (!held) return SessionOutcome.idle;
    if (core == ResourceState.on &&
        serving != null &&
        !systemProxy.short &&
        !capture.short) {
      return SessionOutcome.active;
    }
    return SessionOutcome.degraded;
  }
}
