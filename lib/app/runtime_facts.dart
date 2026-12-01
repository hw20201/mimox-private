import '../domain/generator.dart';

/// Observed state of an individual runtime resource (runtime-contract §3).
enum ResourceState {
  off,
  starting,
  on,
  stopping,
  unavailable,
  unknown,
}

/// Unified deployment state machine across all runtime & takeover modules
/// (audit §6: Idle -> Preparing -> Applying -> Verifying -> Active, plus
/// Recovering / Recovery Required / Degraded).
enum DeploymentPhase {
  idle,
  preparing,
  applying,
  verifying,
  active,
  recovering,
  recoveryRequired,
  degraded;

  /// Whether a transition from `this` to [next] is legal in the deployment
  /// state machine. `recoveryRequired` blocks entering `preparing`/`applying`/
  /// `verifying`/`active` directly; recovery must be verified first.
  bool canTransitionTo(DeploymentPhase next) {
    if (this == next) return true;
    return switch (this) {
      DeploymentPhase.idle => next == DeploymentPhase.preparing ||
          next == DeploymentPhase.recovering ||
          next == DeploymentPhase.recoveryRequired ||
          next == DeploymentPhase.degraded,
      DeploymentPhase.preparing => next == DeploymentPhase.applying ||
          next == DeploymentPhase.idle ||
          next == DeploymentPhase.recovering ||
          next == DeploymentPhase.recoveryRequired ||
          next == DeploymentPhase.degraded,
      DeploymentPhase.applying => next == DeploymentPhase.verifying ||
          next == DeploymentPhase.recovering ||
          next == DeploymentPhase.recoveryRequired ||
          next == DeploymentPhase.degraded ||
          next == DeploymentPhase.idle,
      DeploymentPhase.verifying => next == DeploymentPhase.active ||
          next == DeploymentPhase.recovering ||
          next == DeploymentPhase.recoveryRequired ||
          next == DeploymentPhase.degraded ||
          next == DeploymentPhase.idle,
      DeploymentPhase.active => next == DeploymentPhase.preparing ||
          next == DeploymentPhase.recovering ||
          next == DeploymentPhase.recoveryRequired ||
          next == DeploymentPhase.degraded ||
          next == DeploymentPhase.idle,
      DeploymentPhase.recovering => next == DeploymentPhase.idle ||
          next == DeploymentPhase.active ||
          next == DeploymentPhase.degraded ||
          next == DeploymentPhase.recoveryRequired,
      DeploymentPhase.recoveryRequired => next == DeploymentPhase.recovering ||
          next == DeploymentPhase.idle,
      DeploymentPhase.degraded => next == DeploymentPhase.preparing ||
          next == DeploymentPhase.recovering ||
          next == DeploymentPhase.recoveryRequired ||
          next == DeploymentPhase.idle ||
          next == DeploymentPhase.active,
    };
  }
}

/// Overall session outcome derived from observed resource facts (runtime-contract §3).
enum SessionOutcome {
  idle,
  active,
  degraded,
  recovering,
  recoveryRequired,
}

/// Explicit classification of startup ActiveDeployment recovery verification (AUD-01).
enum RecoveryVerificationStatus {
  idle,
  verifiedActive,
  recovering,
  recoveryRequired,
  degraded,
  ownershipUnknown,
}

/// Structured runtime error with stage, resource, stable code, retryability,
/// and optional user-facing next action (runtime-contract §3, coding-standards §5).
class StructuredRuntimeError {
  const StructuredRuntimeError({
    required this.stage,
    required this.resource,
    required this.code,
    required this.message,
    this.retryable = false,
    this.userAction,
  });

  final String stage;
  final String resource;
  final String code;
  final String message;
  final bool retryable;
  final String? userAction;

  Map<String, Object?> toJson() => {
        'stage': stage,
        'resource': resource,
        'code': code,
        'message': message,
        'retryable': retryable,
        if (userAction != null) 'userAction': userAction,
      };
}

/// Per-resource requested vs observed evidence (runtime-contract §3).
class ResourceFact {
  const ResourceFact({
    required this.resource,
    required this.requested,
    required this.observed,
    required this.source,
    this.operationId,
    this.reason,
    this.userAction,
  });

  final String resource;
  final bool requested;
  final ResourceState observed;
  final String source;
  final String? operationId;
  final String? reason;
  final String? userAction;

  ResourceFact copyWith({
    bool? requested,
    ResourceState? observed,
    String? source,
    String? operationId,
    String? reason,
    String? userAction,
    bool clearReason = false,
    bool clearUserAction = false,
  }) =>
      ResourceFact(
        resource: resource,
        requested: requested ?? this.requested,
        observed: observed ?? this.observed,
        source: source ?? this.source,
        operationId: operationId ?? this.operationId,
        reason: clearReason ? null : (reason ?? this.reason),
        userAction: clearUserAction ? null : (userAction ?? this.userAction),
      );

  Map<String, Object?> toJson() => {
        'resource': resource,
        'requested': requested,
        'observed': observed.name,
        'source': source,
        if (operationId != null) 'operationId': operationId,
        if (reason != null) 'reason': reason,
        if (userAction != null) 'userAction': userAction,
      };
}

/// Exact evidence of the deployment currently serving in the core (runtime-contract §2 & §4).
///
/// Rollback during a live switch (A -> B) targets THIS exact record rather than
/// querying `applied_configs` for whichever profile has the newest timestamp.
class ActiveDeployment {
  const ActiveDeployment({
    required this.deploymentId,
    this.planId,
    required this.profileId,
    this.soloNode,
    required this.configYaml,
    required this.contentHash,
    this.configRelPath,
    this.configVersion = 0,
    this.coreInstanceId,
    required this.gen,
    required this.managed,
    this.extraListeners = const [],
    this.selections = const {},
    required this.confirmedAt,
    this.catalogEpoch,
  });

  final String deploymentId;
  final String? planId;
  final int profileId;
  final int? soloNode;
  final String configYaml;
  final String contentHash;
  final String? configRelPath;
  final int configVersion;
  final String? coreInstanceId;
  final GenResult gen;
  final ManagedSettings managed;
  final List<Map<String, Object?>> extraListeners;
  final Map<String, String> selections;
  final DateTime confirmedAt;
  final String? catalogEpoch;
}

/// Result of an explicit rollback attempt after a failed live switch (R1).
class RollbackEvidence {
  const RollbackEvidence({
    required this.attempted,
    required this.succeeded,
    this.targetDeploymentId,
    this.targetProfileId,
    this.error,
    required this.coreStillRunning,
  });

  final bool attempted;
  final bool succeeded;
  final String? targetDeploymentId;
  final int? targetProfileId;
  final String? error;
  final bool coreStillRunning;

  Map<String, Object?> toJson() => {
        'attempted': attempted,
        'succeeded': succeeded,
        if (targetDeploymentId != null) 'targetDeploymentId': targetDeploymentId,
        if (targetProfileId != null) 'targetProfileId': targetProfileId,
        if (error != null) 'error': error,
        'coreStillRunning': coreStillRunning,
      };
}

/// Result of a Windows system proxy mutation or startup reconciliation (R3 / P1-02).
class SystemProxyResult {
  const SystemProxyResult({
    required this.status,
    required this.classification,
    this.restored = false,
    this.preservedExternal = false,
    this.conflicts = const [],
    this.current,
    this.original,
    this.error,
  });

  /// 'ok' | 'noop' | 'restored' | 'already_original' | 'provable_owned' | 'preserved_external' | 'unknown' | 'error'
  final String status;

  /// 'none' | 'matches_original' | 'matches_applied' | 'provable_intermediate' | 'externally_modified' | 'unknown'
  final String classification;
  final bool restored;
  final bool preservedExternal;
  final List<Map<String, Object?>> conflicts;
  final Map<String, Object?>? current;
  final Map<String, Object?>? original;
  final String? error;

  bool get ok =>
      status == 'ok' ||
      status == 'noop' ||
      status == 'restored' ||
      status == 'already_original' ||
      status == 'provable_owned';

  static const noop = SystemProxyResult(status: 'noop', classification: 'none');
  static const applied = SystemProxyResult(status: 'ok', classification: 'matches_applied');

  factory SystemProxyResult.fromJson(Map<String, Object?> json) {
    final rawConflicts = json['conflicts'];
    final rawCurrent = json['current'];
    final rawOriginal = json['original'];
    return SystemProxyResult(
      status: '${json['status'] ?? 'unknown'}',
      classification: '${json['classification'] ?? 'unknown'}',
      restored: json['restored'] == true,
      preservedExternal: json['preserved_external'] == true,
      conflicts: rawConflicts is List
          ? [for (final c in rawConflicts) if (c is Map) Map<String, Object?>.from(c)]
          : const [],
      current: rawCurrent is Map ? Map<String, Object?>.from(rawCurrent) : null,
      original: rawOriginal is Map ? Map<String, Object?>.from(rawOriginal) : null,
      error: json['error'] as String?,
    );
  }
}

/// Read-only projection of what MimoX can currently confirm (runtime-contract §3).
///
/// Pages, trays, tiles, and diagnostics read this single snapshot rather than
/// inferring runtime truth from database selection alone.
class RuntimeFactsSnapshot {
  const RuntimeFactsSnapshot({
    required this.outcome,
    this.deploymentPhase = DeploymentPhase.idle,
    this.recoveryStatus = RecoveryVerificationStatus.idle,
    this.selectedProfileId,
    this.confirmedProfileId,
    this.confirmedDeploymentId,
    this.confirmedPlanId,
    this.catalogEpoch,
    this.generation = 0,
    this.activeOperationId,
    required this.core,
    required this.xray,
    required this.localProxy,
    required this.systemProxy,
    required this.takeover,
    this.errors = const [],
    this.lastRollback,
  });

  factory RuntimeFactsSnapshot.initial({int? selectedProfileId}) => RuntimeFactsSnapshot(
        outcome: SessionOutcome.idle,
        deploymentPhase: DeploymentPhase.idle,
        recoveryStatus: RecoveryVerificationStatus.idle,
        selectedProfileId: selectedProfileId,
        core: const ResourceFact(
          resource: 'core',
          requested: false,
          observed: ResourceState.off,
          source: 'initial',
        ),
        xray: const ResourceFact(
          resource: 'xray',
          requested: false,
          observed: ResourceState.off,
          source: 'initial',
        ),
        localProxy: const ResourceFact(
          resource: 'localProxy',
          requested: false,
          observed: ResourceState.off,
          source: 'initial',
        ),
        systemProxy: const ResourceFact(
          resource: 'systemProxy',
          requested: false,
          observed: ResourceState.off,
          source: 'initial',
        ),
        takeover: const ResourceFact(
          resource: 'takeover',
          requested: false,
          observed: ResourceState.off,
          source: 'initial',
        ),
      );

  final SessionOutcome outcome;
  final DeploymentPhase deploymentPhase;
  final RecoveryVerificationStatus recoveryStatus;
  final int? selectedProfileId;
  final int? confirmedProfileId;
  final String? confirmedDeploymentId;
  final String? confirmedPlanId;
  final String? catalogEpoch;
  final int generation;
  final String? activeOperationId;
  final ResourceFact core;
  final ResourceFact xray;
  final ResourceFact localProxy;
  final ResourceFact systemProxy;
  final ResourceFact takeover;
  final List<StructuredRuntimeError> errors;
  final RollbackEvidence? lastRollback;

  /// All tracked per-resource facts in deterministic order.
  List<ResourceFact> get resources => [core, xray, localProxy, systemProxy, takeover];

  bool get isDegraded => outcome == SessionOutcome.degraded;
  bool get isRecovering => outcome == SessionOutcome.recovering;
  bool get isRecoveryRequired =>
      outcome == SessionOutcome.recoveryRequired || deploymentPhase == DeploymentPhase.recoveryRequired;

  RuntimeFactsSnapshot copyWith({
    SessionOutcome? outcome,
    DeploymentPhase? deploymentPhase,
    RecoveryVerificationStatus? recoveryStatus,
    int? selectedProfileId,
    int? confirmedProfileId,
    String? confirmedDeploymentId,
    String? confirmedPlanId,
    String? catalogEpoch,
    int? generation,
    String? activeOperationId,
    ResourceFact? core,
    ResourceFact? xray,
    ResourceFact? localProxy,
    ResourceFact? systemProxy,
    ResourceFact? takeover,
    List<StructuredRuntimeError>? errors,
    RollbackEvidence? lastRollback,
    bool clearConfirmed = false,
    bool clearOperation = false,
    bool clearRollback = false,
  }) =>
      RuntimeFactsSnapshot(
        outcome: outcome ?? this.outcome,
        deploymentPhase: deploymentPhase ?? this.deploymentPhase,
        recoveryStatus: recoveryStatus ?? this.recoveryStatus,
        selectedProfileId: selectedProfileId ?? this.selectedProfileId,
        confirmedProfileId: clearConfirmed ? null : (confirmedProfileId ?? this.confirmedProfileId),
        confirmedDeploymentId: clearConfirmed ? null : (confirmedDeploymentId ?? this.confirmedDeploymentId),
        confirmedPlanId: clearConfirmed ? null : (confirmedPlanId ?? this.confirmedPlanId),
        catalogEpoch: catalogEpoch ?? this.catalogEpoch,
        generation: generation ?? this.generation,
        activeOperationId: clearOperation ? null : (activeOperationId ?? this.activeOperationId),
        core: core ?? this.core,
        xray: xray ?? this.xray,
        localProxy: localProxy ?? this.localProxy,
        systemProxy: systemProxy ?? this.systemProxy,
        takeover: takeover ?? this.takeover,
        errors: errors ?? this.errors,
        lastRollback: clearRollback ? null : (lastRollback ?? this.lastRollback),
      );

  /// Computes the aggregate [SessionOutcome] from individual resource facts.
  static SessionOutcome deriveOutcome({
    required ResourceFact core,
    required ResourceFact xray,
    required ResourceFact localProxy,
    required ResourceFact systemProxy,
    required ResourceFact takeover,
    bool recovering = false,
    bool recoveryRequired = false,
    bool hasError = false,
  }) {
    if (recoveryRequired) return SessionOutcome.recoveryRequired;
    if (recovering) return SessionOutcome.recovering;
    final all = [core, xray, localProxy, systemProxy, takeover];
    final anyRunning = all.any((r) => r.observed == ResourceState.on || r.observed == ResourceState.starting);
    final anyUnknownOrUnavailable = all.any((r) =>
        r.observed == ResourceState.unknown ||
        (r.requested && r.observed == ResourceState.unavailable) ||
        (r.requested && r.observed == ResourceState.off && core.observed == ResourceState.on));
    if (!anyRunning && !hasError && all.every((r) => r.observed == ResourceState.off)) {
      return SessionOutcome.idle;
    }
    if (hasError || anyUnknownOrUnavailable) {
      return SessionOutcome.degraded;
    }
    if (core.observed == ResourceState.on) {
      return SessionOutcome.active;
    }
    return anyRunning ? SessionOutcome.recovering : SessionOutcome.idle;
  }

  /// Maps a [SessionOutcome] to a consistent default [DeploymentPhase] when an
  /// explicit intermediate phase (`preparing`/`applying`/`verifying`) is not set.
  static DeploymentPhase phaseForOutcome(SessionOutcome outcome) => switch (outcome) {
        SessionOutcome.idle => DeploymentPhase.idle,
        SessionOutcome.active => DeploymentPhase.active,
        SessionOutcome.degraded => DeploymentPhase.degraded,
        SessionOutcome.recovering => DeploymentPhase.recovering,
        SessionOutcome.recoveryRequired => DeploymentPhase.recoveryRequired,
      };

  Map<String, Object?> toDiagnosticsJson() => {
        'outcome': outcome.name,
        'deploymentPhase': deploymentPhase.name,
        'recoveryStatus': recoveryStatus.name,
        if (selectedProfileId != null) 'selectedProfileId': selectedProfileId,
        if (confirmedProfileId != null) 'confirmedProfileId': confirmedProfileId,
        if (confirmedDeploymentId != null) 'confirmedDeploymentId': confirmedDeploymentId,
        if (confirmedPlanId != null) 'confirmedPlanId': confirmedPlanId,
        if (catalogEpoch != null) 'catalogEpoch': catalogEpoch,
        'generation': generation,
        if (activeOperationId != null) 'activeOperationId': activeOperationId,
        'resources': {
          for (final r in resources) r.resource: r.toJson(),
        },
        if (errors.isNotEmpty) 'errors': [for (final e in errors) e.toJson()],
        if (lastRollback != null) 'lastRollback': lastRollback!.toJson(),
      };
}
