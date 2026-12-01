import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import '../domain/generator.dart';
import '../domain/plan_compiler.dart';

Map<String, Object?> _cloneJsonMap(Map<String, Object?> src) =>
    Map<String, Object?>.from(jsonDecode(jsonEncode(src)) as Map);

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

/// Structured evidence proving that a recovery barrier and all system resources
/// were verified clean before leaving [DeploymentPhase.recoveryRequired] (F4-10).
class RecoveryVerificationProof {
  const RecoveryVerificationProof({
    required this.generation,
    required this.source,
    required this.reason,
    required this.verifiedAtMs,
    required this.coreVerified,
    required this.barrierCleared,
    required this.resourcesClean,
  });

  final int generation;
  final String source;
  final String reason;
  final int verifiedAtMs;
  final bool coreVerified;
  final bool barrierCleared;
  final bool resourcesClean;

  bool get isValid =>
      generation >= 0 &&
      source.isNotEmpty &&
      reason.isNotEmpty &&
      verifiedAtMs > 0 &&
      coreVerified &&
      barrierCleared &&
      resourcesClean;
}

/// Structured evidence proving that a deployment's core process, identity,
/// config digest, and all requested OS resources are verified healthy before
/// entering [DeploymentPhase.active] (F4-10).
class DeploymentActivationProof {
  const DeploymentActivationProof({
    required this.generation,
    required this.deploymentId,
    this.coreInstanceId,
    required this.configHash,
    required this.source,
    required this.verifiedAtMs,
    required this.coreOn,
    required this.allRequestedResourcesOn,
  });

  final int generation;
  final String deploymentId;
  final String? coreInstanceId;
  final String configHash;
  final String source;
  final int verifiedAtMs;
  final bool coreOn;
  final bool allRequestedResourcesOn;

  bool get isValid =>
      generation >= 0 &&
      deploymentId.isNotEmpty &&
      configHash.isNotEmpty &&
      source.isNotEmpty &&
      verifiedAtMs > 0 &&
      coreOn &&
      allRequestedResourcesOn;
}

/// Immutable audit entry recorded for every accepted [DeploymentStateMachine] transition (AUD-10 / F4-10).
class DeploymentTransitionRecord {
  const DeploymentTransitionRecord({
    required this.from,
    required this.to,
    required this.source,
    required this.reason,
    required this.generation,
    required this.timestampMs,
    this.hasRecoveryProof = false,
    this.hasActivationProof = false,
  });

  final DeploymentPhase from;
  final DeploymentPhase to;
  final String source;
  final String reason;
  final int generation;
  final int timestampMs;
  final bool hasRecoveryProof;
  final bool hasActivationProof;

  Map<String, Object?> toJson() => {
        'from': from.name,
        'to': to.name,
        'source': source,
        'reason': reason,
        'generation': generation,
        'timestampMs': timestampMs,
        'hasRecoveryProof': hasRecoveryProof,
        'hasActivationProof': hasActivationProof,
      };
}

/// Result of attempting a [DeploymentStateMachine.transition] (AUD-10).
class DeploymentTransitionResult {
  const DeploymentTransitionResult({
    required this.accepted,
    required this.phase,
    this.rejectionReason,
  });

  final bool accepted;
  final DeploymentPhase phase;
  final String? rejectionReason;
}

/// Single authoritative enforcement point for [DeploymentPhase] transitions (AUD-10 / F4-10).
///
/// Enforces:
/// - Legal transition graph (`canTransitionTo`)
/// - `recoveryRequired` cannot jump directly to `active` or `preparing`, and cannot
///   leave to `idle` OR `recovering -> active/idle` without a valid [RecoveryVerificationProof]
/// - ANY transition into `active` (including `verifying -> active`, `recovering -> active`,
///   and `degraded -> active`) requires a valid [DeploymentActivationProof]
/// - Generation isolation: delayed callbacks or proofs carrying a stale generation are rejected
/// - Bounded audit trail of every transition with explicit `source`, `reason`, and proof flags
class DeploymentStateMachine {
  DeploymentStateMachine({DeploymentPhase initial = DeploymentPhase.idle})
      : _phase = initial,
        _awaitingRecoveryVerification = initial == DeploymentPhase.recoveryRequired;

  DeploymentPhase _phase;
  int _generation = 0;
  bool _awaitingRecoveryVerification;
  final _history = <DeploymentTransitionRecord>[];
  static const _maxHistory = 64;

  DeploymentPhase get phase => _phase;
  int get generation => _generation;
  bool get awaitingRecoveryVerification => _awaitingRecoveryVerification;
  List<DeploymentTransitionRecord> get history => List<DeploymentTransitionRecord>.unmodifiable(_history);

  /// Advances the generation floor (e.g. immediately on platform `onRevoke`) so
  /// any late callback from an older generation is rejected by [transition].
  void advanceGeneration(int nextGeneration, {required String source}) {
    if (nextGeneration > _generation) {
      _generation = nextGeneration;
    }
  }

  /// Attempts to transition from [phase] to [next]. Returns `accepted: false`
  /// without mutating state whenever the transition violates FSM rules,
  /// lacks valid [recoveryProof]/[activationProof], or carries a stale [generation].
  DeploymentTransitionResult transition(
    DeploymentPhase next, {
    required String source,
    required String reason,
    int? generation,
    bool recoveryVerified = false,
    RecoveryVerificationProof? recoveryProof,
    DeploymentActivationProof? activationProof,
  }) {
    if (generation != null && generation < _generation) {
      return DeploymentTransitionResult(
        accepted: false,
        phase: _phase,
        rejectionReason: 'stale generation $generation < $_generation (source=$source)',
      );
    }
    if (recoveryProof != null && recoveryProof.generation < _generation) {
      return DeploymentTransitionResult(
        accepted: false,
        phase: _phase,
        rejectionReason: 'stale recoveryProof generation ${recoveryProof.generation} < $_generation (source=$source)',
      );
    }
    if (activationProof != null && activationProof.generation < _generation) {
      return DeploymentTransitionResult(
        accepted: false,
        phase: _phase,
        rejectionReason: 'stale activationProof generation ${activationProof.generation} < $_generation (source=$source)',
      );
    }

    final hasValidRecoveryProof = recoveryProof != null && recoveryProof.isValid;
    final hasValidActivationProof = activationProof != null && activationProof.isValid;

    // F4-10-A: Leaving recoveryRequired (either directly to idle OR via
    // recoveryRequired -> recovering -> active/idle) MUST present valid RecoveryVerificationProof!
    if (_phase == DeploymentPhase.recoveryRequired && next == DeploymentPhase.idle && !hasValidRecoveryProof) {
      return DeploymentTransitionResult(
        accepted: false,
        phase: _phase,
        rejectionReason:
            'cannot leave recoveryRequired to idle without valid RecoveryVerificationProof (source=$source)',
      );
    }
    if (_awaitingRecoveryVerification &&
        _phase == DeploymentPhase.recovering &&
        (next == DeploymentPhase.active || next == DeploymentPhase.idle) &&
        !hasValidRecoveryProof) {
      return DeploymentTransitionResult(
        accepted: false,
        phase: _phase,
        rejectionReason:
            'cannot bypass recoveryRequired via recovering -> ${next.name} without valid RecoveryVerificationProof (source=$source)',
      );
    }

    // F4-10-B: ANY transition into Active (Verifying->Active, Recovering->Active,
    // Degraded->Active) MUST present a valid DeploymentActivationProof!
    if (next == DeploymentPhase.active && _phase != DeploymentPhase.active && !hasValidActivationProof) {
      return DeploymentTransitionResult(
        accepted: false,
        phase: _phase,
        rejectionReason:
            'cannot transition ${_phase.name} -> active without valid DeploymentActivationProof (source=$source)',
      );
    }

    if (!_phase.canTransitionTo(next)) {
      return DeploymentTransitionResult(
        accepted: false,
        phase: _phase,
        rejectionReason: 'illegal deployment phase transition ${_phase.name} -> ${next.name} (source=$source)',
      );
    }
    final prev = _phase;
    if (generation != null && generation > _generation) {
      _generation = generation;
    }
    if (recoveryProof != null && recoveryProof.generation > _generation) {
      _generation = recoveryProof.generation;
    }
    if (activationProof != null && activationProof.generation > _generation) {
      _generation = activationProof.generation;
    }
    _phase = next;
    if (next == DeploymentPhase.recoveryRequired) {
      _awaitingRecoveryVerification = true;
    } else if (_awaitingRecoveryVerification &&
        (next == DeploymentPhase.idle || next == DeploymentPhase.active) &&
        hasValidRecoveryProof) {
      _awaitingRecoveryVerification = false;
    }
    if (prev != next) {
      _history.add(DeploymentTransitionRecord(
        from: prev,
        to: next,
        source: source,
        reason: reason,
        generation: _generation,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        hasRecoveryProof: hasValidRecoveryProof,
        hasActivationProof: hasValidActivationProof,
      ));
      while (_history.length > _maxHistory) {
        _history.removeAt(0);
      }
    }
    return DeploymentTransitionResult(accepted: true, phase: _phase);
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

/// Immutable deployed semantic snapshot persisted alongside [PersistedDeploymentRecord]
/// so startup reconciliation restores the EXACT deployed configuration A (including
/// ManagedSettings, extraListeners, policy selections, and binding metadata) rather
/// than recompiling editable DB profile B or reading mutable SharedPreferences (AUD-09 / F4-09).
class ImmutableDeploymentSnapshot {
  const ImmutableDeploymentSnapshot({
    this.snapshotVersion = currentVersion,
    required this.planId,
    required this.profileId,
    required this.profileRevision,
    required this.catalogEpoch,
    this.generatorVersion = planGeneratorVersion,
    required this.canonicalConfig,
    this.bindingSlots = const [],
    this.canonicalXrayPlugin,
    this.nameByNodeId = const {},
    this.matchTarget,
    this.xrayNodeIds = const [],
    this.managed = const ManagedSettings(),
    this.extraListeners = const [],
    this.selections = const {},
    required this.deployedConfigHash,
    this.snapshotChecksum,
  });

  static const currentVersion = 2;

  final int snapshotVersion;
  final String planId;
  final int profileId;
  final int profileRevision;
  final String catalogEpoch;
  final int generatorVersion;
  final Map<String, Object?> canonicalConfig;
  final List<Map<String, Object?>> bindingSlots;
  final Map<String, Object?>? canonicalXrayPlugin;
  final Map<int, String> nameByNodeId;
  final String? matchTarget;
  final List<int> xrayNodeIds;
  final ManagedSettings managed;
  final List<Map<String, Object?>> extraListeners;
  final Map<String, String> selections;
  final String deployedConfigHash;
  final String? snapshotChecksum;

  factory ImmutableDeploymentSnapshot.fromPlan({
    required SemanticPlan plan,
    required String deployedConfigHash,
    ManagedSettings managed = const ManagedSettings(),
    List<Map<String, Object?>> extraListeners = const [],
    Map<String, String> selections = const {},
  }) {
    final snap = ImmutableDeploymentSnapshot(
      snapshotVersion: currentVersion,
      planId: plan.planId,
      profileId: plan.profileId,
      profileRevision: plan.catalogRevision,
      catalogEpoch: plan.catalogEpoch,
      generatorVersion: planGeneratorVersion,
      canonicalConfig: _cloneJsonMap(plan.canonicalConfig),
      bindingSlots: [for (final s in plan.bindingSlots) s.toJson()],
      canonicalXrayPlugin: plan.canonicalXrayPlugin == null ? null : _cloneJsonMap(plan.canonicalXrayPlugin!),
      nameByNodeId: Map<int, String>.from(plan.gen.nameByNodeId),
      matchTarget: plan.gen.matchTarget,
      xrayNodeIds: plan.gen.xrayNodeIds.toList()..sort(),
      managed: managed,
      extraListeners: [for (final l in extraListeners) _cloneJsonMap(l)],
      selections: Map<String, String>.from(selections),
      deployedConfigHash: deployedConfigHash,
    );
    return ImmutableDeploymentSnapshot(
      snapshotVersion: snap.snapshotVersion,
      planId: snap.planId,
      profileId: snap.profileId,
      profileRevision: snap.profileRevision,
      catalogEpoch: snap.catalogEpoch,
      generatorVersion: snap.generatorVersion,
      canonicalConfig: snap.canonicalConfig,
      bindingSlots: snap.bindingSlots,
      canonicalXrayPlugin: snap.canonicalXrayPlugin,
      nameByNodeId: snap.nameByNodeId,
      matchTarget: snap.matchTarget,
      xrayNodeIds: snap.xrayNodeIds,
      managed: snap.managed,
      extraListeners: snap.extraListeners,
      selections: snap.selections,
      deployedConfigHash: snap.deployedConfigHash,
      snapshotChecksum: snap.computeChecksum(),
    );
  }

  /// Reconstructs an in-memory [GenResult] strictly from this immutable deployed
  /// snapshot and its hash-verified YAML — never reading mutable DB profile B!
  GenResult toRestoredGenResult(String verifiedYaml) {
    final g = GenResult()
      ..yaml = verifiedYaml
      ..config = _cloneJsonMap(canonicalConfig)
      ..matchTarget = matchTarget
      ..xrayPlugin = canonicalXrayPlugin == null ? null : _cloneJsonMap(canonicalXrayPlugin!);
    for (final e in nameByNodeId.entries) {
      g.nameByNodeId[e.key] = e.value;
      g.nodeIdByName[e.value] = e.key;
    }
    g.xrayNodeIds.addAll(xrayNodeIds);
    return g;
  }

  Map<String, Object?> _canonicalBody() => _canonicalizeJson({
        'snapshotVersion': snapshotVersion,
        'planId': planId,
        'profileId': profileId,
        'profileRevision': profileRevision,
        'catalogEpoch': catalogEpoch,
        'generatorVersion': generatorVersion,
        'canonicalConfig': canonicalConfig,
        'bindingSlots': bindingSlots,
        if (canonicalXrayPlugin != null) 'canonicalXrayPlugin': canonicalXrayPlugin,
        'nameByNodeId': {for (final e in nameByNodeId.entries) '${e.key}': e.value},
        if (matchTarget != null) 'matchTarget': matchTarget,
        'xrayNodeIds': xrayNodeIds,
        'managed': managed.toJson(),
        'extraListeners': extraListeners,
        'selections': selections,
        'deployedConfigHash': deployedConfigHash,
      }) as Map<String, Object?>;

  String computeChecksum() => sha256.convert(utf8.encode(jsonEncode(_canonicalBody()))).toString();

  Map<String, Object?> toJson() {
    final body = _canonicalBody();
    return {
      ...body,
      'snapshotChecksum': snapshotChecksum ?? computeChecksum(),
    };
  }

  /// Strict fail-closed deserializer (F4-09):
  /// - Rejects unmigrated/unknown snapshot versions (`!= currentVersion`)
  /// - Rejects missing or malformed `managed` (`ManagedSettings`)
  /// - Rejects corrupted elements in `bindingSlots`, `nameByNodeId`, `xrayNodeIds`,
  ///   `extraListeners`, or `selections` (NEVER silently filters bad elements!)
  /// - Rejects missing or mismatched SHA-256 `snapshotChecksum`
  static ImmutableDeploymentSnapshot? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final m = Map<String, Object?>.from(raw);
    final sv = m['snapshotVersion'];
    final planId = m['planId'];
    final profileId = m['profileId'];
    final profileRevision = m['profileRevision'];
    final catalogEpoch = m['catalogEpoch'];
    final generatorVersion = m['generatorVersion'];
    final canonicalConfig = m['canonicalConfig'];
    final deployedConfigHash = m['deployedConfigHash'];
    final storedChecksum = m['snapshotChecksum'];
    if (sv is! int ||
        sv != currentVersion ||
        planId is! String ||
        planId.isEmpty ||
        profileId is! int ||
        profileRevision is! int ||
        catalogEpoch is! String ||
        catalogEpoch.isEmpty ||
        generatorVersion is! int ||
        canonicalConfig is! Map ||
        deployedConfigHash is! String ||
        deployedConfigHash.isEmpty ||
        storedChecksum is! String ||
        storedChecksum.isEmpty) {
      return null;
    }

    final parsedManaged = ManagedSettings.tryParse(m['managed']);
    if (parsedManaged == null) return null;

    final rawSlots = m['bindingSlots'];
    if (rawSlots is! List) return null;
    final slots = <Map<String, Object?>>[];
    for (final s in rawSlots) {
      if (s is! Map) return null;
      slots.add(Map<String, Object?>.from(s));
    }

    final rawNames = m['nameByNodeId'];
    if (rawNames is! Map) return null;
    final names = <int, String>{};
    for (final e in rawNames.entries) {
      final id = int.tryParse('${e.key}');
      if (id == null || e.value is! String) return null;
      names[id] = e.value as String;
    }

    final rawXrayIds = m['xrayNodeIds'];
    if (rawXrayIds is! List) return null;
    final xrayIds = <int>[];
    for (final x in rawXrayIds) {
      if (x is! int) return null;
      xrayIds.add(x);
    }

    final rawListeners = m['extraListeners'];
    if (rawListeners is! List) return null;
    final listeners = <Map<String, Object?>>[];
    for (final l in rawListeners) {
      if (l is! Map) return null;
      listeners.add(Map<String, Object?>.from(l));
    }

    final rawSelections = m['selections'];
    if (rawSelections is! Map) return null;
    final selections = <String, String>{};
    for (final e in rawSelections.entries) {
      if (e.key is! String || e.value is! String) return null;
      selections[e.key as String] = e.value as String;
    }

    final rawXrayPlugin = m['canonicalXrayPlugin'];
    if (rawXrayPlugin != null && rawXrayPlugin is! Map) return null;

    final matchTarget = m['matchTarget'];
    if (matchTarget != null && matchTarget is! String) return null;

    final parsed = ImmutableDeploymentSnapshot(
      snapshotVersion: sv,
      planId: planId,
      profileId: profileId,
      profileRevision: profileRevision,
      catalogEpoch: catalogEpoch,
      generatorVersion: generatorVersion,
      canonicalConfig: Map<String, Object?>.from(canonicalConfig),
      bindingSlots: slots,
      canonicalXrayPlugin: rawXrayPlugin == null ? null : Map<String, Object?>.from(rawXrayPlugin as Map),
      nameByNodeId: names,
      matchTarget: matchTarget as String?,
      xrayNodeIds: xrayIds,
      managed: parsedManaged,
      extraListeners: listeners,
      selections: selections,
      deployedConfigHash: deployedConfigHash,
      snapshotChecksum: storedChecksum,
    );
    if (parsed.computeChecksum() != storedChecksum) return null;
    return parsed;
  }

  static Object? _canonicalizeJson(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => '$k').toList()..sort();
      return {for (final k in keys) k: _canonicalizeJson(value[k])};
    }
    if (value is List) {
      return [for (final item in value) _canonicalizeJson(item)];
    }
    return value;
  }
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
    this.snapshot,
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
  final ImmutableDeploymentSnapshot? snapshot;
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
