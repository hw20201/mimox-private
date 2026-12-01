import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show BooleanExpressionOperators, OrderingTerm, Value;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:drift/native.dart';

import '../core_bridge/android_core.dart';
import '../core_bridge/desktop_core.dart';
import 'demo.dart';
import '../core_bridge/core_controller.dart';
import '../core_bridge/mihomo_api.dart';
import '../core_bridge/tun_service.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import '../data/process_rules_repo.dart';
import '../data/profile_repo.dart';
import '../domain/borrow.dart';
import '../domain/clash_profile.dart' show tryLoadYamlMap;
import '../domain/generator.dart';
import '../domain/plan_compiler.dart' show planGeneratorVersion;
import '../domain/import_analyzer.dart';
import '../domain/member_ref.dart';
import '../domain/share_link.dart';
import '../domain/tun_plan.dart';
import '../domain/xray.dart';
import '../domain/overrides.dart';
import '../domain/yaml_writer.dart';
import 'auto_engine.dart';
import 'backup.dart';
import 'diagnostics.dart';
import 'dns_guard.dart';
import 'tun_ports.dart';
import 'updater.dart' show lastWindowsUpdateFailure;
import 'update_controller.dart';
import 'config_applier.dart';
import 'deployment_store.dart';
import 'geodata.dart';
import 'recovery_barrier.dart';
import 'rule_prefetch.dart';
import 'runtime_facts.dart';
import 'session_coordinator.dart';
import 'settings.dart';
import '../l10n/l10n.dart';

/// App-wide state, exposed to the UI through Riverpod (`appStateProvider`).
class AppState extends ChangeNotifier {
  AppState._(
    this.db,
    this.repo,
    this.core,
    this.applier,
    this.settings,
    this.dataDir, [
    TunService? tunService,
    this._ndisInstalledCheck,
    this._tunSupportedOverride,
    SessionCoordinator? session,
    this.tunLeaseRenewIntervalOverride,
  ])  : tunService = tunService ?? const TunService(),
        _sessionOverride = session;

  static Future<AppState> open() async {
    // --demo (app/demo.dart): a temporary folder and an in-memory database,
    // never the user's own.
    final dir = demoMode ? await Directory.systemTemp.createTemp('mimox-demo') : await getApplicationSupportDirectory();
    final db = AppDb(demoMode ? NativeDatabase.memory() : driftDatabase(name: 'mimox'));
    final core = CoreController.create();
    final repo = ProfileRepo(db, dir, validator: core.validate);
    final settings = AppSettings(await SharedPreferences.getInstance());
    final s = AppState._(db, repo, core, ConfigApplier(repo, core, dir), settings, dir);
    await ensureGeodata(mihomoHome(s));
    await s._init();
    return s;
  }

  @visibleForTesting
  static Future<AppState> openForTest({
    required AppDb db,
    required CoreController core,
    required SharedPreferences prefs,
    required Directory dataDir,
    TunService? tunService,
    Future<bool> Function()? ndisInstalledCheck,
    bool? tunSupportedOverride,
    SessionCoordinator? session,
    Duration? tunLeaseRenewIntervalOverride,
  }) async {
    final repo = ProfileRepo(db, dataDir, validator: core.validate);
    final settings = AppSettings(prefs);
    final s = AppState._(
      db,
      repo,
      core,
      ConfigApplier(repo, core, dataDir),
      settings,
      dataDir,
      tunService,
      ndisInstalledCheck,
      tunSupportedOverride,
      session,
      tunLeaseRenewIntervalOverride,
    );
    await s._init(checkUpdateNotice: false);
    return s;
  }

  final AppDb db;
  final ProfileRepo repo;
  final CoreController core;
  final ConfigApplier applier;
  final AppSettings settings;
  final Directory dataDir;

  List<Profile> profiles = const [];
  int? libraryId;
  Profile? active;

  CoreStatus status = CoreStatus.idle;

  /// Last failure, with the SPEC §3.9 layer it came from.
  String? lastError;
  List<String> lastWarnings = const [];

  /// Exact deployment currently confirmed serving in the core (R1 / runtime-contract §4).
  ActiveDeployment? activeDeployment;

  /// Last system proxy reconciliation/mutation report (R3).
  SystemProxyResult? lastSystemProxyResult;

  /// Unified read-only projection of observed runtime facts (runtime-contract §3).
  RuntimeFactsSnapshot runtimeFacts = RuntimeFactsSnapshot.initial();

  final SessionCoordinator? _sessionOverride;

  /// Single-writer user-mode session coordinator & durable journal (M3 / R4).
  late final SessionCoordinator session = _sessionOverride ?? SessionCoordinator(dataDir: dataDir);

  /// Durable fail-closed recovery barrier (P1-04).
  late final RecoveryBarrier recoveryBarrier = RecoveryBarrier(dataDir);

  /// Durable active deployment store across restarts/crashes (P1-01).
  late final DeploymentStore deploymentStore = DeploymentStore(dataDir);

  /// Currently active recovery barrier record when recovery is unverified (P1-04).
  RecoveryBarrierRecord? activeRecoveryBarrier;

  /// Latest persisted deployment record (P1-01).
  PersistedDeploymentRecord? persistedDeployment;

  /// Optional test hook invoked on every deployment state-machine phase change.
  @visibleForTesting
  void Function(DeploymentPhase phase)? onDeploymentPhase;

  int _opSeq = 0;
  int _cmdReqSeq = 0;

  String _nextOpId() => 'op-${++_opSeq}';

  /// Single authoritative deployment state machine enforcing legal phase
  /// transitions, recovery verification gates, and generation fencing (AUD-10).
  final deploymentStateMachine = DeploymentStateMachine();

  List<DeploymentTransitionRecord> get deploymentTransitions => deploymentStateMachine.history;

  /// Recomputes [runtimeFacts] from the latest confirmed per-resource facts.
  /// All [DeploymentPhase] mutations are strictly enforced through
  /// [deploymentStateMachine] with explicit proofs (AUD-10 / F4-10); illegal
  /// transitions, missing proofs, or stale generations are rejected and
  /// [SessionOutcome.active] is NEVER emitted unless [deploymentStateMachine.phase]
  /// is [DeploymentPhase.active].
  void _updateRuntimeFacts({
    ResourceFact? coreFact,
    ResourceFact? xrayFact,
    ResourceFact? localProxyFact,
    ResourceFact? systemProxyFact,
    ResourceFact? takeoverFact,
    List<StructuredRuntimeError>? errors,
    RollbackEvidence? lastRollback,
    bool clearRollback = false,
    bool clearConfirmed = false,
    bool recovering = false,
    bool? recoveryRequired,
    DeploymentPhase? deploymentPhase,
    RecoveryVerificationStatus? recoveryStatus,
    String? activeOperationId,
    bool clearOperation = false,
    String phaseSource = 'runtime_facts',
    String phaseReason = 'recompute',
    int? phaseGeneration,
    bool recoveryVerified = false,
    RecoveryVerificationProof? recoveryProof,
    DeploymentActivationProof? activationProof,
  }) {
    final nextCore = coreFact ?? runtimeFacts.core;
    final nextXray = xrayFact ?? runtimeFacts.xray;
    final nextLocal = localProxyFact ?? runtimeFacts.localProxy;
    final nextSys = systemProxyFact ?? runtimeFacts.systemProxy;
    final nextTakeover = takeoverFact ?? runtimeFacts.takeover;
    final nextErrors = errors ?? runtimeFacts.errors;
    final needsRecovery = recoveryRequired ?? (activeRecoveryBarrier != null);
    final nextOutcome = RuntimeFactsSnapshot.deriveOutcome(
      core: nextCore,
      xray: nextXray,
      localProxy: nextLocal,
      systemProxy: nextSys,
      takeover: nextTakeover,
      recovering: recovering,
      recoveryRequired: needsRecovery,
      hasError: nextErrors.isNotEmpty,
    );
    final requestedPhase = needsRecovery
        ? DeploymentPhase.recoveryRequired
        : (deploymentPhase ?? RuntimeFactsSnapshot.phaseForOutcome(nextOutcome));

    // Only synthesize an activation proof if all observed runtime facts prove
    // Active health AND we hold an activeDeployment with valid identity!
    DeploymentActivationProof? effectiveActivationProof = activationProof;
    if (effectiveActivationProof == null &&
        requestedPhase == DeploymentPhase.active &&
        !needsRecovery &&
        nextOutcome == SessionOutcome.active &&
        nextCore.observed == ResourceState.on &&
        nextErrors.isEmpty &&
        activeDeployment != null) {
      effectiveActivationProof = DeploymentActivationProof(
        generation: phaseGeneration ?? session.generation,
        deploymentId: activeDeployment!.deploymentId,
        coreInstanceId: activeDeployment!.coreInstanceId ?? core.instanceId,
        configHash: activeDeployment!.contentHash,
        source: phaseSource,
        verifiedAtMs: DateTime.now().millisecondsSinceEpoch,
        coreOn: nextCore.observed == ResourceState.on,
        allRequestedResourcesOn: nextOutcome == SessionOutcome.active,
      );
    }

    deploymentStateMachine.transition(
      requestedPhase,
      source: phaseSource,
      reason: phaseReason,
      generation: phaseGeneration,
      recoveryVerified: recoveryVerified,
      recoveryProof: recoveryProof,
      activationProof: effectiveActivationProof,
    );
    final effectivePhase = deploymentStateMachine.phase;
    // F4-10-D: Outcome MUST stay strictly consistent with effectivePhase!
    // Never emit SessionOutcome.active when FSM rejected transitioning to Active.
    final effectiveOutcome = switch (effectivePhase) {
      DeploymentPhase.recoveryRequired => SessionOutcome.recoveryRequired,
      DeploymentPhase.active =>
        nextOutcome == SessionOutcome.active ? SessionOutcome.active : SessionOutcome.degraded,
      DeploymentPhase.degraded => SessionOutcome.degraded,
      DeploymentPhase.idle => SessionOutcome.idle,
      DeploymentPhase.preparing ||
      DeploymentPhase.applying ||
      DeploymentPhase.verifying ||
      DeploymentPhase.recovering =>
        SessionOutcome.recovering,
    };
    runtimeFacts = runtimeFacts.copyWith(
      outcome: effectiveOutcome,
      deploymentPhase: effectivePhase,
      recoveryStatus: recoveryStatus,
      selectedProfileId: active?.id,
      confirmedProfileId: clearConfirmed ? null : activeDeployment?.profileId,
      confirmedDeploymentId: clearConfirmed ? null : activeDeployment?.deploymentId,
      confirmedPlanId: clearConfirmed ? null : activeDeployment?.planId,
      catalogEpoch: session.catalogEpoch,
      generation: session.generation,
      activeOperationId: activeOperationId,
      clearOperation: clearOperation,
      core: nextCore,
      xray: nextXray,
      localProxy: nextLocal,
      systemProxy: nextSys,
      takeover: nextTakeover,
      errors: nextErrors,
      lastRollback: lastRollback,
      clearRollback: clearRollback,
      clearConfirmed: clearConfirmed,
    );
  }

  /// Result of the last successful generation (name ↔ node id mapping).
  GenResult? gen;
  MihomoApi? api;
  List<ProxyGroup> groups = const [];
  Map<String, int> delays = {};
  final testing = <String>{};
  Traffic traffic = const Traffic(0, 0);

  /// Last 60 samples for the rate chart (F-MON-1).
  final trafficHistory = <Traffic>[];

  /// Node rows of the running config, by generated name (stale / remark / ids).
  Map<String, Node> nodeByName = {};
  StreamSubscription<Traffic>? _trafficSub;
  StreamSubscription<LogLine>? _logSub;
  Timer? _statsTimer;
  Timer? _lightweightTimer;

  /// True while the Flutter UI is hidden/paused in the background.
  /// Live traffic/log/stats streams are paused so the OS can freeze the UI
  /// process with zero CPU wakeups.
  bool uiBackground = false;

  /// Test hooks for Android lightweight background mode.
  @visibleForTesting
  Duration? lightweightDelayOverride;
  @visibleForTesting
  Future<bool> Function()? onLightweightExit;
  @visibleForTesting
  bool get liveStreamsActive => _trafficSub != null || _logSub != null || _statsTimer != null;

  /// Recent core log lines (ring buffer, max 500) for F-SET-10 diagnostics,
  /// plus bounded-buffer drop counters (ARCHITECTURE §6 / Q3).
  final recentLogs = <LogLine>[];
  static const _maxRecentLogs = 500;
  int droppedLogLines = 0;
  int droppedTrafficSamples = 0;

  /// Session totals and live connections (docs/M3.2.md R3).
  NetStats stats = NetStats.zero;
  StreamSubscription<CoreStatus>? _statusSub;
  Timer? _autoUpdate;
  bool _shuttingDown = false;
  bool _disposed = false;
  bool _dbClosed = false;
  Future<void>? _shutdownFuture;
  final Set<Future<void>> _pendingLifecycleTasks = <Future<void>>{};

  void _trackLifecycleTask(Future<void> task) {
    final tracked = task.catchError((_) {});
    _pendingLifecycleTasks.add(tracked);
    unawaited(tracked.whenComplete(() => _pendingLifecycleTasks.remove(tracked)));
  }

  bool get isShuttingDown => _shuttingDown;

  bool busy = false;

  bool get running => status.state == CoreState.running;

  Future<void> _activateAndroidRestoreBarrier(List<StructuredRuntimeError> errors) async {
    if (core is! AndroidCore) return;
    try {
      await (core as AndroidCore).setRestoreBarrier(true);
    } catch (e) {
      errors.add(StructuredRuntimeError(
        stage: 'recovery',
        resource: 'restore',
        code: 'ANDROID_BARRIER_FAILED',
        message: 'Failed to activate Android native restore barrier: $e',
        userAction: 'verify_recovery',
      ));
    }
  }

  Future<void> _init({bool checkUpdateNotice = true}) async {
    final recoveryErrors = <StructuredRuntimeError>[];

    // F4-01: Establish core status subscription AND actively query an
    // authoritative initial core state snapshot BEFORE any startup recovery
    // decision runs! Never treat uninitialized/unknown/unbound state as IDLE.
    _statusSub = core.status.listen(_onStatus);
    final initialCore = await core.initializeState();
    if (initialCore.instanceId != null && initialCore.generation != null) {
      _lastHostInstanceId = initialCore.instanceId;
      _lastHostGeneration = initialCore.generation!;
    }
    status = initialCore;
    if (initialCore.state == CoreState.unknown || !initialCore.initialized) {
      final msg = initialCore.error ?? 'initial core state is unknown';
      activeRecoveryBarrier = await recoveryBarrier.activate(
        reason: 'CORE_STATE_UNKNOWN',
        message: msg,
        source: 'startup_recovery',
      );
      lastError = msg;
      recoveryErrors.add(StructuredRuntimeError(
        stage: 'recovery',
        resource: 'core',
        code: 'CORE_STATE_UNKNOWN',
        message: msg,
        userAction: 'verify_recovery',
      ));
      await _activateAndroidRestoreBarrier(recoveryErrors);
    }

    // M5 / P1-04: complete or roll back any backup restore interrupted by a crash
    // before reading profiles or starting background tasks. Never drop a recovery
    // barrier when journal integrity or verification fails!
    try {
      final report = await recoverInterruptedRestoreDetailed(
        db: db,
        dataDir: dataDir,
        mihomoHome: mihomoHome(this),
        settings: settings,
        verifySystemState: _verifyRuntimeCleanForRestore,
      );
      if (report.needsRecovery) {
        activeRecoveryBarrier = report.barrier ?? await recoveryBarrier.read();
        lastError = tr('存在未完成的恢复，必须先验证并修复：{0}', [report.message ?? report.reason ?? 'unknown']);
        recoveryErrors.add(StructuredRuntimeError(
          stage: 'recovery',
          resource: 'restore',
          code: report.reason ?? 'RECOVERY_REQUIRED',
          message: lastError!,
          userAction: 'verify_recovery',
        ));
        await _activateAndroidRestoreBarrier(recoveryErrors);
      }
    } catch (e) {
      activeRecoveryBarrier = await recoveryBarrier.activate(
        reason: 'RESTORE_RECOVERY_FAILED',
        message: '$e',
        source: 'startup_recovery',
      );
      lastError = tr('恢复中断的备份失败：{0}', ['$e']);
      recoveryErrors.add(StructuredRuntimeError(
        stage: 'recovery',
        resource: 'restore',
        code: 'RESTORE_RECOVERY_FAILED',
        message: lastError!,
        userAction: 'verify_recovery',
      ));
      await _activateAndroidRestoreBarrier(recoveryErrors);
    }
    await session.open();
    if (session.journalCorrupt) {
      final msg = session.journalCorruptionReason ?? 'session journal corrupt';
      activeRecoveryBarrier = await recoveryBarrier.activate(
        reason: 'SESSION_JOURNAL_CORRUPT',
        message: msg,
        source: 'startup_recovery',
        journalPath: session.journalFilePath,
      );
      lastError = msg;
      recoveryErrors.add(StructuredRuntimeError(
        stage: 'recovery',
        resource: 'session',
        code: 'SESSION_JOURNAL_CORRUPT',
        message: msg,
        userAction: 'verify_recovery',
      ));
      // F4-06 Root Cause B: immediately lock Android native restore barrier on corrupt journal!
      await _activateAndroidRestoreBarrier(recoveryErrors);
    }
    final meta = await repo.catalogMeta();
    if (!session.journalCorrupt && session.catalogEpoch != meta.catalogEpoch) {
      await session.advanceCatalogEpoch(meta.catalogEpoch);
    }
    // A receipt left behind means the last run crashed with the proxy set, OR
    // a persisted ActiveDeployment record exists from before a restart/crash (P1-01 / R3).
    libraryId = await repo.libraryId();
    await refreshProfiles();
    if (active == null && libraryId != null) {
      await repo.setActive(libraryId!);
      await refreshProfiles();
    }
    await _reconcilePersistedDeploymentOnStartup(recoveryErrors);
    activeRecoveryBarrier ??= await recoveryBarrier.read();
    _updateRuntimeFacts(
      errors: recoveryErrors.isNotEmpty
          ? [
              ...runtimeFacts.errors.where((e) => !recoveryErrors.any((r) => r.code == e.code && r.message == e.message)),
              ...recoveryErrors,
            ]
          : null,
      recoveryRequired: activeRecoveryBarrier != null,
    );
    if (session.pendingRecovery != null && activeRecoveryBarrier == null) {
      await session.completeStartupRecovery(
        runtimeFacts,
        confirmedDeploymentId: activeDeployment?.deploymentId,
      );
    }
    // Windows: say so when the last in-app update did not go through (the
    // old version is running again).
    if (checkUpdateNotice && Platform.isWindows && !demoMode) {
      unawaited(() async {
        try {
          final dir = Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}updates');
          final why = await lastWindowsUpdateFailure(dir);
          if (why == null) return;
          await Future<void>.delayed(const Duration(seconds: 3));
          _notices.add(tr('上次更新没有完成（{0}）。可以再点一次更新，或到 GitHub 下载安装包。', [why]));
        } catch (_) {}
      }());
    }
    if (checkUpdateNotice) {
      _autoUpdate = Timer.periodic(const Duration(minutes: 15), (_) => runAutoUpdate());
      unawaited(Future<void>.delayed(const Duration(seconds: 5), runAutoUpdate));
    }
  }

  /// Reconciles any persisted [PersistedDeploymentRecord] against live OS/core
  /// state on startup (P1-01):
  /// 1. Read persisted deployment record.
  /// 2. Check integrity & version (corrupt -> Recovery Required, never delete).
  /// 3. Check actual core instance & config hash.
  /// 4. Check system proxy state.
  /// 5. Check TUN state.
  /// 6. Check process filter state.
  /// 7. Restore as `Active` ONLY when all necessary conditions are proven;
  ///    otherwise enter `Recovery Required` or `Degraded` or clean `Idle`.
  Future<void> _reconcilePersistedDeploymentOnStartup(List<StructuredRuntimeError> recoveryErrors) async {
    final loaded = await deploymentStore.read();

    // F4-01: If initial core state could not be confirmed (unknown / unbound /
    // query timeout), NEVER treat core as stopped, NEVER clear DeploymentStore,
    // and NEVER enter Active or Idle!
    if (status.state == CoreState.unknown ||
        core.lifecycleState == CoreLifecycleState.unknown ||
        core.lifecycleState == CoreLifecycleState.uninitialized) {
      if (loaded.status == DeploymentLoadStatus.valid) {
        persistedDeployment = loaded.record;
      }
      final msg = status.error ?? 'initial core state is unknown';
      activeRecoveryBarrier ??= await recoveryBarrier.activate(
        reason: 'CORE_STATE_UNKNOWN',
        message: msg,
        source: 'startup_recovery',
      );
      await _activateAndroidRestoreBarrier(recoveryErrors);
      _updateRuntimeFacts(
        coreFact: ResourceFact(
          resource: 'core',
          requested: loaded.status == DeploymentLoadStatus.valid,
          observed: ResourceState.unknown,
          source: 'startup_state_unknown',
          reason: msg,
        ),
        errors: recoveryErrors,
        recoveryRequired: true,
        deploymentPhase: DeploymentPhase.recoveryRequired,
        recoveryStatus: RecoveryVerificationStatus.recoveryRequired,
      );
      return;
    }

    if (loaded.status == DeploymentLoadStatus.corrupt) {
      lastError = tr('持久化部署记录已损坏，需要恢复验证');
      activeRecoveryBarrier = await recoveryBarrier.activate(
        reason: 'DEPLOYMENT_RECORD_CORRUPT',
        message: loaded.error ?? lastError!,
        source: 'startup_recovery',
        journalPath: loaded.filePath,
      );
      await _activateAndroidRestoreBarrier(recoveryErrors);
      recoveryErrors.add(StructuredRuntimeError(
        stage: 'recovery',
        resource: 'deployment',
        code: 'DEPLOYMENT_RECORD_CORRUPT',
        message: lastError!,
        userAction: 'verify_recovery',
      ));
      _updateRuntimeFacts(
        errors: recoveryErrors,
        recoveryRequired: true,
        deploymentPhase: DeploymentPhase.recoveryRequired,
      );
      return;
    }

    if (loaded.status == DeploymentLoadStatus.missing) {
      // No persisted deployment record: reconcile any leftover sysproxy receipt first.
      await _reconcileStaleSysproxy(recoveryErrors);
      if (core.isRunning) {
        // Core is running without any persisted deployment record: NEVER assume Active!
        lastError = tr('检测到未登记的运行中内核，请先重新连接或停止');
        _updateRuntimeFacts(
          coreFact: const ResourceFact(
            resource: 'core',
            requested: false,
            observed: ResourceState.unknown,
            source: 'startup_untracked_core',
          ),
          localProxyFact: const ResourceFact(
            resource: 'localProxy',
            requested: false,
            observed: ResourceState.unknown,
            source: 'startup_untracked_core',
          ),
          errors: [
            ...runtimeFacts.errors,
            StructuredRuntimeError(
              stage: 'recovery',
              resource: 'core',
              code: 'UNTRACKED_CORE_RUNNING',
              message: lastError!,
              userAction: 'reconnect',
            ),
          ],
          deploymentPhase: DeploymentPhase.degraded,
        );
      }
      return;
    }

    final rec = loaded.record!;
    persistedDeployment = rec;

    // Case A: Crash occurred mid-deployment (non-active phase on disk).
    final interruptedMidDeploy = rec.phase == DeploymentPhase.preparing ||
        rec.phase == DeploymentPhase.applying ||
        rec.phase == DeploymentPhase.verifying ||
        rec.phase == DeploymentPhase.recovering ||
        rec.phase == DeploymentPhase.recoveryRequired;

    if (interruptedMidDeploy) {
      _setDeploymentPhase(DeploymentPhase.recovering);
      if (core.isRunning) {
        lastError = tr('上次部署在完成前中断，需要恢复验证');
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'DEPLOYMENT_INTERRUPTED',
          message: 'deployment ${rec.deploymentId} interrupted in phase ${rec.phase.name} while core is running',
          source: 'startup_recovery',
          details: {'deploymentId': rec.deploymentId, 'phase': rec.phase.name},
        );
        await _activateAndroidRestoreBarrier(recoveryErrors);
        recoveryErrors.add(StructuredRuntimeError(
          stage: 'recovery',
          resource: 'deployment',
          code: 'DEPLOYMENT_INTERRUPTED',
          message: lastError!,
          userAction: 'verify_recovery',
        ));
        await deploymentStore.save(rec.copyWith(phase: DeploymentPhase.recoveryRequired));
        _updateRuntimeFacts(
          coreFact: const ResourceFact(
            resource: 'core',
            requested: true,
            observed: ResourceState.unknown,
            source: 'startup_interrupted_deploy',
          ),
          errors: recoveryErrors,
          recoveryRequired: true,
          deploymentPhase: DeploymentPhase.recoveryRequired,
        );
        return;
      }
      // Core is NOT running: attempt clean recovery of sysproxy & TUN.
      final sysClean = await _reconcileStaleSysproxy(recoveryErrors);
      final tunClean = await _recoverOrphanTunOnStartup(rec, recoveryErrors);
      if (sysClean && tunClean && activeRecoveryBarrier == null) {
        await deploymentStore.clear();
        persistedDeployment = null;
        _setDeploymentPhase(DeploymentPhase.idle);
      } else {
        await deploymentStore.save(rec.copyWith(
          phase: activeRecoveryBarrier != null ? DeploymentPhase.recoveryRequired : DeploymentPhase.degraded,
        ));
      }
      return;
    }

    // Case B: Persisted record was `active` or `degraded` — verify ALL resources!
    final coreRunning = core.isRunning;
    if (!coreRunning) {
      // Process was force-killed and core exited too: recover sysproxy + TUN cleanly.
      _setDeploymentPhase(DeploymentPhase.recovering);
      final sysClean = await _reconcileStaleSysproxy(recoveryErrors);
      final tunClean = await _recoverOrphanTunOnStartup(rec, recoveryErrors);
      if (sysClean && tunClean && activeRecoveryBarrier == null) {
        await deploymentStore.clear();
        persistedDeployment = null;
        _updateRuntimeFacts(
          coreFact: const ResourceFact(resource: 'core', requested: false, observed: ResourceState.off, source: 'startup_recovered'),
          xrayFact: const ResourceFact(resource: 'xray', requested: false, observed: ResourceState.off, source: 'startup_recovered'),
          localProxyFact: const ResourceFact(resource: 'localProxy', requested: false, observed: ResourceState.off, source: 'startup_recovered'),
          takeoverFact: const ResourceFact(resource: 'takeover', requested: false, observed: ResourceState.off, source: 'startup_recovered'),
          clearConfirmed: true,
          deploymentPhase: DeploymentPhase.idle,
        );
      } else {
        await deploymentStore.save(rec.copyWith(
          phase: activeRecoveryBarrier != null ? DeploymentPhase.recoveryRequired : DeploymentPhase.degraded,
        ));
      }
      return;
    }

    // Core IS running — perform strict AUD-01 evidence verification across ALL 11 checks!
    final mismatches = <String>[];
    var identityFailed = false;
    var ownershipUnknown = false;

    // 1 & 2. Deployment ID & Core instance identity check (missing coreInstanceId is FAIL, never skipped!)
    if (rec.deploymentId.isEmpty) {
      identityFailed = true;
      mismatches.add('persisted deploymentId missing');
    }
    if (rec.coreInstanceId == null || rec.coreInstanceId!.isEmpty) {
      identityFailed = true;
      mismatches.add('persisted coreInstanceId missing');
    } else if (core.instanceId == null || core.instanceId!.isEmpty || core.instanceId != rec.coreInstanceId) {
      identityFailed = true;
      mismatches.add('core instance mismatch (expected ${rec.coreInstanceId}, got ${core.instanceId})');
    }

    // 3 & 4. Applied config path existence & SHA-256 digest check (missing configRelPath is FAIL, never skipped!)
    String? verifiedYaml;
    if (rec.configRelPath == null || rec.configRelPath!.isEmpty) {
      identityFailed = true;
      mismatches.add('persisted configRelPath missing');
    } else {
      final f = File('${dataDir.path}/${rec.configRelPath}');
      if (await f.exists()) {
        final content = await f.readAsString();
        final actualHash = sha256.convert(utf8.encode(content)).toString();
        if (actualHash == rec.contentHash) {
          verifiedYaml = content;
        } else {
          identityFailed = true;
          mismatches.add('applied config hash mismatch');
        }
      } else {
        identityFailed = true;
        mismatches.add('applied config file missing (${rec.configRelPath})');
      }
    }

    // 5. Catalog epoch strict comparison against current DB catalogEpoch
    final currentEpoch = session.catalogEpoch;
    if (rec.catalogEpoch == null || rec.catalogEpoch!.isEmpty) {
      identityFailed = true;
      mismatches.add('persisted catalogEpoch missing');
    } else if (rec.catalogEpoch != currentEpoch) {
      identityFailed = true;
      mismatches.add('catalogEpoch mismatch (persisted ${rec.catalogEpoch} != current $currentEpoch)');
    }

    // 11. Core instance health verification
    if (!identityFailed) {
      final health = await core.verifyHealth(
        expectedInstanceId: rec.coreInstanceId,
        expectedDeploymentId: rec.deploymentId,
        expectedConfigHash: rec.contentHash,
      );
      if (!health.healthy) {
        identityFailed = true;
        mismatches.add('core health verification failed: ${health.error ?? 'unhealthy'}');
      }
    }

    // 4. System proxy consistency check
    ResourceFact sysFact = const ResourceFact(
      resource: 'systemProxy',
      requested: false,
      observed: ResourceState.off,
      source: 'startup_verify',
    );
    if (core.supportsSystemProxy) {
      final insp = await core.inspectSystemProxy();
      lastSystemProxyResult = insp;
      final owned = insp.classification == 'matches_applied' ||
          insp.classification == 'provable_intermediate' ||
          insp.status == 'provable_owned' ||
          insp.status == 'ok';
      final cleanOff = insp.status == 'noop' ||
          insp.status == 'already_original' ||
          insp.classification == 'none' ||
          insp.classification == 'matches_original';
      if (rec.sysproxyRequested) {
        if (owned) {
          _sysProxyPort = rec.sysproxyPort ?? rec.mixedPort;
          sysFact = const ResourceFact(
            resource: 'systemProxy',
            requested: true,
            observed: ResourceState.on,
            source: 'startup_verify',
          );
        } else {
          mismatches.add('sysproxy inconsistent (status=${insp.status}, class=${insp.classification})');
          sysFact = ResourceFact(
            resource: 'systemProxy',
            requested: true,
            observed: ResourceState.unknown,
            source: 'startup_verify',
            reason: 'sysproxy ${insp.classification}',
            userAction: insp.preservedExternal ? 'repair_sysproxy' : null,
          );
        }
      } else {
        if (cleanOff) {
          sysFact = const ResourceFact(
            resource: 'systemProxy',
            requested: false,
            observed: ResourceState.off,
            source: 'startup_verify',
          );
        } else {
          mismatches.add('unexpected sysproxy active (status=${insp.status}, class=${insp.classification})');
          sysFact = ResourceFact(
            resource: 'systemProxy',
            requested: false,
            observed: ResourceState.unknown,
            source: 'startup_verify',
            reason: 'sysproxy ${insp.classification}',
          );
        }
      }
    }

    // 6, 7, 8, 9, 10. TUN owner, leaseId, deploymentId, processFilterHash, stack, IPv6 strict check
    ResourceFact takeoverFact = const ResourceFact(
      resource: 'takeover',
      requested: false,
      observed: ResourceState.off,
      source: 'startup_verify',
    );
    if (_tunSupported && !demoMode) {
      try {
        tunStatus = await tunService.status();
      } catch (e) {
        tunStatus = TunStatus(installed: false, error: '$e');
      }
      final wantTun = rec.tunMode == 'tun';
      final wantProxify = rec.tunMode == 'proxify';
      if (wantTun || wantProxify) {
        if (!tunStatus.installed) {
          mismatches.add('TUN service not installed (want ${rec.tunMode})');
        } else if (!tunStatus.ownershipProvable) {
          // Legacy v5 service cannot prove ownership: NEVER claim Active, NEVER stop!
          ownershipUnknown = true;
          mismatches.add('TUN service v${tunStatus.version} does not support ownership verification');
        } else {
          final modeOk = wantTun
              ? (tunStatus.running && !tunStatus.only)
              : (tunStatus.proxify || (tunStatus.running && tunStatus.only));
          final depOk = tunStatus.deploymentId != null &&
              tunStatus.deploymentId!.isNotEmpty &&
              tunStatus.deploymentId == rec.deploymentId;
          final coreInstOk = (rec.coreInstanceId == null || rec.coreInstanceId!.isEmpty) ||
              (tunStatus.coreInstanceId != null &&
                  tunStatus.coreInstanceId!.isNotEmpty &&
                  tunStatus.coreInstanceId == rec.coreInstanceId);
          final cfgHashOk = tunStatus.configHash != null &&
              tunStatus.configHash!.isNotEmpty &&
              tunStatus.configHash == rec.contentHash;
          final genOk = tunStatus.generation > 0;
          final ownerOk = rec.tunOwner != null &&
              rec.tunOwner!.isNotEmpty &&
              tunStatus.owner != null &&
              tunStatus.owner == rec.tunOwner;
          final leaseOk = rec.tunLeaseId != null &&
              rec.tunLeaseId!.isNotEmpty &&
              tunStatus.leaseId != null &&
              tunStatus.leaseId == rec.tunLeaseId;
          final wantStack = rec.tunStack ?? 'mixed';
          final stackOk = !wantTun || (tunStatus.stack != null && tunStatus.stack == wantStack);
          final ipv6Ok = !wantTun || (tunStatus.ipv6 == rec.tunIpv6);
          final rulesCountOk = !rec.processFilterEnabled || tunStatus.rules == rec.processFilterRuleCount;
          final rulesHashOk = !rec.processFilterEnabled ||
              (rec.processFilterHash != null &&
                  rec.processFilterHash!.isNotEmpty &&
                  tunStatus.rulesHash != null &&
                  tunStatus.rulesHash == rec.processFilterHash);

          if (!modeOk) mismatches.add('TUN/proxify mode mismatch (want ${rec.tunMode})');
          if (!depOk) {
            identityFailed = true;
            mismatches.add('TUN deploymentId mismatch (${tunStatus.deploymentId} != ${rec.deploymentId})');
          }
          if (!coreInstOk) {
            identityFailed = true;
            mismatches.add('TUN coreInstanceId mismatch (${tunStatus.coreInstanceId} != ${rec.coreInstanceId})');
          }
          if (!cfgHashOk) {
            identityFailed = true;
            mismatches.add('TUN configHash mismatch (${tunStatus.configHash} != ${rec.contentHash})');
          }
          if (!genOk) {
            identityFailed = true;
            mismatches.add('TUN generation missing or zero (${tunStatus.generation})');
          }
          if (!ownerOk) {
            ownershipUnknown = true;
            mismatches.add('TUN owner mismatch (${tunStatus.owner} != ${rec.tunOwner})');
          }
          if (!leaseOk) {
            ownershipUnknown = true;
            mismatches.add('TUN leaseId mismatch (${tunStatus.leaseId} != ${rec.tunLeaseId})');
          }
          if (!stackOk) mismatches.add('TUN stack mismatch (${tunStatus.stack} != $wantStack)');
          if (!ipv6Ok) mismatches.add('TUN ipv6 mismatch (${tunStatus.ipv6} != ${rec.tunIpv6})');
          if (!rulesCountOk) mismatches.add('process filter rule count mismatch (${tunStatus.rules} != ${rec.processFilterRuleCount})');
          if (!rulesHashOk) {
            mismatches.add('process filter rule hash mismatch (${tunStatus.rulesHash} != ${rec.processFilterHash})');
          }

          if (modeOk &&
              depOk &&
              coreInstOk &&
              cfgHashOk &&
              genOk &&
              ownerOk &&
              leaseOk &&
              stackOk &&
              ipv6Ok &&
              rulesCountOk &&
              rulesHashOk) {
            takeoverFact = const ResourceFact(
              resource: 'takeover',
              requested: true,
              observed: ResourceState.on,
              source: 'startup_verify',
            );
          } else {
            takeoverFact = ResourceFact(
              resource: 'takeover',
              requested: true,
              observed: ResourceState.unknown,
              source: 'startup_verify',
              reason: mismatches.last,
            );
          }
        }
        if (mismatches.isNotEmpty && takeoverFact.observed != ResourceState.unknown) {
          takeoverFact = ResourceFact(
            resource: 'takeover',
            requested: true,
            observed: ResourceState.unknown,
            source: 'startup_verify',
            reason: mismatches.last,
          );
        }
      } else if (tunStatus.running || tunStatus.proxify) {
        if (!tunStatus.ownershipProvable ||
            (tunStatus.owner != null && tunStatus.owner != session.scope) ||
            (tunStatus.leaseId != null && tunStatus.leaseId != session.instanceId)) {
          ownershipUnknown = true;
          mismatches.add('unowned or foreign TUN/proxify running (owner=${tunStatus.owner}, lease=${tunStatus.leaseId})');
        } else {
          mismatches.add('unexpected TUN/proxify running');
        }
        takeoverFact = ResourceFact(
          resource: 'takeover',
          requested: false,
          observed: ResourceState.unknown,
          source: 'startup_verify',
          reason: mismatches.last,
        );
      }
    }

    // 6. Immutable deployment snapshot check (AUD-09): startup recovery MUST
    // restore from the persisted immutable snapshot of deployed config A, NEVER
    // by recompiling mutable DB profile B!
    final snap = rec.deploymentSnapshot;
    if (snap == null) {
      identityFailed = true;
      mismatches.add('immutable deployment snapshot missing');
    } else if (snap.snapshotVersion != ImmutableDeploymentSnapshot.currentVersion) {
      identityFailed = true;
      mismatches.add('incompatible deployment snapshot version ${snap.snapshotVersion}');
    } else if (snap.generatorVersion != planGeneratorVersion) {
      identityFailed = true;
      mismatches.add('incompatible generator version ${snap.generatorVersion}');
    } else if (snap.profileId != rec.profileId ||
        snap.catalogEpoch != rec.catalogEpoch ||
        snap.deployedConfigHash != rec.contentHash ||
        snap.managed.mixedPort != rec.mixedPort ||
        (rec.planId != null && snap.planId != rec.planId)) {
      identityFailed = true;
      mismatches.add('immutable deployment snapshot metadata mismatch');
    }

    // 7. Decide final startup state: Verified Active ONLY if every check passed
    // AND this restarted instance proves & reacquires durable Session + TUN ownership (F4-04)!
    if (mismatches.isEmpty && activeRecoveryBarrier == null && snap != null) {
      final reclaim = await session.reacquireOwnershipForActiveDeployment(
        deploymentId: rec.deploymentId,
      );
      if (!reclaim.claimed) {
        final reason = reclaim.error ?? 'cannot reacquire session ownership';
        lastError = tr('无法重新获取会话所有权：{0}', [reason]);
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'SESSION_OWNERSHIP_CONFLICT',
          message: reason,
          source: 'startup_recovery',
          details: {'deploymentId': rec.deploymentId, 'error': reason},
        );
        await _activateAndroidRestoreBarrier(recoveryErrors);
        recoveryErrors.add(StructuredRuntimeError(
          stage: 'recovery',
          resource: 'session',
          code: 'SESSION_OWNERSHIP_CONFLICT',
          message: lastError!,
          userAction: 'verify_recovery',
        ));
        persistedDeployment = rec.copyWith(phase: DeploymentPhase.recoveryRequired);
        await deploymentStore.save(persistedDeployment!);
        _updateRuntimeFacts(
          coreFact: ResourceFact(
            resource: 'core',
            requested: true,
            observed: ResourceState.unknown,
            source: 'startup_ownership_conflict',
            reason: reason,
          ),
          localProxyFact: const ResourceFact(
            resource: 'localProxy',
            requested: true,
            observed: ResourceState.unknown,
            source: 'startup_ownership_conflict',
          ),
          systemProxyFact: sysFact,
          takeoverFact: takeoverFact,
          errors: recoveryErrors,
          recoveryRequired: true,
          deploymentPhase: DeploymentPhase.recoveryRequired,
          recoveryStatus: RecoveryVerificationStatus.ownershipUnknown,
          phaseSource: 'startup_reconcile',
          phaseReason: 'session_ownership_conflict',
        );
        onDeploymentPhase?.call(DeploymentPhase.recoveryRequired);
        return;
      }

      // F4-04-B: Rebind/renew active TUN lease immediately on restart before claiming Active!
      final wantTunOrProxify = _tunSupported && !demoMode && (rec.tunMode == 'tun' || rec.tunMode == 'proxify');
      if (wantTunOrProxify) {
        final leaseId = rec.tunLeaseId ?? session.instanceId;
        _activeTunLeaseId = leaseId;
        try {
          final renewed = await tunService.renew(
            owner: rec.tunOwner ?? session.scope,
            leaseId: leaseId,
            deploymentId: rec.deploymentId,
            generation: reclaim.generation,
            coreInstanceId: rec.coreInstanceId,
            configHash: rec.contentHash,
            leaseTtlSec: 60,
          );
          tunStatus = renewed;
          final stillActive = rec.tunMode == 'tun'
              ? (renewed.running && !renewed.only)
              : (renewed.proxify || (renewed.running && renewed.only));
          if (renewed.error != null || !stillActive) {
            final errMsg = renewed.error ?? renewed.stopped ?? 'TUN lease renewal did not confirm active capture';
            lastError = tr('恢复时 TUN 租约续约失败：{0}', [errMsg]);
            persistedDeployment = rec.copyWith(phase: DeploymentPhase.degraded);
            await deploymentStore.save(persistedDeployment!);
            _updateRuntimeFacts(
              coreFact: const ResourceFact(resource: 'core', requested: true, observed: ResourceState.on, source: 'startup_tun_renew_failed'),
              localProxyFact: const ResourceFact(resource: 'localProxy', requested: true, observed: ResourceState.on, source: 'startup_tun_renew_failed'),
              systemProxyFact: sysFact,
              takeoverFact: ResourceFact(
                resource: 'takeover',
                requested: true,
                observed: ResourceState.unknown,
                source: 'startup_tun_renew_failed',
                reason: errMsg,
              ),
              errors: [
                StructuredRuntimeError(
                  stage: 'takeover',
                  resource: 'takeover',
                  code: 'TUN_LEASE_RENEW_FAILED',
                  message: lastError!,
                  retryable: true,
                  userAction: 'reconnect',
                ),
              ],
              deploymentPhase: DeploymentPhase.degraded,
              recoveryStatus: RecoveryVerificationStatus.degraded,
              phaseSource: 'startup_reconcile',
              phaseReason: 'tun_lease_renew_failed',
            );
            onDeploymentPhase?.call(DeploymentPhase.degraded);
            return;
          }
        } catch (e) {
          lastError = tr('恢复时 TUN 租约续约失败：{0}', ['$e']);
          persistedDeployment = rec.copyWith(phase: DeploymentPhase.degraded);
          await deploymentStore.save(persistedDeployment!);
          _updateRuntimeFacts(
            coreFact: const ResourceFact(resource: 'core', requested: true, observed: ResourceState.on, source: 'startup_tun_renew_error'),
            localProxyFact: const ResourceFact(resource: 'localProxy', requested: true, observed: ResourceState.on, source: 'startup_tun_renew_error'),
            systemProxyFact: sysFact,
            takeoverFact: ResourceFact(
              resource: 'takeover',
              requested: true,
              observed: ResourceState.unknown,
              source: 'startup_tun_renew_error',
              reason: '$e',
            ),
            errors: [
              StructuredRuntimeError(
                stage: 'takeover',
                resource: 'takeover',
                code: 'TUN_LEASE_RENEW_FAILED',
                message: lastError!,
                retryable: true,
                userAction: 'reconnect',
              ),
            ],
            deploymentPhase: DeploymentPhase.degraded,
            recoveryStatus: RecoveryVerificationStatus.degraded,
            phaseSource: 'startup_reconcile',
            phaseReason: 'tun_lease_renew_error',
          );
          onDeploymentPhase?.call(DeploymentPhase.degraded);
          return;
        }
      }

      // AUD-09 / F4-09: Reconstruct ActiveDeployment & GenResult strictly from the
      // immutable deployed snapshot A (including ManagedSettings, extraListeners,
      // and selections) — NEVER recompile DB profile B or read mutable settings.managed!
      final restoredGen = snap.toRestoredGenResult(verifiedYaml!);
      gen = restoredGen;
      activeDeployment = ActiveDeployment(
        deploymentId: rec.deploymentId,
        planId: snap.planId,
        profileId: snap.profileId,
        soloNode: rec.soloNode,
        configYaml: verifiedYaml,
        contentHash: rec.contentHash,
        configRelPath: rec.configRelPath,
        configVersion: snap.profileRevision,
        coreInstanceId: rec.coreInstanceId,
        gen: restoredGen,
        managed: snap.managed,
        extraListeners: List<Map<String, Object?>>.unmodifiable(snap.extraListeners),
        selections: Map<String, String>.unmodifiable(snap.selections),
        confirmedAt: DateTime.fromMillisecondsSinceEpoch(rec.deployedAtMs),
        catalogEpoch: snap.catalogEpoch,
        snapshot: snap,
      );
      status = const CoreStatus(CoreState.running);
      connectedSince ??= DateTime.fromMillisecondsSinceEpoch(rec.deployedAtMs);
      persistedDeployment = rec.copyWith(phase: DeploymentPhase.active);
      await deploymentStore.save(persistedDeployment!);
      // Legal FSM path: idle -> recovering -> active on verified startup reconciliation (AUD-10).
      _setDeploymentPhase(
        DeploymentPhase.recovering,
        source: 'startup_reconcile',
        reason: 'verified_snapshot_restore',
        generation: reclaim.generation,
      );
      final startupProof = DeploymentActivationProof(
        generation: reclaim.generation,
        deploymentId: rec.deploymentId,
        coreInstanceId: rec.coreInstanceId,
        configHash: rec.contentHash,
        source: 'startup_reconcile',
        verifiedAtMs: DateTime.now().millisecondsSinceEpoch,
        coreOn: true,
        allRequestedResourcesOn: true,
      );
      _updateRuntimeFacts(
        coreFact: const ResourceFact(resource: 'core', requested: true, observed: ResourceState.on, source: 'startup_restored'),
        xrayFact: ResourceFact(
          resource: 'xray',
          requested: restoredGen.xrayPlugin != null,
          observed: restoredGen.xrayPlugin != null ? ResourceState.on : ResourceState.off,
          source: 'startup_restored',
        ),
        localProxyFact: const ResourceFact(resource: 'localProxy', requested: true, observed: ResourceState.on, source: 'startup_restored'),
        systemProxyFact: sysFact,
        takeoverFact: takeoverFact,
        errors: const [],
        deploymentPhase: DeploymentPhase.active,
        recoveryStatus: RecoveryVerificationStatus.verifiedActive,
        phaseSource: 'startup_reconcile',
        phaseReason: 'all_evidences_verified',
        phaseGeneration: reclaim.generation,
        activationProof: startupProof,
      );
      // F4-04: Restart durable session heartbeat and TUN lease renewal loop after verified recovery!
      session.startLeaseHeartbeat(
        expectedGeneration: reclaim.generation,
        onLeaseLost: _handleSessionLeaseLost,
      );
      if (wantTunOrProxify) {
        _startTunLeaseRenew(expectedGeneration: reclaim.generation);
      }
      onDeploymentPhase?.call(deploymentStateMachine.phase);
      return;
    }

    // State could NOT be proven consistent -> NEVER mark Active!
    final reason = mismatches.join('; ');
    lastError = tr('运行中的内核与持久化部署记录不一致：{0}', [reason]);
    if (identityFailed) {
      activeRecoveryBarrier = await recoveryBarrier.activate(
        reason: 'DEPLOYMENT_INCONSISTENT',
        message: reason,
        source: 'startup_recovery',
        details: {'deploymentId': rec.deploymentId, 'mismatches': mismatches},
      );
      await _activateAndroidRestoreBarrier(recoveryErrors);
      recoveryErrors.add(StructuredRuntimeError(
        stage: 'recovery',
        resource: 'deployment',
        code: 'DEPLOYMENT_INCONSISTENT',
        message: lastError!,
        userAction: 'verify_recovery',
      ));
      await deploymentStore.save(rec.copyWith(phase: DeploymentPhase.recoveryRequired));
      _updateRuntimeFacts(
        coreFact: ResourceFact(
          resource: 'core',
          requested: true,
          observed: ResourceState.unknown,
          source: 'startup_verify_failed',
          reason: reason,
        ),
        localProxyFact: const ResourceFact(
          resource: 'localProxy',
          requested: true,
          observed: ResourceState.unknown,
          source: 'startup_verify_failed',
        ),
        systemProxyFact: sysFact,
        takeoverFact: takeoverFact,
        errors: recoveryErrors,
        recoveryRequired: true,
        deploymentPhase: DeploymentPhase.recoveryRequired,
        recoveryStatus: ownershipUnknown
            ? RecoveryVerificationStatus.ownershipUnknown
            : RecoveryVerificationStatus.recoveryRequired,
      );
      onDeploymentPhase?.call(DeploymentPhase.recoveryRequired);
    } else if (ownershipUnknown) {
      await deploymentStore.save(rec.copyWith(phase: DeploymentPhase.degraded));
      _updateRuntimeFacts(
        coreFact: const ResourceFact(resource: 'core', requested: true, observed: ResourceState.on, source: 'startup_verify_ownership_unknown'),
        localProxyFact: const ResourceFact(resource: 'localProxy', requested: true, observed: ResourceState.on, source: 'startup_verify_ownership_unknown'),
        systemProxyFact: sysFact,
        takeoverFact: takeoverFact,
        errors: [
          StructuredRuntimeError(
            stage: 'verify',
            resource: 'takeover',
            code: 'TUN_OWNERSHIP_UNKNOWN',
            message: lastError!,
            userAction: 'reapply',
          ),
        ],
        deploymentPhase: DeploymentPhase.degraded,
        recoveryStatus: RecoveryVerificationStatus.ownershipUnknown,
      );
      onDeploymentPhase?.call(DeploymentPhase.degraded);
    } else {
      await deploymentStore.save(rec.copyWith(phase: DeploymentPhase.degraded));
      _updateRuntimeFacts(
        coreFact: const ResourceFact(resource: 'core', requested: true, observed: ResourceState.on, source: 'startup_verify_degraded'),
        localProxyFact: const ResourceFact(resource: 'localProxy', requested: true, observed: ResourceState.on, source: 'startup_verify_degraded'),
        systemProxyFact: sysFact,
        takeoverFact: takeoverFact,
        errors: [
          StructuredRuntimeError(
            stage: 'verify',
            resource: 'deployment',
            code: 'DEPLOYMENT_STATE_DIVERGED',
            message: lastError!,
            userAction: 'reapply',
          ),
        ],
        deploymentPhase: DeploymentPhase.degraded,
        recoveryStatus: RecoveryVerificationStatus.degraded,
      );
      onDeploymentPhase?.call(DeploymentPhase.degraded);
    }
  }

  /// Reconciles any stale sysproxy receipt on startup; returns true when clean.
  Future<bool> _reconcileStaleSysproxy(List<StructuredRuntimeError> recoveryErrors) async {
    try {
      final res = await core.restoreStaleSystemProxyDetailed();
      lastSystemProxyResult = res;
      if (res.preservedExternal) {
        lastError = tr('系统代理已被其他程序修改，已保留当前设置');
        _updateRuntimeFacts(
          systemProxyFact: ResourceFact(
            resource: 'systemProxy',
            requested: false,
            observed: ResourceState.unknown,
            source: 'sysproxy_startup_reconcile',
            reason: lastError,
            userAction: 'repair_sysproxy',
          ),
          errors: [
            ...recoveryErrors,
            StructuredRuntimeError(
              stage: 'systemProxy',
              resource: 'systemProxy',
              code: 'SYSPROXY_EXTERNAL_MODIFIED',
              message: lastError!,
              userAction: 'repair_sysproxy',
            ),
          ],
        );
        return false;
      } else if (!res.ok) {
        lastError = tr('系统代理：{0}', [res.error ?? res.classification]);
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'SYSPROXY_RECOVERY_FAILED',
          message: lastError!,
          source: 'startup_recovery',
          details: {'status': res.status, 'classification': res.classification},
        );
        recoveryErrors.add(StructuredRuntimeError(
          stage: 'recovery',
          resource: 'systemProxy',
          code: 'SYSPROXY_RECOVERY_FAILED',
          message: lastError!,
          userAction: 'verify_recovery',
        ));
        _updateRuntimeFacts(
          systemProxyFact: ResourceFact(
            resource: 'systemProxy',
            requested: false,
            observed: ResourceState.unknown,
            source: 'sysproxy_startup_reconcile',
            reason: lastError,
            userAction: 'verify_recovery',
          ),
          errors: recoveryErrors,
          recoveryRequired: true,
        );
        return false;
      }
      return true;
    } catch (e) {
      lastError = tr('系统代理：{0}', ['$e']);
      activeRecoveryBarrier = await recoveryBarrier.activate(
        reason: 'SYSPROXY_RECOVERY_FAILED',
        message: lastError!,
        source: 'startup_recovery',
      );
      recoveryErrors.add(StructuredRuntimeError(
        stage: 'recovery',
        resource: 'systemProxy',
        code: 'SYSPROXY_RECOVERY_FAILED',
        message: lastError!,
        userAction: 'verify_recovery',
      ));
      return false;
    }
  }

  /// Stops an orphan TUN/proxify left running when the user core died (P1-01 / AUD-01).
  /// NEVER stops a TUN whose ownership cannot be strictly proven to match [rec].
  Future<bool> _recoverOrphanTunOnStartup(
    PersistedDeploymentRecord rec,
    List<StructuredRuntimeError> recoveryErrors,
  ) async {
    if (!_tunSupported || demoMode || rec.tunMode == 'none') return true;
    try {
      tunStatus = await tunService.status();
      if (!tunStatus.installed || (!tunStatus.running && !tunStatus.proxify)) return true;
      if (!tunStatus.ownershipProvable) {
        final why = 'legacy TUN service v${tunStatus.version} cannot prove ownership; refusing to stop';
        recoveryErrors.add(StructuredRuntimeError(
          stage: 'recovery',
          resource: 'takeover',
          code: 'TUN_OWNERSHIP_UNPROVABLE',
          message: why,
          userAction: 'verify_recovery',
        ));
        _updateRuntimeFacts(
          takeoverFact: ResourceFact(
            resource: 'takeover',
            requested: false,
            observed: ResourceState.unknown,
            source: 'startup_orphan_tun',
            reason: why,
          ),
          errors: recoveryErrors,
          recoveryStatus: RecoveryVerificationStatus.ownershipUnknown,
        );
        return false;
      }
      final provablyOurs = rec.tunOwner != null &&
          rec.tunOwner!.isNotEmpty &&
          rec.tunLeaseId != null &&
          rec.tunLeaseId!.isNotEmpty &&
          tunStatus.owner == rec.tunOwner &&
          tunStatus.leaseId == rec.tunLeaseId &&
          tunStatus.deploymentId == rec.deploymentId;
      if (!provablyOurs) {
        final why =
            'running TUN belongs to another session or unverified deployment (owner=${tunStatus.owner}, lease=${tunStatus.leaseId}, dep=${tunStatus.deploymentId}); refusing to stop';
        recoveryErrors.add(StructuredRuntimeError(
          stage: 'recovery',
          resource: 'takeover',
          code: 'TUN_OWNERSHIP_UNKNOWN',
          message: why,
          userAction: 'verify_recovery',
        ));
        _updateRuntimeFacts(
          takeoverFact: ResourceFact(
            resource: 'takeover',
            requested: false,
            observed: ResourceState.unknown,
            source: 'startup_orphan_tun',
            reason: why,
          ),
          errors: recoveryErrors,
          recoveryStatus: RecoveryVerificationStatus.ownershipUnknown,
        );
        return false;
      }
      tunStatus = tunStatus.proxify
          ? await tunService.stopProxify(owner: rec.tunOwner!, leaseId: rec.tunLeaseId!, generation: tunStatus.generation)
          : await tunService.stop(owner: rec.tunOwner!, leaseId: rec.tunLeaseId!, generation: tunStatus.generation);
      if (tunStatus.running || tunStatus.proxify || tunStatus.error != null) {
        final why = tunStatus.error ?? 'orphan TUN still active';
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'TUN_RECOVERY_FAILED',
          message: why,
          source: 'startup_recovery',
        );
        recoveryErrors.add(StructuredRuntimeError(
          stage: 'recovery',
          resource: 'takeover',
          code: 'TUN_RECOVERY_FAILED',
          message: why,
          userAction: 'verify_recovery',
        ));
        return false;
      }
      return true;
    } catch (e) {
      activeRecoveryBarrier = await recoveryBarrier.activate(
        reason: 'TUN_RECOVERY_FAILED',
        message: '$e',
        source: 'startup_recovery',
      );
      recoveryErrors.add(StructuredRuntimeError(
        stage: 'recovery',
        resource: 'takeover',
        code: 'TUN_RECOVERY_FAILED',
        message: '$e',
        userAction: 'verify_recovery',
      ));
      return false;
    }
  }

  bool _setDeploymentPhase(
    DeploymentPhase phase, {
    String source = 'app_state',
    String reason = 'transition',
    int? generation,
    bool recoveryVerified = false,
    RecoveryVerificationProof? recoveryProof,
    DeploymentActivationProof? activationProof,
  }) {
    final res = deploymentStateMachine.transition(
      phase,
      source: source,
      reason: reason,
      generation: generation,
      recoveryVerified: recoveryVerified,
      recoveryProof: recoveryProof,
      activationProof: activationProof,
    );
    if (!res.accepted) return false;
    final alignedOutcome = switch (res.phase) {
      DeploymentPhase.recoveryRequired => SessionOutcome.recoveryRequired,
      DeploymentPhase.active => SessionOutcome.active,
      DeploymentPhase.degraded => SessionOutcome.degraded,
      DeploymentPhase.idle => SessionOutcome.idle,
      DeploymentPhase.preparing ||
      DeploymentPhase.applying ||
      DeploymentPhase.verifying ||
      DeploymentPhase.recovering =>
        SessionOutcome.recovering,
    };
    runtimeFacts = runtimeFacts.copyWith(
      deploymentPhase: res.phase,
      outcome: alignedOutcome,
    );
    onDeploymentPhase?.call(res.phase);
    return true;
  }

  /// Test-visible gateway to verify that illegal phase transitions, missing
  /// proofs, and stale generation callbacks are rejected by [deploymentStateMachine] (AUD-10 / F4-10).
  @visibleForTesting
  DeploymentTransitionResult attemptDeploymentPhaseTransition(
    DeploymentPhase phase, {
    required String source,
    required String reason,
    int? generation,
    bool recoveryVerified = false,
    RecoveryVerificationProof? recoveryProof,
    DeploymentActivationProof? activationProof,
  }) {
    final res = deploymentStateMachine.transition(
      phase,
      source: source,
      reason: reason,
      generation: generation,
      recoveryVerified: recoveryVerified,
      recoveryProof: recoveryProof,
      activationProof: activationProof,
    );
    if (res.accepted) {
      final alignedOutcome = switch (res.phase) {
        DeploymentPhase.recoveryRequired => SessionOutcome.recoveryRequired,
        DeploymentPhase.active => SessionOutcome.active,
        DeploymentPhase.degraded => SessionOutcome.degraded,
        DeploymentPhase.idle => SessionOutcome.idle,
        DeploymentPhase.preparing ||
        DeploymentPhase.applying ||
        DeploymentPhase.verifying ||
        DeploymentPhase.recovering =>
          SessionOutcome.recovering,
      };
      runtimeFacts = runtimeFacts.copyWith(
        deploymentPhase: res.phase,
        outcome: alignedOutcome,
      );
      onDeploymentPhase?.call(res.phase);
    }
    return res;
  }

  static String? _hashProcessRules(List<ProcessRule> rules) {
    if (rules.isEmpty) return null;
    final canonical = [
      for (final r in rules)
        {
          'id': r.id,
          'kind': r.matchKind,
          'pattern': r.pattern,
          'action': r.action,
          'targetProfileId': r.targetProfileId,
          'targetGroup': r.targetGroup,
          'children': r.children,
        },
    ];
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  }

  Future<void> refreshProfiles() async {
    profiles = await (db.select(db.profiles)..orderBy([(p) => OrderingTerm.asc(p.sortOrder), (p) => OrderingTerm.asc(p.id)])).get();
    active = profiles.where((p) => p.isActive).firstOrNull;
    final solo = active?.kind == 'library' ? active?.soloNode : null;
    final soloRow = solo == null ? null : await repo.node(solo);
    soloName = soloRow == null ? null : (soloRow.remark ?? soloRow.upstreamName);
    dataRevision++;
    notifyListeners();
    if (api == null) unawaited(loadOfflineGroups());
  }

  String? _lastHostInstanceId;
  int _lastHostGeneration = 0;

  void _onStatus(CoreStatus s) {
    if (_shuttingDown || _disposed) return;
    // Drop out-of-order status events from an older generation of the same host instance (P1-03).
    if (s.instanceId != null && s.generation != null) {
      if (_lastHostInstanceId == s.instanceId && s.generation! < _lastHostGeneration) {
        return;
      }
      _lastHostInstanceId = s.instanceId;
      _lastHostGeneration = s.generation!;
    }
    status = s;
    if (s.state == CoreState.error && s.error != null) lastError = s.error;

    // P1-03: Android VpnService.onRevoke() or :core host death MUST immediately
    // fence the SessionCoordinator generation so any in-flight deploy/switch
    // task cannot apply stale system side effects or overwrite a newer session!
    if (s.revoked) {
      session.stopLeaseHeartbeat();
      _detach();
      activeDeployment = null;
      final revokeReqId = 'platform-revoke-${++_cmdReqSeq}';
      final revokeFuture = session.revoke(
        clientId: 'platform',
        requestId: revokeReqId,
        cleanup: (revCtx) async {
          deploymentStateMachine.advanceGeneration(revCtx.generation, source: 'platform_revoke');
          if (revCtx.isFenced()) {
            return SessionExecResult(
              state: ReceiptState.cancelled,
              snapshot: runtimeFacts,
              deploymentId: activeDeployment?.deploymentId,
            );
          }
          if (_sysProxyPort != null) {
            if (!await _runFenced(revCtx, () => _syncSystemProxy())) {
              return SessionExecResult(
                state: ReceiptState.cancelled,
                snapshot: runtimeFacts,
                deploymentId: activeDeployment?.deploymentId,
              );
            }
          }
          if (tunStatus.running || tunStatus.proxify) {
            if (!await _runFenced(revCtx, () => _stopTun())) {
              return SessionExecResult(
                state: ReceiptState.cancelled,
                snapshot: runtimeFacts,
                deploymentId: activeDeployment?.deploymentId,
              );
            }
          }
          if (!revCtx.isFenced() && !core.isRunning) {
            final cleared = await _runFenced(revCtx, () async {
              activeDeployment = null;
              persistedDeployment = null;
              await deploymentStore.clear();
            });
            if (!cleared) {
              return SessionExecResult(
                state: ReceiptState.cancelled,
                snapshot: runtimeFacts,
                deploymentId: activeDeployment?.deploymentId,
              );
            }
            _updateRuntimeFacts(
              coreFact: ResourceFact(
                resource: 'core',
                requested: false,
                observed: ResourceState.off,
                source: 'vpn_revoked',
                reason: s.error,
              ),
              xrayFact: const ResourceFact(
                resource: 'xray',
                requested: false,
                observed: ResourceState.off,
                source: 'vpn_revoked',
              ),
              localProxyFact: const ResourceFact(
                resource: 'localProxy',
                requested: false,
                observed: ResourceState.off,
                source: 'vpn_revoked',
              ),
              takeoverFact: const ResourceFact(
                resource: 'takeover',
                requested: false,
                observed: ResourceState.off,
                source: 'vpn_revoked',
              ),
              errors: s.error != null
                  ? [
                      StructuredRuntimeError(
                        stage: 'revoke',
                        resource: 'takeover',
                        code: 'VPN_REVOKED',
                        message: s.error!,
                        retryable: true,
                      ),
                    ]
                  : const [],
              clearConfirmed: true,
              clearOperation: true,
            );
            if (!_disposed) notifyListeners();
          }
          return SessionExecResult(
            state: ReceiptState.succeeded,
            snapshot: runtimeFacts,
            deploymentId: activeDeployment?.deploymentId,
          );
        },
      );
      deploymentStateMachine.advanceGeneration(session.generation, source: 'platform_revoke');
      _trackLifecycleTask(revokeFuture.then<void>((_) {}));
      if (!_disposed) notifyListeners();
      return;
    }

    if (s.state == CoreState.running && api == null && !busy) {
      // Started without this UI: the quick settings tile, at boot, or the
      // UI process was restarted after lightweight mode while `:core` kept
      // running. Rebuild the in-memory node map and attach without reloading
      // mihomo so active connections and tile/card picks stay intact.
      connectedSince ??= DateTime.now();
      _updateRuntimeFacts(
        coreFact: const ResourceFact(
          resource: 'core',
          requested: true,
          observed: ResourceState.on,
          source: 'core_status_attached',
        ),
        localProxyFact: const ResourceFact(
          resource: 'localProxy',
          requested: true,
          observed: ResourceState.on,
          source: 'core_status_attached',
        ),
      );
      _trackLifecycleTask(_attachRunning());
    }
    if (s.state != CoreState.running) {
      _detach();
      // The core died or stopped: never leave the system proxy or TUN pointing at it.
      if (!core.isRunning) {
        activeDeployment = null;
        _updateRuntimeFacts(
          coreFact: ResourceFact(
            resource: 'core',
            requested: false,
            observed: s.state == CoreState.starting
                ? ResourceState.starting
                : s.state == CoreState.stopping
                    ? ResourceState.stopping
                    : ResourceState.off,
            source: 'core_status',
            reason: s.error,
          ),
          xrayFact: const ResourceFact(
            resource: 'xray',
            requested: false,
            observed: ResourceState.off,
            source: 'core_status',
          ),
          localProxyFact: const ResourceFact(
            resource: 'localProxy',
            requested: false,
            observed: ResourceState.off,
            source: 'core_status',
          ),
          clearConfirmed: true,
        );
        if (_sysProxyPort != null || tunStatus.running || tunStatus.proxify) {
          _trackLifecycleTask(() async {
            if (!await session.verifyOwnership()) return;
            if (_sysProxyPort != null) await _syncSystemProxy();
            if (tunStatus.running || tunStatus.proxify) await _stopTun();
          }());
        }
      }
    }
    if (!_disposed) notifyListeners();
  }

  /// Called by [AppLifecycleListener] when the app enters/leaves background.
  void setUiBackground(bool background) {
    if (uiBackground == background) return;
    uiBackground = background;
    if (background) {
      _stopLiveStreams();
      _scheduleLightweightExit();
      notifyListeners();
    } else {
      _cancelLightweightExit();
      final a = api;
      if (running && a != null) {
        _startLiveStreams(a);
        unawaited(refreshGroups().catchError((_) {}));
      }
      notifyListeners();
    }
  }

  int _lightweightHoldCount = 0;

  /// Defers Android lightweight background exit while an external system
  /// activity (file picker, gallery picker, save dialog) is open.
  Future<T> suspendLightweight<T>(Future<T> Function() action) async {
    _lightweightHoldCount++;
    _cancelLightweightExit();
    try {
      return await action();
    } finally {
      _lightweightHoldCount--;
      if (_lightweightHoldCount == 0 && uiBackground) {
        _scheduleLightweightExit();
      }
    }
  }

  void _cancelLightweightExit() {
    _lightweightTimer?.cancel();
    _lightweightTimer = null;
  }

  void _scheduleLightweightExit() {
    _cancelLightweightExit();
    if (!uiBackground ||
        !settings.androidLightweight ||
        !running ||
        demoMode ||
        _lightweightHoldCount > 0) {
      return;
    }
    final c = core;
    final exitFn = onLightweightExit ??
        (Platform.isAndroid && c is AndroidCore ? c.exitUiKeepCore : null);
    if (exitFn == null) return;
    final delay = lightweightDelayOverride ?? Duration(seconds: settings.androidLightweightDelaySec);
    _lightweightTimer = Timer(delay, () async {
      _lightweightTimer = null;
      if (!uiBackground || !settings.androidLightweight || !running || demoMode) return;
      if (busy || testing.isNotEmpty || _lightweightHoldCount > 0) {
        _scheduleLightweightExit();
        return;
      }
      await exitFn();
    });
  }

  // ---------------------------------------------------------------- system proxy (desktop)

  /// Port the system proxy currently points at; null when MimoX has not set it.
  int? _sysProxyPort;
  bool get systemProxyActive => _sysProxyPort != null;
  bool get supportsSystemProxy => core.supportsSystemProxy;

  /// Makes the OS setting match "connected and the switch is on" (F-RUN-3, R3).
  Future<void> _syncSystemProxy() async {
    if (!core.supportsSystemProxy) return;
    final want = core.isRunning && settings.systemProxy ? settings.mixedPort : null;
    if (want == _sysProxyPort) {
      _updateRuntimeFacts(
        systemProxyFact: ResourceFact(
          resource: 'systemProxy',
          requested: settings.systemProxy && core.isRunning,
          observed: _sysProxyPort != null ? ResourceState.on : ResourceState.off,
          source: 'sysproxy_cached',
        ),
      );
      return;
    }
    try {
      final res = want == null
          ? await core.setSystemProxyDetailed(false)
          : await core.setSystemProxyDetailed(true, port: want);
      lastSystemProxyResult = res;
      if (res.preservedExternal) {
        _sysProxyPort = null;
        lastError = tr('系统代理已被其他程序修改，已保留当前设置');
        _notices.add(lastError!);
        _updateRuntimeFacts(
          systemProxyFact: ResourceFact(
            resource: 'systemProxy',
            requested: want != null,
            observed: ResourceState.unknown,
            source: 'sysproxy_readback',
            reason: lastError,
            userAction: 'repair_sysproxy',
          ),
          errors: [
            ...runtimeFacts.errors.where((e) => e.resource != 'systemProxy'),
            StructuredRuntimeError(
              stage: 'systemProxy',
              resource: 'systemProxy',
              code: 'SYSPROXY_EXTERNAL_MODIFIED',
              message: lastError!,
              userAction: 'repair_sysproxy',
            ),
          ],
        );
      } else if (!res.ok) {
        lastError = tr('系统代理：{0}', [res.error ?? res.classification]);
        _notices.add(lastError!);
        _updateRuntimeFacts(
          systemProxyFact: ResourceFact(
            resource: 'systemProxy',
            requested: want != null,
            observed: ResourceState.unknown,
            source: 'sysproxy_readback',
            reason: lastError,
          ),
          errors: [
            ...runtimeFacts.errors.where((e) => e.resource != 'systemProxy'),
            StructuredRuntimeError(
              stage: 'systemProxy',
              resource: 'systemProxy',
              code: 'SYSPROXY_FAILED',
              message: lastError!,
              retryable: true,
            ),
          ],
        );
      } else {
        _sysProxyPort = want;
        _updateRuntimeFacts(
          systemProxyFact: ResourceFact(
            resource: 'systemProxy',
            requested: want != null,
            observed: want != null ? ResourceState.on : ResourceState.off,
            source: 'sysproxy_readback',
          ),
          errors: runtimeFacts.errors.where((e) => e.resource != 'systemProxy').toList(),
        );
      }
    } catch (e) {
      lastError = tr('系统代理：{0}', ['$e']);
      _notices.add(lastError!);
      _updateRuntimeFacts(
        systemProxyFact: ResourceFact(
          resource: 'systemProxy',
          requested: want != null,
          observed: ResourceState.unknown,
          source: 'sysproxy_error',
          reason: lastError,
        ),
        errors: [
          ...runtimeFacts.errors.where((e) => e.resource != 'systemProxy'),
          StructuredRuntimeError(
            stage: 'systemProxy',
            resource: 'systemProxy',
            code: 'SYSPROXY_EXCEPTION',
            message: lastError!,
            retryable: true,
          ),
        ],
      );
    }
    notifyListeners();
  }

  /// Explicit user repair for a system proxy receipt that conflicted with an
  /// external modification (R3).
  Future<SystemProxyResult> forceRepairSystemProxy() async {
    final res = await core.restoreStaleSystemProxyDetailed(force: true);
    lastSystemProxyResult = res;
    if (res.ok) {
      _sysProxyPort = null;
      _updateRuntimeFacts(
        systemProxyFact: const ResourceFact(
          resource: 'systemProxy',
          requested: false,
          observed: ResourceState.off,
          source: 'sysproxy_force_repair',
        ),
        errors: runtimeFacts.errors.where((e) => e.resource != 'systemProxy').toList(),
      );
      notifyListeners();
    }
    return res;
  }

  Future<void> setSystemProxy(bool on) async {
    settings.systemProxy = on;
    if (core.isRunning && !await session.verifyOwnership()) {
      lastError = tr('会话所有权已变更，无法修改系统代理');
      notifyListeners();
      return;
    }
    await _syncSystemProxy();
  }

  /// App exit: restore the system proxy first, then stop the core, and drain
  /// all in-flight session & lifecycle tasks (F4-11).
  Future<void> shutdown() async {
    await _stopTun();
    var sysClean = true;
    if (_sysProxyPort != null) {
      try {
        final res = await core.setSystemProxyDetailed(false);
        lastSystemProxyResult = res;
        sysClean = res.ok;
        _sysProxyPort = null;
      } catch (_) {
        sysClean = false;
      }
    }
    if (core.isRunning) await core.stop();
    if (sysClean && !core.isRunning && !(tunStatus.running || tunStatus.proxify)) {
      activeDeployment = null;
      persistedDeployment = null;
      await deploymentStore.clear();
    }
    await close(closeDb: false);
  }

  // ---------------------------------------------------------------- run

  Future<void> _guardTail = Future<void>.value();
  var _guardDepth = 0;

  Future<void> _guard(Future<void> Function() body) {
    final run = _guardTail.then((_) async {
      _guardDepth++;
      busy = true;
      lastError = null;
      notifyListeners();
      try {
        await body();
      } catch (e) {
        lastError = e is StateError ? e.message : '$e';
      } finally {
        _guardDepth--;
        busy = _guardDepth > 0;
        notifyListeners();
      }
    });
    _guardTail = run.catchError((_) {});
    return run;
  }

  ApplyOutcome? _lastApplyOutcome;

  /// Unified cross-process fencing gate for ALL global side effects (F4-03 / AUD-04):
  /// acquires the OS session lock, verifies on-disk generation/owner/lease, and
  /// runs [action] only while ownership holds. Returns false if fenced.
  Future<bool> _runFenced(SessionExecContext? ctx, Future<void> Function() action) async {
    final gate = ctx?.runFencedSideEffect;
    if (gate == null) {
      if (ctx?.isFenced() == true) return false;
      await action();
      return ctx?.isFenced() != true;
    }
    try {
      await gate<void>((_) => action());
      return true;
    } on SessionFencedException {
      return false;
    }
  }

  Future<bool> _verifyFencedOwnership(SessionExecContext? ctx) async {
    if (ctx == null) return true;
    if (ctx.isFenced()) return false;
    final verify = ctx.verifyOwnership;
    if (verify == null) return true;
    return verify();
  }

  /// Runs the SPEC §3.9 transaction for the active profile: starts the core
  /// when [start] is set, otherwise hot-reloads it if it is running.
  /// Generates and runs the active profile. False when the core refused
  /// it (the previous config keeps running if rollback succeeded; [lastError]
  /// and [runtimeFacts] describe the verified state).
  Future<bool> _apply({
    bool start = false,
    ActiveDeployment? previousDeploymentOverride,
    SessionExecContext? ctx,
  }) async {
    // P1-03 / AUD-04: Check generation fencing & journal integrity BEFORE any state mutation!
    if (ctx?.isFenced() == true) return false;
    if (session.journalCorrupt) {
      lastError = session.journalCorruptionReason ?? 'session journal corrupt';
      _updateRuntimeFacts(recoveryRequired: true, deploymentPhase: DeploymentPhase.recoveryRequired);
      return false;
    }
    // P1-04: Never allow new deployments while an unverified recovery barrier is active!
    final barrier = activeRecoveryBarrier ?? await recoveryBarrier.read();
    if (barrier != null) {
      activeRecoveryBarrier = barrier;
      lastError = tr('存在未完成的恢复，必须先验证并修复：{0}', [barrier.message]);
      _updateRuntimeFacts(
        errors: [
          StructuredRuntimeError(
            stage: 'recovery',
            resource: 'restore',
            code: barrier.reason,
            message: lastError!,
            userAction: 'verify_recovery',
          ),
        ],
        recoveryRequired: true,
        deploymentPhase: DeploymentPhase.recoveryRequired,
      );
      return false;
    }
    final p = active;
    if (p == null) throw StateError(tr('没有选中的配置'));
    if (!start && !core.isRunning) {
      unawaited(loadOfflineGroups());
      return true;
    }
    final opId = _nextOpId();
    final prevDeployment = previousDeploymentOverride ?? activeDeployment;
    final wasRunning = core.isRunning;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final pendingDeployId = 'dep-$nowMs-$opId';

    // Phase 1: Preparing (no unauthorized OS side effects yet — audit §6 / P1-01 / AUD-10).
    if (!_setDeploymentPhase(DeploymentPhase.preparing, source: 'apply', reason: 'prepare', generation: ctx?.generation)) {
      return false;
    }
    final preSysproxy = core.supportsSystemProxy ? await core.inspectSystemProxy() : SystemProxyResult.noop;
    final meta = await repo.catalogMeta();
    final tunRules = _tunWanted ? await processRules.forTun() : const <ProcessRule>[];
    final filterHash = _hashProcessRules(tunRules);
    final preparingRecord = PersistedDeploymentRecord(
      deploymentId: pendingDeployId,
      profileId: p.id,
      soloNode: p.kind == 'library' ? p.soloNode : null,
      phase: DeploymentPhase.preparing,
      configVersion: meta.catalogRevision,
      contentHash: prevDeployment?.contentHash ?? 'pending',
      coreInstanceId: core.instanceId,
      catalogEpoch: session.catalogEpoch,
      mixedPort: settings.mixedPort,
      sysproxyRequested: core.supportsSystemProxy && settings.systemProxy,
      sysproxyPreTakeover: preSysproxy.original ?? preSysproxy.current,
      tunMode: _svcEngine,
      tunStack: settings.desktopTunStack,
      tunIpv6: settings.ipv6,
      tunOwner: session.scope,
      tunLeaseId: session.instanceId,
      processFilterEnabled: _tunWanted && tunRules.isNotEmpty,
      processFilterRuleCount: tunRules.length,
      processFilterHash: filterHash,
      deployedAtMs: nowMs,
      updatedAtMs: nowMs,
    );
    if (!await _runFenced(ctx, () async {
      persistedDeployment = preparingRecord;
      await deploymentStore.save(preparingRecord);
    })) {
      return false;
    }

    if (start) await prefetchRuleSets(this);
    if (!await _verifyFencedOwnership(ctx)) return false;
    // Desktop TUN (M5) / process proxy (M6): the core listens for the
    // service. The program rules apply in both: the process proxy takes
    // over only their programs, the TUN routes their programs by them.
    final plan = _tunWanted ? await _tunPorts.plan(forcedGroups(tunRules, p.id)) : null;
    if (!await _verifyFencedOwnership(ctx)) {
      if (plan != null) _tunPorts.reset();
      return false;
    }

    // Phase 2: Applying — persist Applying under cross-process fence BEFORE mutating core/OS resources.
    final applyingRecord = preparingRecord.copyWith(phase: DeploymentPhase.applying);
    if (!await _runFenced(ctx, () async {
      persistedDeployment = applyingRecord;
      await deploymentStore.save(applyingRecord);
    })) {
      if (plan != null) _tunPorts.reset();
      return false;
    }
    if (!_setDeploymentPhase(DeploymentPhase.applying, source: 'apply', reason: 'apply_core', generation: ctx?.generation)) {
      if (plan != null) _tunPorts.reset();
      return false;
    }

    final out = await applier.apply(
      p.id,
      managed: settings.managed,
      startRequest: start
          ? (yaml) => StartRequest(
                configYaml: yaml,
                appMode: settings.appMode,
                apps: settings.apps,
                mtu: settings.tunMtu,
                ipv6: settings.ipv6,
                allowBypass: settings.vpnAllowBypass,
                bypassLan: settings.vpnBypassLan,
                httpProxyPort: settings.vpnHttpProxy ? settings.mixedPort : 0,
                deploymentId: pendingDeployId,
                configHash: sha256.convert(utf8.encode(yaml)).toString(),
                leaseId: session.instanceId,
              )
          : null,
      extraListeners: plan?.listeners ?? const [],
      previousDeployment: wasRunning ? prevDeployment : null,
      soloNode: p.kind == 'library' ? p.soloNode : null,
      deploymentId: pendingDeployId,
      catalogEpoch: session.catalogEpoch,
    );
    // P1-03 / F4-03: Check cross-process ownership AFTER async core start/reload returns!
    // A fenced/revoked Session A MUST NEVER mutate activeDeployment, sysproxy, TUN, or DeploymentStore.
    // If THIS fenced attempt spawned a new orphaned core process, stop ONLY our own orphan core.
    if (!await _verifyFencedOwnership(ctx)) {
      if (plan != null) _tunPorts.reset();
      if (start && out.ok && !wasRunning && core.isRunning) {
        try {
          await core.stop();
        } catch (_) {}
      }
      return false;
    }
    _lastApplyOutcome = out;
    lastWarnings = out.warnings;
    if (!out.ok) {
      if (plan != null) _tunPorts.reset();
      final primaryMsg = tr('{0}：{1}', [out.layer, out.error]);
      lastError = primaryMsg;
      final rb = out.rollback;
      final errs = <StructuredRuntimeError>[
        out.structuredError ??
            StructuredRuntimeError(
              stage: 'apply',
              resource: 'core',
              code: 'CORE_APPLY_FAILED',
              message: primaryMsg,
            ),
      ];
      if (wasRunning && rb != null && rb.succeeded && prevDeployment != null) {
        // Exact previous deployment A verified healthy again: re-sync core identity & re-persist A cleanly!
        activeDeployment = prevDeployment;
        gen = prevDeployment.gen;
        await core.syncDeploymentIdentity(
          deploymentId: prevDeployment.deploymentId,
          configHash: prevDeployment.contentHash,
          leaseId: session.instanceId,
        );
        final rolledBackRecord = PersistedDeploymentRecord(
          deploymentId: prevDeployment.deploymentId,
          planId: prevDeployment.planId,
          profileId: prevDeployment.profileId,
          soloNode: prevDeployment.soloNode,
          phase: DeploymentPhase.degraded,
          configVersion: prevDeployment.configVersion,
          contentHash: prevDeployment.contentHash,
          configRelPath: prevDeployment.configRelPath,
          coreInstanceId: prevDeployment.coreInstanceId ?? core.instanceId,
          catalogEpoch: prevDeployment.catalogEpoch ?? session.catalogEpoch,
          mixedPort: prevDeployment.managed.mixedPort,
          sysproxyRequested: core.supportsSystemProxy && settings.systemProxy,
          sysproxyPort: _sysProxyPort,
          sysproxyPreTakeover: preSysproxy.original ?? preSysproxy.current,
          tunMode: _svcEngine,
          tunStack: settings.desktopTunStack,
          tunIpv6: settings.ipv6,
          tunOwner: session.scope,
          tunLeaseId: session.instanceId,
          processFilterEnabled: _tunWanted && tunRules.isNotEmpty,
          processFilterRuleCount: tunRules.length,
          processFilterHash: filterHash,
          deployedAtMs: prevDeployment.confirmedAt.millisecondsSinceEpoch,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
          recoveryEvidence: {'rolledBackFrom': pendingDeployId},
          deploymentSnapshot: prevDeployment.snapshot,
        );
        if (!await _runFenced(ctx, () async {
          persistedDeployment = rolledBackRecord;
          await deploymentStore.save(rolledBackRecord);
        })) {
          return false;
        }
        _updateRuntimeFacts(
          coreFact: ResourceFact(
            resource: 'core',
            requested: true,
            observed: ResourceState.on,
            source: 'core_rollback_verified',
            operationId: opId,
          ),
          xrayFact: ResourceFact(
            resource: 'xray',
            requested: prevDeployment.gen.xrayPlugin != null,
            observed: prevDeployment.gen.xrayPlugin != null ? ResourceState.on : ResourceState.off,
            source: 'core_rollback_verified',
            operationId: opId,
          ),
          localProxyFact: ResourceFact(
            resource: 'localProxy',
            requested: true,
            observed: ResourceState.on,
            source: 'core_rollback_verified',
            operationId: opId,
          ),
          errors: errs,
          lastRollback: rb,
          clearOperation: true,
        );
      } else if (wasRunning) {
        // Rollback failed OR no active deployment evidence existed: never claim A is still running!
        if (rb?.error != null) {
          errs.add(StructuredRuntimeError(
            stage: 'rollback',
            resource: 'core',
            code: 'ROLLBACK_FAILED',
            message: rb!.error!,
            retryable: true,
          ));
        }
        activeDeployment = null;
        final stillUp = core.isRunning;
        final failedRbRecord = applyingRecord.copyWith(
          phase: stillUp ? DeploymentPhase.degraded : DeploymentPhase.recoveryRequired,
          recoveryEvidence: {'rollbackFailed': rb?.error ?? primaryMsg},
        );
        if (!await _runFenced(ctx, () async {
          persistedDeployment = failedRbRecord;
          await deploymentStore.save(failedRbRecord);
        })) {
          return false;
        }
        _updateRuntimeFacts(
          coreFact: ResourceFact(
            resource: 'core',
            requested: true,
            observed: stillUp ? ResourceState.unknown : ResourceState.off,
            source: 'core_rollback_failed',
            operationId: opId,
            reason: rb?.error ?? primaryMsg,
          ),
          xrayFact: ResourceFact(
            resource: 'xray',
            requested: false,
            observed: stillUp ? ResourceState.unknown : ResourceState.off,
            source: 'core_rollback_failed',
            operationId: opId,
          ),
          localProxyFact: ResourceFact(
            resource: 'localProxy',
            requested: true,
            observed: stillUp ? ResourceState.unknown : ResourceState.off,
            source: 'core_rollback_failed',
            operationId: opId,
            reason: rb?.error ?? primaryMsg,
          ),
          errors: errs,
          lastRollback: rb,
          clearConfirmed: true,
          clearOperation: true,
        );
      } else {
        // Cold start failed (no prior deployment).
        activeDeployment = null;
        if (!core.isRunning) {
          if (!await _runFenced(ctx, () async {
            persistedDeployment = null;
            await deploymentStore.clear();
          })) {
            return false;
          }
        } else {
          final degradedRecord = applyingRecord.copyWith(phase: DeploymentPhase.degraded);
          if (!await _runFenced(ctx, () async {
            persistedDeployment = degradedRecord;
            await deploymentStore.save(degradedRecord);
          })) {
            return false;
          }
        }
        _updateRuntimeFacts(
          coreFact: ResourceFact(
            resource: 'core',
            requested: start,
            observed: core.isRunning ? ResourceState.unknown : ResourceState.off,
            source: 'core_start_failed',
            operationId: opId,
            reason: primaryMsg,
          ),
          xrayFact: const ResourceFact(
            resource: 'xray',
            requested: false,
            observed: ResourceState.off,
            source: 'core_start_failed',
          ),
          localProxyFact: ResourceFact(
            resource: 'localProxy',
            requested: start,
            observed: core.isRunning ? ResourceState.unknown : ResourceState.off,
            source: 'core_start_failed',
            reason: primaryMsg,
          ),
          errors: errs,
          lastRollback: rb,
          clearConfirmed: true,
          clearOperation: true,
        );
      }
      return false;
    }
    gen = out.gen;
    if (out.deployment != null) {
      activeDeployment = out.deployment;
    }
    // Phase 3: Verifying — sync core deployment identity (even when TUN is OFF, F4-07),
    // then verify core + sysproxy + TUN before entering Active (audit §6 / P1-01).
    final dep = activeDeployment;
    if (dep != null) {
      await core.syncDeploymentIdentity(
        deploymentId: dep.deploymentId,
        configHash: dep.contentHash,
        leaseId: session.instanceId,
      );
      final verifyingRecord = PersistedDeploymentRecord(
        deploymentId: dep.deploymentId,
        planId: dep.planId,
        profileId: dep.profileId,
        soloNode: dep.soloNode,
        phase: DeploymentPhase.verifying,
        configVersion: dep.configVersion,
        contentHash: dep.contentHash,
        configRelPath: dep.configRelPath,
        coreInstanceId: dep.coreInstanceId ?? core.instanceId,
        catalogEpoch: dep.catalogEpoch ?? session.catalogEpoch,
        mixedPort: settings.mixedPort,
        sysproxyRequested: core.supportsSystemProxy && settings.systemProxy,
        sysproxyPort: core.supportsSystemProxy && settings.systemProxy ? settings.mixedPort : null,
        sysproxyPreTakeover: preSysproxy.original ?? preSysproxy.current,
        tunMode: _svcEngine,
        tunStack: settings.desktopTunStack,
        tunIpv6: settings.ipv6,
        tunOwner: session.scope,
        tunLeaseId: session.instanceId,
        processFilterEnabled: _tunWanted && tunRules.isNotEmpty,
        processFilterRuleCount: tunRules.length,
        processFilterHash: filterHash,
        deployedAtMs: dep.confirmedAt.millisecondsSinceEpoch,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        deploymentSnapshot: dep.snapshot,
      );
      if (!await _runFenced(ctx, () async {
        persistedDeployment = verifyingRecord;
        await deploymentStore.save(verifyingRecord);
      })) {
        return false;
      }
      if (!_setDeploymentPhase(DeploymentPhase.verifying, source: 'apply', reason: 'verify_resources', generation: ctx?.generation)) {
        return false;
      }
    }

    final wantsXray = out.gen?.xrayPlugin != null;
    _updateRuntimeFacts(
      coreFact: ResourceFact(
        resource: 'core',
        requested: true,
        observed: ResourceState.on,
        source: 'core_apply',
        operationId: opId,
      ),
      xrayFact: ResourceFact(
        resource: 'xray',
        requested: wantsXray,
        observed: wantsXray ? ResourceState.on : ResourceState.off,
        source: 'core_apply',
        operationId: opId,
      ),
      localProxyFact: ResourceFact(
        resource: 'localProxy',
        requested: true,
        observed: ResourceState.on,
        source: 'core_apply',
        operationId: opId,
      ),
      errors: const [],
      clearRollback: true,
      clearOperation: true,
      deploymentPhase: DeploymentPhase.verifying,
    );
    await _attach();
    if (!await _verifyFencedOwnership(ctx)) return false;

    // After a start, and after a reload that may have changed the port.
    if (!await _runFenced(ctx, () => _syncSystemProxy())) return false;
    if (!await _runFenced(ctx, () => _syncTun(p.id, plan, tunRules))) return false;

    // Phase 4: Commit Active ONLY if every requested resource verified healthy;
    // otherwise persist Degraded / RecoveryRequired truthfully (P1-01 / audit §6 / F4-10).
    final allRequestedVerified = !runtimeFacts.isRecoveryRequired &&
        runtimeFacts.errors.isEmpty &&
        runtimeFacts.core.observed == ResourceState.on &&
        runtimeFacts.localProxy.observed == ResourceState.on &&
        (!runtimeFacts.xray.requested || runtimeFacts.xray.observed == ResourceState.on) &&
        (!runtimeFacts.systemProxy.requested || runtimeFacts.systemProxy.observed == ResourceState.on) &&
        (!runtimeFacts.takeover.requested || runtimeFacts.takeover.observed == ResourceState.on) &&
        activeDeployment != null;
    final finalPhase = runtimeFacts.isRecoveryRequired
        ? DeploymentPhase.recoveryRequired
        : (allRequestedVerified ? DeploymentPhase.active : DeploymentPhase.degraded);
    if (persistedDeployment != null) {
      final afterSys = lastSystemProxyResult;
      final nextPersisted = persistedDeployment!.copyWith(
        phase: finalPhase,
        coreInstanceId: core.instanceId ?? persistedDeployment!.coreInstanceId,
        sysproxyPort: _sysProxyPort,
        clearSysproxyPort: _sysProxyPort == null,
        sysproxyPreTakeover: afterSys?.original ?? persistedDeployment!.sysproxyPreTakeover,
        processFilterRuleCount: tunStatus.running || tunStatus.proxify ? tunStatus.rules : tunRules.length,
        processFilterHash: (tunStatus.running || tunStatus.proxify)
            ? (_lastAppliedRulesHash ?? tunStatus.rulesHash ?? persistedDeployment!.processFilterHash)
            : persistedDeployment!.processFilterHash,
        recoveryEvidence: {
          if (afterSys != null) 'sysproxyClass': afterSys.classification,
          'tunRunning': tunStatus.running,
          'tunProxify': tunStatus.proxify,
        },
      );
      if (!await _runFenced(ctx, () async {
        persistedDeployment = nextPersisted;
        await deploymentStore.save(nextPersisted);
      })) {
        return false;
      }
    }
    final commitProof = finalPhase == DeploymentPhase.active && activeDeployment != null
        ? DeploymentActivationProof(
            generation: ctx?.generation ?? session.generation,
            deploymentId: activeDeployment!.deploymentId,
            coreInstanceId: core.instanceId ?? activeDeployment!.coreInstanceId,
            configHash: activeDeployment!.contentHash,
            source: 'apply',
            verifiedAtMs: DateTime.now().millisecondsSinceEpoch,
            coreOn: runtimeFacts.core.observed == ResourceState.on,
            allRequestedResourcesOn: allRequestedVerified,
          )
        : null;
    if (!_setDeploymentPhase(
      finalPhase,
      source: 'apply',
      reason: 'commit_final_phase',
      generation: ctx?.generation,
      activationProof: commitProof,
    )) {
      return false;
    }
    if (finalPhase == DeploymentPhase.active || finalPhase == DeploymentPhase.degraded) {
      session.startLeaseHeartbeat(
        expectedGeneration: ctx?.generation,
        onLeaseLost: _handleSessionLeaseLost,
      );
    }

    if (!_autoEngineBusy) unawaited(_checkNodeInUse());
    return true;
  }

  Future<void> connect() => _guard(() async {
        final reqId = 'ui-connect-${++_cmdReqSeq}';
        await session.submit(
          CommandEnvelope(
            clientId: 'ui',
            requestId: reqId,
            catalogEpoch: session.catalogEpoch,
            command: 'connect',
            payload: {'profileId': active?.id},
          ),
          (ctx) async {
            final ok = await _apply(start: true, ctx: ctx);
            if (ctx.isFenced()) {
              return SessionExecResult(
                state: ReceiptState.cancelled,
                snapshot: runtimeFacts,
                deploymentId: activeDeployment?.deploymentId,
              );
            }
            if (core.isRunning) {
              connectedSince = DateTime.now();
              // Through the core's own port: GitHub may not be reachable directly.
              unawaited(updates.checkAfterConnect(settings.mixedPort));
            } else if (lastError != null) {
              _notices.add(lastError!);
            }
            return SessionExecResult(
              state: !ok
                  ? ReceiptState.failed
                  : (runtimeFacts.isDegraded ? ReceiptState.degraded : ReceiptState.succeeded),
              snapshot: runtimeFacts,
              deploymentId: activeDeployment?.deploymentId,
              rollback: runtimeFacts.lastRollback,
              errors: runtimeFacts.errors,
            );
          },
        );
      });

  /// In-app updates from GitHub Releases.
  late final updates = UpdateController(settings.prefs);

  // ---------------------------------------------------------------- desktop TUN (M5)

  late final processRules = ProcessRulesRepo(db);
  final TunService tunService;
  final Future<bool> Function()? _ndisInstalledCheck;
  final bool? _tunSupportedOverride;
  final _tunPorts = TunPorts();
  TunStatus tunStatus = TunStatus.notInstalled;
  String? _lastAppliedRulesHash;

  bool get _tunSupported => _tunSupportedOverride ?? TunService.supported;

  Future<bool> _isNdisInstalled() => (_ndisInstalledCheck ?? TunService.ndisInstalled)();

  /// The service's listener ports → the policy group each forces (to name
  /// the target of a program's connection).
  Map<int, String> tunPortGroups = const {};

  /// Rules whose forced group is not available, by rule id (SPEC §6.5.5:
  /// their programs are rejected until the user picks again).
  Map<int, String> tunProblems = const {};

  bool get _tunWanted => _tunSupported && (settings.desktopTun || settings.desktopProxify);

  Future<void> refreshTunStatus() async {
    // The demo never talks to the user's MimoX service.
    if (!_tunSupported || demoMode) return;
    try {
      tunStatus = await tunService.status();
    } catch (e) {
      tunStatus = TunStatus(installed: false, error: '$e');
    }
    notifyListeners();
  }

  /// Starts, updates or stops the service's TUN to match the settings.
  /// Preserves partial availability (R2): if core is healthy while driver or
  /// service is missing, local proxy stays `on` and takeover reports `unavailable`.
  Timer? _tunLeaseTimer;
  bool _tunLeaseRenewInFlight = false;
  String? _activeTunLeaseId;

  @visibleForTesting
  Duration? tunLeaseRenewIntervalOverride;

  bool get isTunLeaseRenewActive => _tunLeaseTimer != null;

  void _handleSessionLeaseLost(String reason) {
    if (_disposed || _shuttingDown) return;
    lastError = tr('会话租约已失效：{0}', [reason]);
    _stopTunLeaseRenew();
    _updateRuntimeFacts(
      errors: [
        ...runtimeFacts.errors.where((e) => e.code != 'SESSION_LEASE_LOST'),
        StructuredRuntimeError(
          stage: 'session',
          resource: 'session',
          code: 'SESSION_LEASE_LOST',
          message: reason,
          userAction: 'reconnect',
        ),
      ],
      deploymentPhase: DeploymentPhase.degraded,
      phaseSource: 'session_heartbeat',
      phaseReason: reason,
    );
    notifyListeners();
  }

  void _handleTunLeaseLost(String reason) {
    if (_disposed || _shuttingDown) return;
    _stopTunLeaseRenew();
    lastError = tr('TUN 租约续约失败：{0}', [reason]);
    _updateRuntimeFacts(
      takeoverFact: ResourceFact(
        resource: 'takeover',
        requested: _tunWanted,
        observed: ResourceState.unknown,
        source: 'tun_lease_renew',
        reason: reason,
      ),
      errors: [
        ...runtimeFacts.errors.where((e) => e.code != 'TUN_LEASE_RENEW_FAILED'),
        StructuredRuntimeError(
          stage: 'takeover',
          resource: 'takeover',
          code: 'TUN_LEASE_RENEW_FAILED',
          message: reason,
          retryable: true,
          userAction: 'reconnect',
        ),
      ],
      deploymentPhase: DeploymentPhase.degraded,
      phaseSource: 'tun_lease_renew',
      phaseReason: reason,
    );
    notifyListeners();
  }

  void _startTunLeaseRenew({int? expectedGeneration}) {
    _tunLeaseTimer?.cancel();
    _tunLeaseTimer = null;
    if (!_tunSupported || demoMode || _disposed || _shuttingDown) return;
    final interval = tunLeaseRenewIntervalOverride ?? const Duration(seconds: 20);
    _tunLeaseTimer = Timer.periodic(interval, (_) {
      if (_disposed || _shuttingDown || _tunLeaseRenewInFlight) return;
      _tunLeaseRenewInFlight = true;
      _trackLifecycleTask(() async {
        try {
          final dep = activeDeployment;
          if (!core.isRunning || dep == null || !(tunStatus.running || tunStatus.proxify)) {
            _stopTunLeaseRenew();
            return;
          }
          final owned = await session.verifyOwnership(expectedGeneration: expectedGeneration);
          if (_disposed || _shuttingDown) return;
          if (!owned) {
            _handleSessionLeaseLost('session ownership lost before TUN lease renew');
            return;
          }
          final leaseId = _activeTunLeaseId ?? persistedDeployment?.tunLeaseId ?? session.instanceId;
          final st = await tunService.renew(
            owner: session.scope,
            leaseId: leaseId,
            deploymentId: dep.deploymentId,
            generation: expectedGeneration ?? session.generation,
            coreInstanceId: dep.coreInstanceId ?? core.instanceId,
            configHash: dep.contentHash,
            leaseTtlSec: 60,
          );
          if (_disposed || _shuttingDown) return;
          tunStatus = st;
          if (st.error != null || !(st.running || st.proxify)) {
            _handleTunLeaseLost(st.error ?? st.stopped ?? 'TUN capture is no longer active');
          }
        } catch (e) {
          if (_disposed || _shuttingDown) return;
          _handleTunLeaseLost('$e');
        } finally {
          _tunLeaseRenewInFlight = false;
        }
      }());
    });
  }

  void _stopTunLeaseRenew() {
    _tunLeaseTimer?.cancel();
    _tunLeaseTimer = null;
  }

  Future<void> _syncTun(int profileId, TunPlan? plan, List<ProcessRule> rules) async {
    if (!_tunSupported || demoMode) return;
    if (plan == null) {
      await _stopTun();
      _updateRuntimeFacts(
        takeoverFact: const ResourceFact(
          resource: 'takeover',
          requested: false,
          observed: ResourceState.off,
          source: 'svc_sync',
        ),
        errors: runtimeFacts.errors.where((e) => e.resource != 'takeover').toList(),
      );
      return;
    }
    final groups = {
      for (final g in (gen?.config['proxy-groups'] as List? ?? const []))
        if (g is Map) '${g['name']}',
    };
    final mapped = svcRules(rules, profileId: profileId, groups: groups, groupPorts: plan.groupPorts);
    tunPortGroups = {for (final e in plan.groupPorts.entries) e.value: e.key};
    tunProblems = mapped.problems;
    final wantProxify = _svcEngine == 'proxify';
    if (wantProxify && !await _isNdisInstalled()) {
      lastError = tr('进程代理需要 Windows Packet Filter 驱动');
      _takeoverNeeds.add('ndis');
      _updateRuntimeFacts(
        takeoverFact: ResourceFact(
          resource: 'takeover',
          requested: true,
          observed: ResourceState.unavailable,
          source: 'driver_check',
          reason: lastError,
          userAction: 'install_ndis',
        ),
        errors: [
          ...runtimeFacts.errors.where((e) => e.resource != 'takeover'),
          StructuredRuntimeError(
            stage: 'takeover',
            resource: 'takeover',
            code: 'DRIVER_MISSING',
            message: lastError!,
            retryable: true,
            userAction: 'install_ndis',
          ),
        ],
      );
      notifyListeners();
      return;
    }
    final svcRulesList = [for (final r in mapped.rules) TunRule(r.kind, r.pattern, r.action, port: r.port, children: r.children)];
    _lastAppliedRulesHash = hashTunRules(svcRulesList);
    final dep = activeDeployment;
    final desktop = core is DesktopCore ? core as DesktopCore : null;
    if (desktop != null && dep != null) {
      desktop.updateHealthMetadata(
        deploymentId: dep.deploymentId,
        configHash: dep.contentHash,
        leaseId: session.instanceId,
      );
    }
    Future<TunStatus> startSvc() => tunService.start(
          corePort: plan.corePort,
          user: plan.user,
          pass: plan.pass,
          rules: svcRulesList,
          stack: settings.desktopTunStack,
          ipv6: settings.ipv6,
          proxify: wantProxify,
          owner: session.scope,
          leaseId: session.instanceId,
          deploymentId: dep?.deploymentId,
          generation: session.generation,
          healthAddr: desktop?.healthAddr,
          healthSecret: desktop?.healthSecret,
          coreInstanceId: core.instanceId,
          configHash: dep?.contentHash,
          leaseTtlSec: 60,
        );
    try {
      tunStatus = await startSvc();
      // Recover cleanly if MimoXSvc still held the opposite capture mode from
      // a previous run or crash (only when owned by us, never silently stealing
      // another user session's capture — R7).
      if (tunStatus.installed && tunStatus.error != null) {
        final conflict = (wantProxify && tunStatus.running) || (!wantProxify && tunStatus.proxify);
        final otherOwner = tunStatus.owner != null && tunStatus.owner != session.scope;
        if (conflict && !otherOwner) {
          try {
            if (tunStatus.proxify) {
              await tunService.stopProxify(owner: session.scope, leaseId: session.instanceId, generation: session.generation);
            } else {
              await tunService.stop(owner: session.scope, leaseId: session.instanceId, generation: session.generation);
            }
            tunStatus = await startSvc();
          } catch (_) {}
        }
      }
      final activeNow = wantProxify
          ? (tunStatus.proxify || (tunStatus.running && tunStatus.only))
          : (tunStatus.running && !tunStatus.only);
      if (!tunStatus.installed) {
        lastError = tr('服务没有安装：选 TUN 或进程代理时会提示安装');
        _takeoverNeeds.add('service');
        _updateRuntimeFacts(
          takeoverFact: ResourceFact(
            resource: 'takeover',
            requested: true,
            observed: ResourceState.unavailable,
            source: 'svc_status',
            reason: lastError,
            userAction: 'install_service',
          ),
          errors: [
            ...runtimeFacts.errors.where((e) => e.resource != 'takeover'),
            StructuredRuntimeError(
              stage: 'takeover',
              resource: 'takeover',
              code: 'SERVICE_MISSING',
              message: lastError!,
              retryable: true,
              userAction: 'install_service',
            ),
          ],
        );
      } else if (tunStatus.outdated || !tunStatus.ownershipProvable) {
        lastError = tr('MimoX 服务是旧版本：在「进程代理与 TUN → 服务」里更新服务');
        _takeoverNeeds.add('service');
        _updateRuntimeFacts(
          takeoverFact: ResourceFact(
            resource: 'takeover',
            requested: true,
            observed: ResourceState.unavailable,
            source: 'svc_status',
            reason: lastError,
            userAction: 'update_service',
          ),
          errors: [
            ...runtimeFacts.errors.where((e) => e.resource != 'takeover'),
            StructuredRuntimeError(
              stage: 'takeover',
              resource: 'takeover',
              code: 'SERVICE_OUTDATED',
              message: lastError!,
              retryable: true,
              userAction: 'update_service',
            ),
          ],
        );
      } else if (tunStatus.error != null) {
        lastError = tr('TUN：{0}', [tunStatus.error]);
        _notices.add(lastError!);
        _updateRuntimeFacts(
          takeoverFact: ResourceFact(
            resource: 'takeover',
            requested: true,
            observed: activeNow ? ResourceState.on : ResourceState.unavailable,
            source: 'svc_status',
            reason: lastError,
          ),
          errors: [
            ...runtimeFacts.errors.where((e) => e.resource != 'takeover'),
            StructuredRuntimeError(
              stage: 'takeover',
              resource: 'takeover',
              code: 'SERVICE_ERROR',
              message: lastError!,
              retryable: true,
            ),
          ],
        );
      } else if (!activeNow) {
        lastError = wantProxify ? tr('进程代理没有启动，请检查 MimoX 服务状态') : tr('TUN 没有启动，请检查 MimoX 服务状态');
        _notices.add(lastError!);
        _updateRuntimeFacts(
          takeoverFact: ResourceFact(
            resource: 'takeover',
            requested: true,
            observed: ResourceState.off,
            source: 'svc_status',
            reason: lastError,
          ),
          errors: [
            ...runtimeFacts.errors.where((e) => e.resource != 'takeover'),
            StructuredRuntimeError(
              stage: 'takeover',
              resource: 'takeover',
              code: 'TAKEOVER_NOT_ACTIVE',
              message: lastError!,
              retryable: true,
            ),
          ],
        );
      } else {
        _activeTunLeaseId = session.instanceId;
        _startTunLeaseRenew(expectedGeneration: session.generation);
        _updateRuntimeFacts(
          takeoverFact: const ResourceFact(
            resource: 'takeover',
            requested: true,
            observed: ResourceState.on,
            source: 'svc_status',
          ),
          errors: runtimeFacts.errors.where((e) => e.resource != 'takeover').toList(),
        );
      }
    } catch (e) {
      lastError = tr('TUN：{0}', ['$e']);
      _notices.add(lastError!);
      _updateRuntimeFacts(
        takeoverFact: ResourceFact(
          resource: 'takeover',
          requested: true,
          observed: ResourceState.unknown,
          source: 'svc_exception',
          reason: lastError,
        ),
        errors: [
          ...runtimeFacts.errors.where((e) => e.resource != 'takeover'),
          StructuredRuntimeError(
            stage: 'takeover',
            resource: 'takeover',
            code: 'SERVICE_EXCEPTION',
            message: lastError!,
            retryable: true,
          ),
        ],
      );
    }
    notifyListeners();
  }

  Future<void> _stopTun({bool force = false}) async {
    _stopTunLeaseRenew();
    if (demoMode) return;
    if (!_tunSupported) return;
    if (!force && !(tunStatus.running || tunStatus.proxify)) return;
    final leaseId = _activeTunLeaseId ?? persistedDeployment?.tunLeaseId ?? session.instanceId;
    try {
      tunStatus = tunStatus.proxify
          ? await tunService.stopProxify(owner: session.scope, leaseId: leaseId, generation: session.generation)
          : await tunService.stop(owner: session.scope, leaseId: leaseId, generation: session.generation);
      if (!(tunStatus.running || tunStatus.proxify)) {
        _activeTunLeaseId = null;
      }
    } catch (_) {}
  }

  /// What the service runs for the current choices: the TUN (with the
  /// program rules when 进程代理 is also on), the process proxy alone, or
  /// nothing. The two capture the same packets, so the service runs one.
  String get _svcEngine => !_tunSupported
      ? 'none'
      : settings.desktopTun
          ? 'tun'
          : settings.desktopProxify
              ? 'proxify'
              : 'none';

  Future<void> _setTakeover(void Function() change) async {
    final before = _svcEngine;
    change();
    // Switching between TUN and process proxy: stop the old one first only if we own the session (F4-03).
    if (before != _svcEngine && (!core.isRunning || await session.verifyOwnership())) {
      await _stopTun();
    }
    await reapply();
    await refreshTunStatus();
  }

  /// 进程代理: only the programs in the rules are taken over. It and the
  /// TUN capture the same packets, so turning one on turns the other off.
  Future<void> setDesktopProxify(bool on) => setDesktopCapture(on ? 'proc' : 'off');

  /// TUN: every program goes through MimoX (applies right away when connected).
  Future<void> setDesktopTun(bool on) => setDesktopCapture(on ? 'tun' : 'off');

  /// 'off', 'proc' or 'tun': the one engine the service runs.
  Future<void> setDesktopCapture(String mode) => _setTakeover(() {
        settings.desktopTun = mode == 'tun';
        settings.desktopProxify = mode == 'proc';
      });

  /// After the per-program rules changed.
  Future<void> processRulesChanged() async {
    dataRevision++;
    if (_tunWanted && core.isRunning) await reapply();
    notifyListeners();
  }

  /// When the current connection started (the advanced dashboard's uptime).
  DateTime? connectedSince;

  Future<void> disconnect() => _guard(() async {
        final reqId = 'ui-disconnect-${++_cmdReqSeq}';
        await session.submit(
          CommandEnvelope(
            clientId: 'ui',
            requestId: reqId,
            catalogEpoch: session.catalogEpoch,
            command: 'disconnect',
          ),
          (ctx) async {
            if (ctx.isFenced()) {
              return SessionExecResult(
                state: ReceiptState.cancelled,
                snapshot: runtimeFacts,
                deploymentId: activeDeployment?.deploymentId,
              );
            }
            session.stopLeaseHeartbeat();
            // F4-03: Every global side effect in disconnect (sysproxy, TUN, core,
            // DeploymentStore) runs under unified cross-process fencing!
            if (_sysProxyPort != null) {
              if (!await _runFenced(ctx, () async {
                final res = await core.setSystemProxyDetailed(false);
                lastSystemProxyResult = res;
                _sysProxyPort = null;
                if (res.preservedExternal) {
                  lastError = tr('系统代理已被其他程序修改，已保留当前设置');
                  _notices.add(lastError!);
                }
              })) {
                return SessionExecResult(
                  state: ReceiptState.cancelled,
                  snapshot: runtimeFacts,
                  deploymentId: activeDeployment?.deploymentId,
                );
              }
            }
            // The TUN first too: without the core it would cut every program off.
            if (!await _runFenced(ctx, () => _stopTun())) {
              return SessionExecResult(
                state: ReceiptState.cancelled,
                snapshot: runtimeFacts,
                deploymentId: activeDeployment?.deploymentId,
              );
            }
            if (!await _runFenced(ctx, () => core.stop())) {
              return SessionExecResult(
                state: ReceiptState.cancelled,
                snapshot: runtimeFacts,
                deploymentId: activeDeployment?.deploymentId,
              );
            }
            activeDeployment = null;
            _detach();
            _dnsAdvisedNodeIds.clear();
            final sysPreserved = lastSystemProxyResult?.preservedExternal == true;
            if (!sysPreserved && activeRecoveryBarrier == null) {
              if (!await _runFenced(ctx, () async {
                persistedDeployment = null;
                await deploymentStore.clear();
              })) {
                return SessionExecResult(
                  state: ReceiptState.cancelled,
                  snapshot: runtimeFacts,
                  deploymentId: activeDeployment?.deploymentId,
                );
              }
            } else if (persistedDeployment != null) {
              final degradedRec = persistedDeployment!.copyWith(phase: DeploymentPhase.degraded);
              if (!await _runFenced(ctx, () async {
                persistedDeployment = degradedRec;
                await deploymentStore.save(degradedRec);
              })) {
                return SessionExecResult(
                  state: ReceiptState.cancelled,
                  snapshot: runtimeFacts,
                  deploymentId: activeDeployment?.deploymentId,
                );
              }
            }
            _updateRuntimeFacts(
              coreFact: const ResourceFact(resource: 'core', requested: false, observed: ResourceState.off, source: 'disconnect'),
              xrayFact: const ResourceFact(resource: 'xray', requested: false, observed: ResourceState.off, source: 'disconnect'),
              localProxyFact: const ResourceFact(resource: 'localProxy', requested: false, observed: ResourceState.off, source: 'disconnect'),
              systemProxyFact: ResourceFact(
                resource: 'systemProxy',
                requested: false,
                observed: sysPreserved ? ResourceState.unknown : ResourceState.off,
                source: 'disconnect',
                reason: sysPreserved ? lastError : null,
                userAction: sysPreserved ? 'repair_sysproxy' : null,
              ),
              takeoverFact: const ResourceFact(resource: 'takeover', requested: false, observed: ResourceState.off, source: 'disconnect'),
              errors: sysPreserved
                  ? [
                      StructuredRuntimeError(
                        stage: 'systemProxy',
                        resource: 'systemProxy',
                        code: 'SYSPROXY_EXTERNAL_MODIFIED',
                        message: lastError!,
                        userAction: 'repair_sysproxy',
                      ),
                    ]
                  : const [],
              clearConfirmed: true,
              clearRollback: true,
              clearOperation: true,
            );
            return SessionExecResult(
              state: sysPreserved ? ReceiptState.degraded : ReceiptState.succeeded,
              snapshot: runtimeFacts,
              deploymentId: null,
              errors: runtimeFacts.errors,
            );
          },
        );
      });

  /// Re-applies the active profile if running (after any change that affects it).
  Future<void> reapply() => _guard(() async {
        final reqId = 'ui-reload-${++_cmdReqSeq}';
        await session.submit(
          CommandEnvelope(
            clientId: 'ui',
            requestId: reqId,
            catalogEpoch: session.catalogEpoch,
            command: 'reload',
            payload: {'profileId': active?.id},
          ),
          (ctx) async {
            final ok = await _apply(ctx: ctx);
            if (ctx.isFenced()) {
              return SessionExecResult(
                state: ReceiptState.cancelled,
                snapshot: runtimeFacts,
                deploymentId: activeDeployment?.deploymentId,
              );
            }
            return SessionExecResult(
              state: !ok
                  ? ReceiptState.failed
                  : (runtimeFacts.isDegraded ? ReceiptState.degraded : ReceiptState.succeeded),
              snapshot: runtimeFacts,
              deploymentId: activeDeployment?.deploymentId,
              rollback: runtimeFacts.lastRollback,
              errors: runtimeFacts.errors,
            );
          },
        );
      });

  /// Attaches to a core that is already running without reloading mihomo.
  Future<void> _attachRunning() => _guard(() async {
        if (!running || api != null) return;
        final p = active;
        if (p != null) {
          try {
            final built = await applier.build(p.id, managed: settings.managed);
            if (built.ok && built.gen != null) {
              gen = built.gen;
              lastWarnings = built.warnings;
            }
          } catch (_) {
            // Fall through and attach to the live controller anyway.
          }
        }
        await _attach();
      });

  void _startLiveStreams(MihomoApi a) {
    _stopLiveStreams();
    _trafficSub = a.traffic().listen((t) {
      traffic = t;
      trafficHistory.add(t);
      if (trafficHistory.length > 60) {
        trafficHistory.removeAt(0);
        droppedTrafficSamples++;
      }
      notifyListeners();
    }, onError: (_) {});
    _logSub = a.logs(level: 'info').listen((l) {
      recentLogs.add(l);
      if (recentLogs.length > _maxRecentLogs) {
        final overflow = recentLogs.length - _maxRecentLogs;
        recentLogs.removeRange(0, overflow);
        droppedLogLines += overflow;
      }
    }, onError: (_) {});
    _statsTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (uiBackground) return;
      try {
        stats = await a.stats();
        notifyListeners();
      } catch (_) {}
    });
  }

  void _stopLiveStreams() {
    _trafficSub?.cancel();
    _trafficSub = null;
    _logSub?.cancel();
    _logSub = null;
    _statsTimer?.cancel();
    _statsTimer = null;
  }

  Future<void> _attach() async {
    _detach();
    final ep = await core.endpoint();
    if (ep == null) return;
    final a = MihomoApi(ep);
    api = a;
    await _loadNodeIndex();
    await refreshGroups();
    if (!uiBackground) {
      _startLiveStreams(a);
    } else {
      _scheduleLightweightExit();
    }
  }

  void _detach() {
    _cancelLightweightExit();
    _stopLiveStreams();
    stats = NetStats.zero;
    api?.close();
    api = null;
    if (!core.isRunning) connectedSince = null;
    // The node list stays until the next one is ready (offline or live):
    // clearing it here made the globe and the current node flash empty
    // while connecting.
    traffic = const Traffic(0, 0);
    trafficHistory.clear();
    // Back to the offline view of the nodes.
    if (!_disposed && !_shuttingDown) {
      unawaited(Future<void>.delayed(Duration.zero, loadOfflineGroups));
    }
  }

  /// A display setting changed (no reload needed): redraw the pages.
  void displayChanged() => notifyListeners();

  /// After a node's favourite / hidden flag changed: the 代理 page reads them
  /// from [nodeByName].
  Future<void> reloadNodeIndex() async {
    await _loadNodeIndex();
    notifyListeners();
  }

  Future<void> _loadNodeIndex() async {
    final g = gen;
    if (g == null) return;
    final ids = g.nodeIdByName.values.toList();
    final rows = await (db.select(db.nodes)..where((n) => n.id.isIn(ids))).get();
    final byId = {for (final r in rows) r.id: r};
    nodeByName = {for (final e in g.nodeIdByName.entries) if (byId[e.value] != null) e.key: byId[e.value]!};
  }

  /// Deterministic snapshot tag (SHA-256) for the notification card so an
  /// unread card pick survives UI process restarts while still invalidating
  /// when the profile, exit group, or its node list changes.
  int _cardSnapshotVersion(int profileId, String group, List<int> nodeIds) {
    final b = sha256.convert(utf8.encode('$profileId\x00$group\x00${nodeIds.join(',')}')).bytes;
    return ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) & 0x7fffffff;
  }

  Future<void> refreshGroups({bool syncCardPick = true}) async {
    final a = api;
    if (a == null) return;
    final (g, d) = await a.proxies();
    groups = g;
    delays = {...delays, ...d};
    _syncCard();
    notifyListeners();
    // A node chosen on the notification card becomes the stored choice
    // (only when it belongs to this profile and snapshot, and acked only
    // after persistence succeeds).
    final c = core;
    if (syncCardPick && c is AndroidCore) {
      final pick = await c.peekCardPick();
      if (pick != null) {
        final curProfile = active?.id;
        final pg = primaryGroup;
        final names = {for (final x in groups) x.name};
        final cardNodes = pg == null
            ? const <String>[]
            : [for (final m in pg.members) if (!names.contains(m) && !builtinOutbounds.contains(m)) m];
        final cardNodeIds = [for (final m in cardNodes) gen?.nodeIdByName[m] ?? -1];
        final expectedVer = curProfile == null || pg == null
            ? -1
            : _cardSnapshotVersion(curProfile, pg.name, cardNodeIds);
        final matchesProfile =
            curProfile != null && pick.profileId == curProfile && pick.version == expectedVer;
        if (!matchesProfile) {
          await c.ackCardPick(pick.seq);
          return;
        }
        final grp = groups.where((x) => x.name == pick.group).firstOrNull;
        final resolved = (pick.nodeId != null ? gen?.nameByNodeId[pick.nodeId] : null) ?? pick.node;
        if (grp == null || !grp.members.contains(resolved)) {
          await c.ackCardPick(pick.seq);
          return;
        }
        final ok = await _persistSelection(active!, pick.group, resolved, applyApi: grp.now != resolved);
        if (ok) await c.ackCardPick(pick.seq);
      }
    }
  }

  String? _cardSent;

  /// Android: the notification card switches nodes in the exit group (its
  /// own node members, not sub-groups or DIRECT / REJECT).
  void _syncCard() {
    final c = core;
    if (c is! AndroidCore) return;
    final p = active;
    final g = primaryGroup;
    final names = {for (final x in groups) x.name};
    final nodes = g == null ? const <String>[] : [for (final m in g.members) if (!names.contains(m) && !builtinOutbounds.contains(m)) m];
    final nodeIds = [for (final m in nodes) gen?.nodeIdByName[m] ?? -1];
    final ver = p == null || g == null ? 0 : _cardSnapshotVersion(p.id, g.name, nodeIds);
    final key = p == null || g == null || nodes.isEmpty
        ? ''
        : '${p.id}/$ver/${g.name}\n${nodes.join('\n')}\n${nodeIds.join(',')}';
    if (key == _cardSent) return;
    _cardSent = key;
    c.setCard(
      key.isEmpty ? null : g!.name,
      nodes,
      profileId: p?.id ?? -1,
      version: ver,
      nodeIds: nodeIds,
    );
  }

  Future<bool> _persistSelection(Profile p, String group, String member, {bool applyApi = true}) async {
    final a = api;
    if (a == null) return false;
    if (applyApi) {
      try {
        await a.select(group, member);
      } on MihomoApiException catch (e) {
        lastError = tr('选择失败：{0}', [e.message]);
        notifyListeners();
        return false;
      }
    }
    final id = gen?.nodeIdByName[member];
    final ref = id != null ? NodeRef(id) : (builtinOutbounds.contains(member) ? BuiltinRef(member) : GroupRef(member));
    final auto = groups.where((g) => g.name == group).firstOrNull?.isAuto ?? false;
    await repo.saveSelection(p.id, group, ref, fixed: auto);
    await refreshGroups(syncCardPick: false);
    return true;
  }

  /// SPEC §3.6: select through the API and remember the choice by node id.
  /// On url-test / fallback this pins the group (F-PRX-4).
  Future<void> select(String group, String member) async {
    final a = api;
    final p = active;
    if (p == null) return;
    if (a == null) return _selectOffline(p, group, member);
    // An explicit in-app selection supersedes any older unread notification card tap.
    final c = core;
    if (c is AndroidCore) await c.ackCardPick(null);
    await _persistSelection(p, group, member, applyApi: true);
  }

  /// Not connected: remember the choice (connecting applies it through
  /// restoreSelections) and show it right away.
  Future<void> _selectOffline(Profile p, String group, String member) async {
    final id = gen?.nodeIdByName[member];
    final ref = id != null ? NodeRef(id) : (builtinOutbounds.contains(member) ? BuiltinRef(member) : GroupRef(member));
    final g = groups.where((x) => x.name == group).firstOrNull;
    await repo.saveSelection(p.id, group, ref, fixed: g?.isAuto ?? false);
    groups = [
      for (final x in groups)
        x.name == group ? ProxyGroup(x.name, x.type, member, x.members, fixed: x.isAuto ? member : x.fixed) : x,
    ];
    notifyListeners();
  }

  /// Before connecting: the active profile's groups and nodes, built from
  /// the generated config and the saved choices, so the globe and the node
  /// lists can show and switch nodes offline. The live core replaces them
  /// once connected.
  Future<void> loadOfflineGroups() async {
    if (api != null) return;
    final p = active;
    if (p == null) {
      groups = const [];
      notifyListeners();
      return;
    }
    try {
      final out = await applier.build(p.id, managed: settings.managed);
      final g = out.gen;
      if (!out.ok || g == null || g.yaml == null || api != null) return;
      final y = tryLoadYamlMap(g.yaml!);
      if (y == null) return;
      final sels = await repo.selections(p.id);
      final proxyNames = [for (final x in (y['proxies'] as List? ?? const [])) if (x is Map) '${x['name']}'];
      _offlineProxies = {
        for (final x in (y['proxies'] as List? ?? const []))
          if (x is Map) '${x['name']}': Map<String, Object?>.from(x),
      };
      final out2 = <ProxyGroup>[];
      for (final x in (y['proxy-groups'] as List? ?? const [])) {
        if (x is! Map) continue;
        final name = '${x['name']}';
        var members = [for (final m in (x['proxies'] as List? ?? const [])) '$m'];
        if (members.isEmpty && x['include-all'] == true) members = proxyNames;
        final saved = switch (sels[name]) {
          NodeRef(:final nodeId) => g.nameByNodeId[nodeId],
          GroupRef(:final name) => name,
          BuiltinRef(:final name) => name,
          _ => null,
        };
        final type = switch ('${x['type']}') {
          'select' => 'Selector',
          'url-test' => 'URLTest',
          'fallback' => 'Fallback',
          'load-balance' => 'LoadBalance',
          'relay' => 'Relay',
          final t => t,
        };
        final now = saved != null && members.contains(saved) ? saved : members.firstOrNull;
        out2.add(ProxyGroup(name, type, now, members, fixed: type != 'Selector' && saved != null ? saved : null));
      }
      if (api != null) return;
      gen = g;
      groups = out2;
      await _loadNodeIndex();
      notifyListeners();
    } catch (_) {
      // Offline preview only; connecting reports real problems.
    }
  }

  /// F-PRX-4 "恢复自动".
  Future<void> unfix(String group) async {
    final a = api;
    final p = active;
    if (p == null) return;
    if (a != null) {
      try {
        await a.unfix(group);
      } on MihomoApiException catch (e) {
        lastError = tr('恢复自动失败：{0}', [e.message]);
        notifyListeners();
        return;
      }
    }
    await (db.delete(db.selections)..where((s) => s.profileId.equals(p.id) & s.groupName.equals(group))).go();
    if (a != null) {
      await refreshGroups();
    } else {
      groups = [
        for (final x in groups) x.name == group ? ProxyGroup(x.name, x.type, x.now, x.members, fixed: null) : x,
      ];
      notifyListeners();
    }
  }

  /// Specs of the current profile's proxies, by name, for testing while
  /// disconnected (from the config built for the offline groups).
  Map<String, Map<String, Object?>> _offlineProxies = const {};

  /// Tests proxies without connecting: the core builds each one on its
  /// own and fetches the test URL through it. Xray nodes (they need the
  /// running plugin) and chains are left untested.
  Future<void> _testOffline(Iterable<String> names) async {
    if (_offlineProxies.isEmpty) await loadOfflineGroups();
    final specs = <Map<String, Object?>>[];
    for (final n in names.toSet()) {
      final p = _offlineProxies[n];
      if (p == null || p['dialer-proxy'] != null) continue;
      // The Xray plugin's local socks entry: only alive while connected.
      if (p['type'] == 'socks5' && (p['server'] == '127.0.0.1' || p['server'] == 'localhost')) continue;
      specs.add(p);
    }
    if (specs.isEmpty) return;
    final ids = [for (final p in specs) '${p['name']}'];
    testing.addAll(ids);
    notifyListeners();
    try {
      final r = await core.call({
        'method': 'delay',
        'proxies': specs,
        'url': settings.testUrl,
        'timeoutMs': settings.testTimeoutMs,
        'concurrency': settings.testConcurrency.clamp(1, 64),
      });
      final d = r['delays'];
      if (d is Map) {
        for (final n in ids) {
          delays[n] = (d[n] as num?)?.toInt() ?? -1;
        }
      } else if (r['error'] != null) {
        lastError = tr('测速失败：{0}', [r['error']]);
      }
    } catch (e) {
      lastError = tr('测速失败：{0}', ['$e']);
    } finally {
      testing.removeAll(ids);
      notifyListeners();
    }
  }

  /// F-PRX-3: tests a group (all members at once) or a single proxy.
  Future<void> testGroup(ProxyGroup g) async {
    final a = api;
    if (a == null) {
      testing.add(g.name);
      notifyListeners();
      try {
        await _testOffline(g.members);
      } finally {
        testing.remove(g.name);
        notifyListeners();
      }
      return;
    }
    testing.add(g.name);
    notifyListeners();
    try {
      final r = await a.groupDelay(g.name, url: settings.testUrl, timeoutMs: settings.testTimeoutMs);
      for (final m in g.members) {
        delays[m] = r[m] ?? -1;
      }
      await refreshGroups();
      final failed = [for (final m in g.members) if ((r[m] ?? -1) <= 0) m];
      await _autoEngine(failed);
      final stillFailed = [for (final m in failed) if ((delays[m] ?? -1) <= 0) m];
      if (stillFailed.isNotEmpty) {
        await _diagnoseFailedNodes(stillFailed, allowAutoSwitch: stillFailed.length == g.members.length);
      }
    } finally {
      testing.remove(g.name);
      notifyListeners();
    }
  }

  Future<void> testOne(String proxy, {bool autoSwitch = true}) async {
    final a = api;
    if (a == null) return _testOffline([proxy]);
    testing.add(proxy);
    notifyListeners();
    try {
      final d = await a.delay(proxy, url: settings.testUrl, timeoutMs: settings.testTimeoutMs);
      delays[proxy] = d ?? -1;
      if (autoSwitch && (d ?? -1) <= 0) {
        await _autoEngine([proxy]);
        if ((delays[proxy] ?? -1) <= 0) {
          await _diagnoseFailedNodes([proxy], allowAutoSwitch: true);
        }
      }
    } finally {
      testing.remove(proxy);
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------- auto engine (F-PRX-12)

  /// Short messages for the user, shown as a snack bar by the home shell.
  final _notices = StreamController<String>.broadcast();

  /// The chosen takeover cannot start: 'service' (not installed) or 'ndis'
  /// (the process proxy's driver is missing). The shell offers to install
  /// it right away, instead of the connection failing quietly.
  final _takeoverNeeds = StreamController<String>.broadcast();
  final _dnsAdvisories = StreamController<DnsAdvisory>.broadcast();
  Stream<String> get takeoverNeeds => _takeoverNeeds.stream;
  Stream<String> get notices => _notices.stream;
  Stream<DnsAdvisory> get dnsAdvisories => _dnsAdvisories.stream;

  bool _autoEngineBusy = false;
  bool _dnsGuardBusy = false;
  DateTime? _dnsAutoTriedAt;
  final _dnsAdvisedNodeIds = <int>{};

  @visibleForTesting
  DnsProbeFn? dnsProbeOverride;

  /// When each node was last tried on Xray by [_autoEngine]; a node that
  /// neither engine reaches is not retried (with two reloads) on every test.
  final _xrayTriedAt = <int, DateTime>{};

  /// Nodes on the auto engine that mihomo just failed to reach are retried
  /// on the Xray plugin; the ones Xray reaches stay there ('auto:xray'), the
  /// others go back. Users see a dead node, not a core problem, so MimoX
  /// switches for them instead of asking.
  Future<void> _autoEngine(List<String> failed) async {
    if (_autoEngineBusy || failed.isEmpty || api == null) return;
    final now = DateTime.now();
    final cands = xrayRetryCandidates(failed, nodeByName, _xrayTriedAt, now: now);
    if (cands.isEmpty) return;
    _autoEngineBusy = true;
    try {
      for (final n in cands.values) {
        _xrayTriedAt[n.id] = now;
      }
      final ok = await tryOnXray(
        cands,
        setEngine: repo.setEngine,
        reapply: _apply,
        delay: (name) async => api?.delay(name, url: settings.testUrl, timeoutMs: settings.testTimeoutMs),
      );
      delays.addAll(ok);
      dataRevision++;
      if (ok.isNotEmpty) _notices.add(tr('「{0}」用 mihomo 连不上，已自动改由 Xray 内核运行', [ok.keys.join('」「')]));
      await refreshGroups();
    } catch (e) {
      lastError = '$e';
    } finally {
      _autoEngineBusy = false;
      notifyListeners();
    }
  }

  /// After connecting or switching: the node the main group is using right
  /// now gets one test, so a node only Xray reaches is switched automatically,
  /// and DNS hijack / poisoning is detected or advised before the user decides
  /// the node is broken.
  Future<void> _checkNodeInUse() async {
    final a = api;
    if (a == null) return;
    var name = primaryGroup?.now;
    for (var hops = 0; name != null && hops < 8; hops++) {
      final g = groups.where((x) => x.name == name).firstOrNull;
      if (g == null) break;
      name = g.now;
    }
    final n = name == null ? null : nodeByName[name];
    if (n == null) return;
    final xrayEligible = n.engine == engineAuto && canRunOnXray(n) && !runsOnXray(n);
    final dnsEligible = !demoMode && bareDomainHostForNode(n) != null;
    if (!xrayEligible && !dnsEligible) return;
    final d = await a.delay(name!, url: settings.testUrl, timeoutMs: settings.testTimeoutMs);
    if ((d ?? -1) > 0) return;
    if (xrayEligible) {
      await _autoEngine([name]);
      if ((delays[name] ?? -1) > 0) return;
    }
    if (dnsEligible) {
      await _diagnoseFailedNodes([name], allowAutoSwitch: true);
    }
  }

  List<String> _runningProxyServerNameservers() {
    final dns = gen?.config['dns'];
    if (dns is! Map) return const [];
    final psn = dns['proxy-server-nameserver'];
    if (psn is! List) return const [];
    return [for (final x in psn) x.toString().trim().toLowerCase()];
  }

  /// Smart DNS self-healing & poisoning advisor:
  /// - If local UDP/53 DNS is hijacked/broken (or system DNS conflicts with
  ///   direct overseas DoH), trials the matching DoH preset and keeps it ONLY
  ///   when the failed node actually recovers (`delay > 0`); otherwise rolls
  ///   back cleanly to `system`.
  /// - If a bare WireGuard/OpenVPN or commercial VPN domain cannot be fixed
  ///   automatically on an unflipped network, emits a one-time actionable
  ///   [DnsAdvisory] prompting the user to set a chained front proxy.
  Future<void> _diagnoseFailedNodes(List<String> failed, {required bool allowAutoSwitch}) async {
    if (demoMode || _dnsGuardBusy || api == null || !running || failed.isEmpty) return;

    (String name, Node node, String host)? pick;
    for (final name in failed) {
      final n = nodeByName[name];
      if (n == null) continue;
      final host = bareDomainHostForNode(n);
      if (host == null) continue;
      final proto = n.type.toLowerCase();
      final highPriority = proto == 'wireguard' || proto == 'openvpn' || isLikelyCommercialVpnHost(host);
      pick ??= (name, n, host);
      if (highPriority) {
        pick = (name, n, host);
        break;
      }
    }
    if (pick == null) return;
    final (nodeName, node, host) = pick;

    final psn = _runningProxyServerNameservers();
    final isSystemOnly = psn.length == 1 && psn.first == 'system';
    final usingCustomCnDoh = !isSystemOnly &&
        psn.any((s) => s.contains('223.5.5.5') || s.contains('223.6.6.6') || s.contains('doh.pub') || s.contains('119.29.29.29'));
    final now = DateTime.now();
    final cooldownOk = _dnsAutoTriedAt == null || now.difference(_dnsAutoTriedAt!) >= const Duration(minutes: 10);
    final canAutoSwitch = allowAutoSwitch && settings.dnsYaml == null && isSystemOnly && cooldownOk;

    if (!canAutoSwitch && _dnsAdvisedNodeIds.contains(node.id)) return;

    final hasFrontCandidates = nodeByName.values.any(
      (other) => other.id != node.id && other.type.toLowerCase() != 'http',
    );

    _dnsGuardBusy = true;
    try {
      final prevDnsYaml = settings.dnsYaml;
      var triedPreset = false;
      final outcome = await runDnsGuard(
        nodeName: nodeName,
        node: node,
        host: host,
        canAutoSwitchPreset: canAutoSwitch,
        usingCustomCnDoh: usingCustomCnDoh,
        hasFrontCandidates: hasFrontCandidates,
        recentLogLines: [for (final l in recentLogs) l.payload],
        probe: dnsProbeOverride ?? probeDnsHealth,
        applyPreset: (preset) async {
          if (preset != null) {
            triedPreset = true;
            // Only change `proxy-server-nameserver` (node endpoint resolution);
            // never overwrite `direct-nameserver` / `nameserver` so domestic
            // apps (WeChat, Xiaohongshu, Weibo) are never routed to overseas CDNs.
            final psn = switch (preset) {
              DnsPreset.overseasDoh => const ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
              DnsPreset.cnDoh => const ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query'],
              DnsPreset.system => const ['system'],
            };
            settings.dnsYaml = toYaml(defaultDnsWithProxyServerNameservers(psn, ipv6: settings.ipv6));
          } else {
            settings.dnsYaml = prevDnsYaml;
          }
          final ok = await _apply();
          if (!ok) {
            settings.dnsYaml = prevDnsYaml;
            return false;
          }
          if (preset != null) {
            // Confirm the preset actually took effect (e.g. not shadowed by a
            // subscription's own `dns:` block when `dnsForce` is off).
            final updatedPsn = _runningProxyServerNameservers();
            if (updatedPsn.length == 1 && updatedPsn.first == 'system') {
              settings.dnsYaml = prevDnsYaml;
              return false;
            }
          }
          return true;
        },
        delay: (name) async => api?.delay(name, url: settings.testUrl, timeoutMs: settings.testTimeoutMs),
      );

      if (triedPreset) _dnsAutoTriedAt = DateTime.now();

      if (outcome.switchedPreset != null) {
        delays[nodeName] = outcome.delayMs!;
        await refreshGroups();
        final msg = outcome.switchedPreset == DnsPreset.overseasDoh
            ? tr('检测到系统 DNS 返回异常地址，已自动切换为「海外 DoH」并恢复连接')
            : tr('检测到本地 DNS 异常，已自动切换为「国内防劫持 DoH」并恢复连接');
        _notices.add(msg);
      } else if (outcome.advisory != null && _dnsAdvisedNodeIds.add(outcome.advisory!.nodeId)) {
        _dnsAdvisories.add(outcome.advisory!);
      }
    } catch (_) {
      // Never surface background DNS probe errors as fatal connection errors.
    } finally {
      _dnsGuardBusy = false;
      notifyListeners();
    }
  }

  /// F-RUN-2. Managed by the app (mihomo's embed mode refuses PATCH /configs).
  Future<void> setRunMode(String mode) async {
    settings.runMode = mode;
    await reapply();
  }

  /// The group shown as "默认出口" on the home page (SPEC §7): the profile's
  /// primary group, else the target of MATCH, else the first group.
  ProxyGroup? get primaryGroup {
    if (groups.isEmpty) return null;
    final want = active?.primaryGroup;
    if (want != null) {
      final g = groups.where((g) => g.name == want).firstOrNull;
      if (g != null) return g;
    }
    final m = gen?.matchTarget;
    return groups.where((g) => g.name == m).firstOrNull ?? groups.first;
  }

  /// Follows a group's current choice down to a leaf ("节点选择 → 自动选择 → 香港 01").
  List<String> chainOf(String group) {
    final byName = {for (final g in groups) g.name: g};
    final out = <String>[];
    var cur = byName[group]?.now;
    while (cur != null && !out.contains(cur)) {
      out.add(cur);
      cur = byName[cur]?.now;
    }
    return out;
  }

  /// Every proxy (not group, not DIRECT / REJECT) reachable from [group].
  List<String> leavesOf(String group) {
    final byName = {for (final g in groups) g.name: g};
    final out = <String>[];
    final seen = <String>{};
    void walk(String name) {
      if (!seen.add(name)) return;
      final g = byName[name];
      if (g == null) {
        if (!builtinOutbounds.contains(name)) out.add(name);
        return;
      }
      g.members.forEach(walk);
    }

    walk(group);
    return out;
  }

  /// Earth mode: makes [leaf] the exit of the primary group, selecting along
  /// the shortest path of groups that leads to it ("节点选择 → 香港 → HK 01").
  Future<void> selectLeaf(String leaf) async {
    final root = primaryGroup;
    if (root == null) return;
    final byName = {for (final g in groups) g.name: g};
    final prev = <String, String>{};
    final queue = [root.name];
    final seen = {root.name};
    while (queue.isNotEmpty) {
      final cur = queue.removeAt(0);
      if (cur == leaf) break;
      for (final m in byName[cur]?.members ?? const <String>[]) {
        if (!seen.add(m)) continue;
        prev[m] = cur;
        if (byName.containsKey(m) || m == leaf) queue.add(m);
      }
    }
    if (!prev.containsKey(leaf)) return;
    final steps = <(String, String)>[];
    for (var n = leaf; prev[n] != null; n = prev[n]!) {
      steps.add((prev[n]!, n));
    }
    // Innermost first, so the outer group switches to a group already set.
    for (final (g, m) in steps) {
      final grp = byName[g];
      if (grp == null || (!grp.isSelect && !grp.isAuto) || grp.now == m) continue;
      await select(g, m);
    }
  }

  /// Tests a set of proxies a few at a time.
  Future<void> testMany(List<String> names) async {
    if (api == null) return _testOffline(names);
    final k = settings.testConcurrency.clamp(1, 64);
    for (var i = 0; i < names.length; i += k) {
      await Future.wait([for (final n in names.skip(i).take(k)) testOne(n, autoSwitch: false)]);
    }
    final failed = [for (final n in names) if ((delays[n] ?? -1) <= 0) n];
    if (failed.isNotEmpty) await _autoEngine(failed);
  }

  // ---------------------------------------------------------------- profiles

  /// Makes a profile current. The library card means "the whole library".
  Future<void> setActive(int id) => _switchTo(id, solo: null);

  /// docs/M3.3.md R6: run a single own node (library rules, only this node).
  Future<void> activateNode(int nodeId) async => _switchTo(libraryId ?? await repo.libraryId(), solo: nodeId);

  Future<void> _switchTo(int id, {required int? solo}) => _guard(() async {
        final reqId = 'ui-switch-${++_cmdReqSeq}';
        await session.submit(
          CommandEnvelope(
            clientId: 'ui',
            requestId: reqId,
            catalogEpoch: session.catalogEpoch,
            command: 'switch',
            payload: {'profileId': id, 'solo': ?solo},
          ),
          (ctx) async {
            // Capture the exact running deployment A before switching to B (R1 / M1-WIN-01):
            // the screen, database, and runtimeFacts must reflect what is actually verified running.
            final prevId = active?.id;
            final prevSolo = profiles.where((p) => p.id == libraryId).firstOrNull?.soloNode;
            final prevGen = gen;
            final prevDeployment = activeDeployment;
            Future<void> restoreSelectionMeta({bool reloadCore = false}) async {
              if (libraryId != null) await repo.setSolo(libraryId!, prevSolo);
              if (prevId != null) await repo.setActive(prevId);
              await refreshProfiles();
              if (reloadCore && core.isRunning) {
                await _apply(previousDeploymentOverride: prevDeployment);
              }
            }

            if (id == libraryId) await repo.setSolo(id, solo);
            await repo.setActive(id);
            if (core is AndroidCore) await (core as AndroidCore).ackCardPick(null);
            await refreshProfiles();
            final wasRunning = core.isRunning;
            bool ok;
            try {
              // The new profile's rule sets would otherwise be downloaded by the
              // core during the reload, which then blocks until they arrive.
              if (wasRunning) {
                switching = true;
                notifyListeners();
                try {
                  await prefetchRuleSets(this, viaProxy: Platform.isAndroid ? null : _viaProxy);
                } finally {
                  switching = false;
                }
              }
              ok = await _apply(previousDeploymentOverride: prevDeployment, ctx: ctx);
              if (ctx.isFenced()) {
                return SessionExecResult(
                  state: ReceiptState.cancelled,
                  snapshot: runtimeFacts,
                  deploymentId: activeDeployment?.deploymentId,
                );
              }
            } catch (e) {
              if (wasRunning) {
                if (!identical(gen, prevGen)) {
                  await restoreSelectionMeta(reloadCore: true);
                } else {
                  await restoreSelectionMeta();
                }
              }
              rethrow;
            }
            if (!ok && wasRunning) {
              final why = lastError ?? '';
              final rb = _lastApplyOutcome?.rollback;
              if (rb != null && rb.succeeded && prevDeployment != null) {
                await restoreSelectionMeta();
                activeDeployment = prevDeployment;
                gen = prevDeployment.gen;
                lastError = tr('切换没有生效，仍在使用原来的配置：{0}', [why]);
                _updateRuntimeFacts(lastRollback: rb);
              } else {
                final rbWhy = rb?.error ?? tr('无法确认当前运行的配置');
                lastError = tr('切换失败（{0}），恢复原配置也失败（{1}）', [why, rbWhy]);
                _updateRuntimeFacts(
                  lastRollback: rb,
                  clearConfirmed: true,
                );
              }
            }
            return SessionExecResult(
              state: !ok
                  ? ReceiptState.failed
                  : (runtimeFacts.isDegraded ? ReceiptState.degraded : ReceiptState.succeeded),
              snapshot: runtimeFacts,
              deploymentId: activeDeployment?.deploymentId,
              rollback: runtimeFacts.lastRollback,
              errors: runtimeFacts.errors,
            );
          },
        );
      });

  /// True while a profile switch prefetches rule sets (shown on the home page).
  bool switching = false;

  Future<UpdateReport?> addSubscription(String url, {String? userAgent}) async {
    UpdateReport? report;
    await _guard(() async {
      final id = await repo.createSubscription(url: url.trim(), userAgent: userAgent ?? 'clash.meta');
      try {
        report = await repo.refreshSubscription(id, viaProxy: _viaProxy);
      } finally {
        await refreshProfiles();
      }
    });
    return report;
  }

  Future<UpdateReport?> updateSubscription(int id) async {
    UpdateReport? report;
    await _guard(() async {
      try {
        report = await repo.refreshSubscription(id, viaProxy: _viaProxy);
      } finally {
        await refreshProfiles();
      }
      if (await _affectsActive(id)) await _apply();
    });
    return report;
  }

  /// Whether updating subscription [id] changes what runs: the active
  /// profile is it or borrows its rules (SPEC §3.8.2), or the running config
  /// uses one of its nodes (picked into the node library, added to a group)
  /// or a node that the update removed (review 0.7.5 #8).
  Future<bool> _affectsActive(int id) async {
    final a = active;
    if (a == null) return false;
    if (a.id == id || a.ruleSource == 'borrow:$id') return true;
    final used = gen?.nodeIdByName.values.toSet() ?? const <int>{};
    if (used.isEmpty) return false;
    if ((await repo.nodesOf(id)).any((n) => used.contains(n.id))) return true;
    for (final n in used) {
      if (await repo.node(n) == null) return true;
    }
    return false;
  }

  /// F-PRO-2: updates due subscriptions in the background while the app runs.
  /// Failures stay on the card (`last_error`); nothing running is touched.
  Future<void> runAutoUpdate() async {
    if (!settings.autoUpdate || busy) return;
    final gen = repo.generation;
    final due = await repo.dueSubscriptions(DateTime.now());
    var touchedActive = false;
    for (final p in due) {
      if (repo.generation != gen) return;
      try {
        await repo.refreshSubscription(p.id, viaProxy: _viaProxy);
        if (repo.generation != gen) return;
        touchedActive |= await _affectsActive(p.id);
      } on StaleRefreshException {
        return;
      } catch (_) {
        // recorded in last_error by the repo
      }
    }
    if (repo.generation != gen) return;
    if (due.isNotEmpty) await refreshProfiles();
    if (touchedActive) await reapply();
  }

  Future<List<String>> deleteProfile(int id) async {
    var reverted = const <String>[];
    await _guard(() async {
      if (id == libraryId) throw StateError(tr('节点库不能删除'));
      final wasActive = active?.id == id;
      final affected = wasActive || await _affectsActive(id);
      reverted = await repo.deleteProfile(id);
      if (wasActive && libraryId != null) await repo.setActive(libraryId!);
      await refreshProfiles();
      if (affected || reverted.contains(active?.name)) await _apply();
    });
    return reverted;
  }

  Future<void> saveProfileSettings(int id,
          {String? name, String? url, String? userAgent, bool? autoUpdate, int? intervalMin, bool? useProxy}) =>
      _guard(() async {
        await repo.updateProfileSettings(id,
            name: name, url: url, userAgent: userAgent, autoUpdate: autoUpdate, intervalMin: intervalMin, useProxy: useProxy);
        await refreshProfiles();
      });

  /// F-PRO-4: subscription downloads go through the local mixed port while connected.
  String? get _viaProxy => running ? '127.0.0.1:${settings.mixedPort}' : null;

  Future<void> setPrimaryGroup(String? name) async {
    final p = active;
    if (p == null) return;
    await (db.update(db.profiles)..where((x) => x.id.equals(p.id))).write(ProfilesCompanion(primaryGroup: Value(name)));
    await refreshProfiles();
  }

  // ---------------------------------------------------------------- borrowing (SPEC §3.8.2)

  Future<void> setRuleSource(int profileId, String source) => _guard(() async {
        await repo.setRuleSource(profileId, source);
        await refreshProfiles();
        if (active?.id == profileId) await _apply();
      });

  Future<void> setBorrowEntry(int profileId, String group, BorrowMode mode, {List<int> nodeIds = const []}) =>
      _guard(() async {
        await repo.setBorrowEntry(profileId, group, mode, nodeIds: nodeIds);
        if (active?.id == profileId) await _apply();
      });

  Future<void> resetBorrowEntry(int profileId, String group) => _guard(() async {
        await repo.resetBorrowEntry(profileId, group);
        if (active?.id == profileId) await _apply();
      });

  // ---------------------------------------------------------------- nodes

  /// Runs a node edit, then re-applies so the running config shows it.
  Future<void> editNodes(Future<void> Function() body) => _guard(() async {
        await body();
        dataRevision++;
        await _apply();
        notifyListeners();
      });

  /// Name of the single own node in use, when the library runs one node.
  String? soloName;

  /// Name shown for the current profile ("节点库", a node, or the profile's).
  String get activeLabel {
    final p = active;
    if (p == null) return tr('未选择配置');
    if (p.kind != 'library') return p.name;
    return soloName ?? tr('节点库');
  }

  Future<void> reorderNodes(List<int> ids) => editNodes(() => repo.reorderNodes(ids));
  Future<void> addLibraryPick(int nodeId) => editNodes(() => repo.addLibraryPick(nodeId));
  Future<void> removeLibraryPick(int nodeId) => editNodes(() => repo.removeLibraryPick(nodeId));

  /// Bumped whenever nodes, picks or profiles change, so pages that cache
  /// database reads know when to reload.
  int dataRevision = 0;

  /// docs/M3.2.md R7.
  Future<void> setLibraryPicks(List<int> nodeIds) => editNodes(() => repo.setLibraryPicks(nodeIds));

  // ---------------------------------------------------------------- import (SPEC §2.2 F-IMP-8)

  /// Imports the confirmed preview items. Nodes become own nodes (自建节点)
  /// and, when [addToLibrary] is set, are also added to the node library.
  /// Subscriptions are imported as they are.
  ///
  /// [ambiguousAsProxy] holds the line numbers of ambiguous http(s) URLs the
  /// user marked as "HTTP proxy"; the others are treated as subscriptions.
  Future<String> confirmImport(
    List<ImportItem> items, {
    bool addToLibrary = false,
    Set<int> ambiguousAsProxy = const {},
    String? subscriptionName,
  }) async {
    final nodes = <NodeInput>[
      for (final i in items)
        if (i.kind == ImportKind.node) NodeInput(i.node!, raw: i.source, xray: i.xray, xrayOnly: i.xrayOnly),
      // SPEC F-IMP-6: the outbounds of an Xray config run on Xray by default;
      // the ones mihomo can also read can be switched over.
      for (final i in items)
        if (i.kind == ImportKind.xrayJson)
          for (final n in i.xrayJson!.nodes)
            NodeInput(n.mihomo ?? xraySummary(n.outbound, name: n.name), xray: n.outbound, xrayOnly: n.mihomo == null, engine: engineAutoXray),
      for (final i in items)
        if (i.kind == ImportKind.singboxJson)
          for (final (idx, spec) in i.singboxJson!.nodes.indexed)
            NodeInput(spec, xray: i.singboxJson!.xrays[idx]),
    ];
    final subs = <String>[
      for (final i in items)
        if (i.kind == ImportKind.subscriptionUrl || (i.kind == ImportKind.ambiguousUrl && !ambiguousAsProxy.contains(i.line)))
          i.source,
    ];
    final errors = <String>[];
    for (final i in items) {
      if (i.kind == ImportKind.ambiguousUrl && ambiguousAsProxy.contains(i.line)) {
        try {
          nodes.add(NodeInput(parseShareLink(i.source)));
        } on FormatException catch (e) {
          errors.add(tr('第 {0} 行：{1}', [i.line, e.message]));
        }
      }
    }
    var added = 0;
    await _guard(() async {
      if (nodes.isNotEmpty) {
        final ids = await repo.addNodesToLibrary(nodes, pick: false);
        added = ids.length;
        if (addToLibrary) {
          for (final id in ids) {
            await repo.addLibraryPick(id);
          }
        }
      }
      final suggestedName = subscriptionName?.trim();
      for (final url in subs) {
        try {
          final id = await repo.createSubscription(
            url: url,
            name: subs.length == 1 && suggestedName != null && suggestedName.isNotEmpty ? suggestedName : null,
          );
          await repo.refreshSubscription(id, viaProxy: _viaProxy);
        } catch (e) {
          errors.add(tr('订阅导入失败：{0}', [e]));
        }
      }
      await refreshProfiles();
      await _apply();
    });
    return [
      if (added > 0) addToLibrary ? tr('已导入 {0} 个自建节点，并加入节点库', [added]) : tr('已导入 {0} 个自建节点', [added]),
      ...errors,
    ].join('\n');
  }

  /// Saves a node built in the form editor to the library (F-PRX-7).
  Future<void> createNode(ProxyMap spec, {bool addToLibrary = false}) => editNodes(() async {
        final ids = await repo.addToLibrary([spec], pick: false);
        if (addToLibrary) await repo.addLibraryPick(ids.single);
      });

  /// F-PRX-7: a node filled in by hand (NodeBuilderPage). [mihomo] is null
  /// when only Xray can run it; [engine] is 'auto' for the recommended core.
  Future<void> createBuiltNode({
    ProxyMap? mihomo,
    XrayOutbound? xray,
    required String name,
    required String engine,
    required bool addToLibrary,
  }) =>
      editNodes(() async {
        final input = mihomo != null
            ? NodeInput(mihomo, xray: xray, engine: engine)
            : NodeInput(xraySummary(xray!, name: name), xray: xray, xrayOnly: true, engine: engine);
        final ids = await repo.addNodesToLibrary([input], pick: false);
        if (addToLibrary) await repo.addLibraryPick(ids.single);
      });

  /// F-PRX-12: run a node on mihomo or on the Xray plugin.
  Future<void> setNodeEngine(int nodeId, String engine) => editNodes(() => repo.setEngine(nodeId, engine));

  /// SPEC §3.10: edits the Xray outbound of a library node.
  Future<void> saveXrayOutbound(int nodeId, Map<String, Object?> outbound) =>
      editNodes(() => repo.saveXrayOutbound(nodeId, outbound));

  // ---------------------------------------------------------------- M3 customisation

  /// Runs a change to overrides / rules / additions, then re-applies.
  Future<void> change(Future<void> Function() body) => editNodes(body);

  /// Last script output, by override id (shown in the override editor).
  Map<int, List<String>> scriptLogs = {};

  /// Builds the active profile with [overrides] instead of the stored ones,
  /// without touching the core (override editor preview).
  Future<ApplyOutcome?> preview({List<OverrideItem>? overrides, int? profileId}) async {
    final id = profileId ?? active?.id;
    if (id == null) return null;
    return applier.build(id, managed: settings.managed, overrides: overrides);
  }

  Future<int?> createLocalProfile(String name, String yaml) async {
    int? id;
    await _guard(() async {
      id = await repo.createLocalProfile(name, yaml);
      await refreshProfiles();
    });
    return id;
  }

  Future<UpdateReport?> saveLocalYaml(int id, String yaml) async {
    UpdateReport? r;
    await _guard(() async {
      r = await repo.saveLocalYaml(id, yaml);
      await refreshProfiles();
      if (await _affectsActive(id)) await _apply();
    });
    return r;
  }

  // ---------------------------------------------------------------- geodata

  /// Local file status for `GeoSite.dat` and `geoip.metadb`.
  Future<List<GeodataFileStatus>> geodataInfo() => geodataStatus(mihomoHome(this));

  File geodataFile(String name) =>
      File('${mihomoHome(this).path}${Platform.pathSeparator}$name');

  /// Downloads fresh MetaCubeX GeoData with SHA-256 verification and reloads
  /// mihomo when currently connected.
  Future<List<GeodataFileStatus>> refreshGeodata({
    void Function(String name, int received, int total)? onProgress,
  }) async {
    final home = mihomoHome(this);
    final updated = await updateGeodata(
      home,
      proxyPort: running ? settings.mixedPort : null,
      onProgress: onProgress,
    );
    if (running) await reapply();
    return updated;
  }

  // ---------------------------------------------------------------- backup (F-SET-8)

  /// Writes a backup to a temp file and returns it; encrypted when
  /// [passphrase] is given.
  Future<File> exportBackup({String? passphrase}) async {
    final zip = await buildBackup(
      db: db,
      dataDir: dataDir,
      mihomoHome: mihomoHome(this),
      settings: settings.export(),
      repo: repo,
    );
    final dir = Directory('${dataDir.path}/backup');
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final plainFile = File('${dir.path}/backup.zip');
    await plainFile.writeAsBytes(zip, flush: true);
    if (passphrase == null) return plainFile;
    final sealed = File('${dir.path}/backup.mimoxbak');
    final err = await core.seal(plainFile.path, sealed.path, passphrase);
    await plainFile.delete();
    if (err != null) throw StateError(tr('加密失败：{0}', [err]));
    return sealed;
  }

  /// True when [bytes] is an encrypted backup (core/tools/seal.go header).
  static bool isSealedBackup(List<int> bytes) =>
      bytes.length > 8 && String.fromCharCodes(bytes.take(8)) == 'MIMOXBK1';

  /// Reads (and decrypts) a backup for the preview; nothing is written yet.
  /// When [requireSealed] is true (e.g. WebDAV cloud restore), plaintext ZIPs
  /// are rejected before reading.
  Future<BackupContents> readBackupBytes(
    List<int> bytes, {
    String? passphrase,
    bool requireSealed = false,
  }) async {
    if (requireSealed && !isSealedBackup(bytes)) {
      throw BackupException(tr('云端文件不是加密的 .mimoxbak 备份，已拒绝恢复'));
    }
    var zip = bytes;
    if (isSealedBackup(bytes)) {
      if (passphrase == null) throw BackupException(tr('这个备份已加密，需要口令'));
      final dir = Directory('${dataDir.path}/backup');
      await dir.create(recursive: true);
      final inF = File('${dir.path}/in.mimoxbak');
      final outF = File('${dir.path}/in.zip');
      await inF.writeAsBytes(bytes, flush: true);
      final err = await core.seal(inF.path, outF.path, passphrase, open: true);
      await inF.delete();
      if (err != null) {
        throw BackupException(err.contains('wrong passphrase') ? tr('口令不对，或者文件已损坏') : err);
      }
      zip = await outF.readAsBytes();
      await outF.delete();
    }
    return readBackup(zip);
  }

  /// Replaces everything with the backup. The core is stopped first and
  /// Android background entry points + durable [RecoveryBarrier] are frozen
  /// until restore AND post-restore verification are proven successful (R6 / DATA-07 / P1-04).
  Future<void> restore(
    BackupContents c, {
    Future<String?> Function()? postVerify,
  }) =>
      _guard(() async {
        repo.invalidateInFlight();
        var restoreVerified = false;
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'RESTORE_IN_PROGRESS',
          message: 'backup restore in progress',
          source: 'restore',
        );
        try {
          if (core is AndroidCore) {
            await (core as AndroidCore).setRestoreBarrier(true);
          }
          if (_sysProxyPort != null) {
            final res = await core.setSystemProxyDetailed(false);
            lastSystemProxyResult = res;
            if (!res.ok) {
              activeRecoveryBarrier = await recoveryBarrier.activate(
                reason: 'SYSPROXY_RECOVERY_FAILED',
                message: res.error ?? res.classification,
                source: 'restore',
                details: {'status': res.status, 'classification': res.classification},
              );
              _updateRuntimeFacts(
                systemProxyFact: ResourceFact(
                  resource: 'systemProxy',
                  requested: false,
                  observed: ResourceState.unknown,
                  source: 'restore_sysproxy_failed',
                  reason: res.error ?? res.classification,
                  userAction: 'verify_recovery',
                ),
                errors: [
                  StructuredRuntimeError(
                    stage: 'recovery',
                    resource: 'systemProxy',
                    code: 'SYSPROXY_RECOVERY_FAILED',
                    message: res.error ?? res.classification,
                    userAction: 'verify_recovery',
                  ),
                ],
                recoveryRequired: true,
              );
              throw BackupException(tr('系统代理恢复失败：{0}', [res.error ?? res.classification]));
            }
            _sysProxyPort = null;
          }
          if (_tunSupported && !demoMode && (tunStatus.running || tunStatus.proxify)) {
            try {
              tunStatus = tunStatus.proxify
                  ? await tunService.stopProxify(owner: session.scope, leaseId: session.instanceId, generation: session.generation)
                  : await tunService.stop(owner: session.scope, leaseId: session.instanceId, generation: session.generation);
            } catch (e) {
              activeRecoveryBarrier = await recoveryBarrier.activate(
                reason: 'TUN_RECOVERY_FAILED',
                message: '$e',
                source: 'restore',
              );
              _updateRuntimeFacts(
                takeoverFact: ResourceFact(
                  resource: 'takeover',
                  requested: false,
                  observed: ResourceState.unknown,
                  source: 'restore_tun_failed',
                  reason: '$e',
                  userAction: 'verify_recovery',
                ),
                errors: [
                  StructuredRuntimeError(
                    stage: 'recovery',
                    resource: 'takeover',
                    code: 'TUN_RECOVERY_FAILED',
                    message: '$e',
                    userAction: 'verify_recovery',
                  ),
                ],
                recoveryRequired: true,
              );
              throw BackupException(tr('TUN 停止失败：{0}', ['$e']));
            }
            if (tunStatus.running || tunStatus.proxify || tunStatus.error != null) {
              final why = tunStatus.error ?? 'TUN/proxify still active after stop';
              activeRecoveryBarrier = await recoveryBarrier.activate(
                reason: 'TUN_RECOVERY_FAILED',
                message: why,
                source: 'restore',
              );
              _updateRuntimeFacts(
                takeoverFact: ResourceFact(
                  resource: 'takeover',
                  requested: false,
                  observed: ResourceState.unknown,
                  source: 'restore_tun_failed',
                  reason: why,
                  userAction: 'verify_recovery',
                ),
                errors: [
                  StructuredRuntimeError(
                    stage: 'recovery',
                    resource: 'takeover',
                    code: 'TUN_RECOVERY_FAILED',
                    message: why,
                    userAction: 'verify_recovery',
                  ),
                ],
                recoveryRequired: true,
              );
              throw BackupException(tr('TUN 停止失败：{0}', [why]));
            }
          }
          if (core.isRunning ||
              core.lifecycleState == CoreLifecycleState.unknown ||
              core.lifecycleState == CoreLifecycleState.uninitialized) {
            await core.stop();
            if (core.isRunning ||
                core.lifecycleState == CoreLifecycleState.unknown ||
                core.lifecycleState == CoreLifecycleState.uninitialized) {
              throw BackupException('core is still running or unconfirmed after stop acknowledgement');
            }
            _detach();
          }
          await ensureGeodata(mihomoHome(this));
          final targetEpoch = 'epoch-${DateTime.now().millisecondsSinceEpoch}';
          await restoreBackup(
            c,
            db: db,
            dataDir: dataDir,
            mihomoHome: mihomoHome(this),
            settings: settings,
            targetEpoch: targetEpoch,
            verifySystemState: () => _verifyRuntimeCleanForRestore(extraVerify: postVerify),
          );
          repo.invalidateInFlight();
          await session.advanceCatalogEpoch(targetEpoch);
          if (core is AndroidCore) {
            await (core as AndroidCore).clearSnapshot();
          }
          activeDeployment = null;
          applier.xrayPorts.reset();
          _tunPorts.reset();
          _xrayTriedAt.clear();
          _cardSent = null;
          gen = null;
          libraryId = await repo.libraryId();
          await refreshProfiles();
          if (active == null && libraryId != null) {
            await repo.setActive(libraryId!);
            await refreshProfiles();
          }
          restoreVerified = true;
          activeRecoveryBarrier = null;
          _updateRuntimeFacts(
            errors: const [],
            clearConfirmed: true,
            clearRollback: true,
            clearOperation: true,
            recoveryRequired: false,
            deploymentPhase: DeploymentPhase.idle,
            phaseSource: 'restore',
            phaseReason: 'restore_verified_clean',
            recoveryVerified: true,
          );
        } catch (e) {
          // NEVER drop the recovery barrier on restore failure!
          activeRecoveryBarrier = await recoveryBarrier.read() ??
              await recoveryBarrier.activate(
                reason: 'RESTORE_FAILED',
                message: '$e',
                source: 'restore',
              );
          _updateRuntimeFacts(
            errors: [
              StructuredRuntimeError(
                stage: 'recovery',
                resource: 'restore',
                code: activeRecoveryBarrier!.reason,
                message: '$e',
                userAction: 'verify_recovery',
              ),
            ],
            recoveryRequired: true,
            deploymentPhase: DeploymentPhase.recoveryRequired,
          );
          rethrow;
        } finally {
          // Release Android restore barrier ONLY after verified restore completion (P1-04 / AUD-03).
          if (restoreVerified && core is AndroidCore) {
            try {
              await (core as AndroidCore).setRestoreBarrier(false);
            } catch (e) {
              activeRecoveryBarrier = await recoveryBarrier.activate(
                reason: 'ANDROID_BARRIER_CLEAR_FAILED',
                message: 'Failed to release Android restore barrier: $e',
                source: 'restore',
              );
              _updateRuntimeFacts(
                errors: [
                  StructuredRuntimeError(
                    stage: 'recovery',
                    resource: 'restore',
                    code: 'ANDROID_BARRIER_CLEAR_FAILED',
                    message: '$e',
                    userAction: 'verify_recovery',
                  ),
                ],
                recoveryRequired: true,
                deploymentPhase: DeploymentPhase.recoveryRequired,
              );
              rethrow;
            }
          }
        }
      });

  /// Verifies that runtime OS/core resources (core stopped, sysproxy clean,
  /// TUN/proxify stopped or unowned-absent) are clean before any restore or
  /// crash-recovery path is permitted to clear [recoveryBarrier] (AUD-02).
  Future<String?> _verifyRuntimeCleanForRestore({
    Future<String?> Function()? extraVerify,
  }) async {
    if (core.lifecycleState == CoreLifecycleState.unknown ||
        core.lifecycleState == CoreLifecycleState.uninitialized) {
      return 'core state is unknown; cannot confirm core is stopped';
    }
    if (core.isRunning) {
      return 'core is still running; cannot verify clean restore state';
    }
    if (core.supportsSystemProxy) {
      final sys = await core.restoreStaleSystemProxyDetailed();
      lastSystemProxyResult = sys;
      if (!sys.ok) return 'system proxy not clean: ${sys.error ?? sys.classification}';
    }
    if (_tunSupported && !demoMode) {
      final st = await tunService.status();
      tunStatus = st;
      if (st.running || st.proxify) {
        if (!st.ownershipProvable) {
          return 'legacy TUN service v${st.version} running with unprovable ownership';
        }
        final stopped = st.proxify
            ? await tunService.stopProxify(owner: session.scope, leaseId: session.instanceId, generation: session.generation)
            : await tunService.stop(owner: session.scope, leaseId: session.instanceId, generation: session.generation);
        tunStatus = stopped;
        if (stopped.running || stopped.proxify || stopped.error != null) {
          return 'TUN/proxify failed to stop: ${stopped.error ?? 'still active'}';
        }
      }
    }
    if (extraVerify != null) return await extraVerify();
    return null;
  }

  /// Verifies actual system state (restore journal, sysproxy, TUN, and optional
  /// caller checks) and clears [recoveryBarrier] ONLY when all checks pass (P1-04 / AUD-02).
  Future<bool> verifyAndClearRecoveryBarrier({
    Future<String?> Function()? extraVerify,
  }) async {
    final report = await recoverInterruptedRestoreDetailed(
      db: db,
      dataDir: dataDir,
      mihomoHome: mihomoHome(this),
      settings: settings,
      verifySystemState: () => _verifyRuntimeCleanForRestore(extraVerify: extraVerify),
    );

    if (report.needsRecovery) {
      // If there was no restore journal, still run full core, session journal,
      // deploymentStore, sysproxy, and TUN verification before clearing (F4-06).
      final jf = File('${dataDir.path}${Platform.pathSeparator}restore-journal.json');
      if (await jf.exists() || report.barrier?.corrupt == true) {
        activeRecoveryBarrier = report.barrier ?? await recoveryBarrier.read();
        _updateRuntimeFacts(recoveryRequired: true);
        notifyListeners();
        return false;
      }
      if (core.lifecycleState == CoreLifecycleState.unknown ||
          core.lifecycleState == CoreLifecycleState.uninitialized) {
        final refreshed = await core.initializeState();
        status = refreshed;
        if (refreshed.state == CoreState.unknown || !refreshed.initialized) {
          activeRecoveryBarrier = await recoveryBarrier.activate(
            reason: 'CORE_STATE_UNKNOWN',
            message: refreshed.error ?? 'core state unknown; cannot clear recovery barrier',
            source: 'verify_recovery',
          );
          _updateRuntimeFacts(recoveryRequired: true);
          notifyListeners();
          return false;
        }
      }
      if (session.journalCorrupt) {
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'SESSION_JOURNAL_CORRUPT',
          message: session.journalCorruptionReason ?? 'session journal is corrupt',
          source: 'verify_recovery',
          journalPath: session.journalFilePath,
        );
        _updateRuntimeFacts(recoveryRequired: true);
        notifyListeners();
        return false;
      }
      final depLoaded = await deploymentStore.read();
      if (depLoaded.status == DeploymentLoadStatus.corrupt) {
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'DEPLOYMENT_RECORD_CORRUPT',
          message: depLoaded.error ?? 'persisted deployment record is corrupt',
          source: 'verify_recovery',
          journalPath: depLoaded.filePath,
        );
        _updateRuntimeFacts(recoveryRequired: true);
        notifyListeners();
        return false;
      }
      if (depLoaded.status == DeploymentLoadStatus.valid) {
        final rec = depLoaded.record!;
        final matchesVerifiedActive = core.isRunning &&
            activeDeployment != null &&
            activeDeployment!.deploymentId == rec.deploymentId &&
            rec.phase == DeploymentPhase.active;
        if (!matchesVerifiedActive) {
          activeRecoveryBarrier = await recoveryBarrier.activate(
            reason: 'DEPLOYMENT_INCONSISTENT',
            message: 'deployment store record ${rec.deploymentId} (${rec.phase.name}) is inconsistent with live core',
            source: 'verify_recovery',
          );
          _updateRuntimeFacts(recoveryRequired: true);
          notifyListeners();
          return false;
        }
      } else if (core.isRunning && activeDeployment == null) {
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'UNTRACKED_CORE_RUNNING',
          message: 'core is running without a verified deployment record',
          source: 'verify_recovery',
        );
        _updateRuntimeFacts(recoveryRequired: true);
        notifyListeners();
        return false;
      }
      if (core.supportsSystemProxy) {
        final sys = await core.restoreStaleSystemProxyDetailed();
        lastSystemProxyResult = sys;
        if (!sys.ok) {
          activeRecoveryBarrier = await recoveryBarrier.activate(
            reason: 'SYSPROXY_RECOVERY_FAILED',
            message: sys.error ?? sys.classification,
            source: 'verify_recovery',
          );
          _updateRuntimeFacts(recoveryRequired: true);
          notifyListeners();
          return false;
        }
      }
      if (_tunSupported && !demoMode) {
        final st = await tunService.status();
        tunStatus = st;
        if (st.running || st.proxify) {
          final stopped = st.proxify
              ? await tunService.stopProxify(owner: session.scope, leaseId: session.instanceId, generation: session.generation)
              : await tunService.stop(owner: session.scope, leaseId: session.instanceId, generation: session.generation);
          tunStatus = stopped;
          if (stopped.running || stopped.proxify || stopped.error != null) {
            activeRecoveryBarrier = await recoveryBarrier.activate(
              reason: 'TUN_RECOVERY_FAILED',
              message: stopped.error ?? 'TUN still active',
              source: 'verify_recovery',
            );
            _updateRuntimeFacts(recoveryRequired: true);
            notifyListeners();
            return false;
          }
        }
      }
      if (extraVerify != null) {
        final err = await extraVerify();
        if (err != null) {
          activeRecoveryBarrier = await recoveryBarrier.activate(
            reason: 'RESTORE_VERIFICATION_FAILED',
            message: err,
            source: 'verify_recovery',
          );
          _updateRuntimeFacts(recoveryRequired: true);
          notifyListeners();
          return false;
        }
      }
      if (core is AndroidCore) {
        try {
          await (core as AndroidCore).setRestoreBarrier(false);
        } catch (e) {
          activeRecoveryBarrier = await recoveryBarrier.activate(
            reason: 'ANDROID_BARRIER_CLEAR_FAILED',
            message: 'Failed to clear Android native restore barrier: $e',
            source: 'verify_recovery',
          );
          _updateRuntimeFacts(recoveryRequired: true);
          notifyListeners();
          return false;
        }
      }
      await recoveryBarrier.clear(verified: true);
    } else if (core is AndroidCore) {
      try {
        await (core as AndroidCore).setRestoreBarrier(false);
      } catch (e) {
        activeRecoveryBarrier = await recoveryBarrier.activate(
          reason: 'ANDROID_BARRIER_CLEAR_FAILED',
          message: 'Failed to clear Android native restore barrier: $e',
          source: 'verify_recovery',
        );
        _updateRuntimeFacts(recoveryRequired: true);
        notifyListeners();
        return false;
      }
    }

    activeRecoveryBarrier = null;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final verifiedTarget = core.isRunning && activeDeployment != null ? DeploymentPhase.active : DeploymentPhase.idle;
    final recoveryProof = RecoveryVerificationProof(
      generation: session.generation,
      source: 'verify_recovery',
      reason: 'barrier_cleared_verified',
      verifiedAtMs: nowMs,
      coreVerified: true,
      barrierCleared: true,
      resourcesClean: true,
    );
    final activationProof = verifiedTarget == DeploymentPhase.active && activeDeployment != null
        ? DeploymentActivationProof(
            generation: session.generation,
            deploymentId: activeDeployment!.deploymentId,
            coreInstanceId: core.instanceId ?? activeDeployment!.coreInstanceId,
            configHash: activeDeployment!.contentHash,
            source: 'verify_recovery',
            verifiedAtMs: nowMs,
            coreOn: core.isRunning,
            allRequestedResourcesOn: true,
          )
        : null;
    if (verifiedTarget == DeploymentPhase.active) {
      _setDeploymentPhase(DeploymentPhase.recovering, source: 'verify_recovery', reason: 'recovery_verified');
    }
    _updateRuntimeFacts(
      systemProxyFact: core.supportsSystemProxy
          ? const ResourceFact(
              resource: 'systemProxy',
              requested: false,
              observed: ResourceState.off,
              source: 'verify_recovery',
            )
          : null,
      takeoverFact: (_tunSupported && !demoMode)
          ? const ResourceFact(
              resource: 'takeover',
              requested: false,
              observed: ResourceState.off,
              source: 'verify_recovery',
            )
          : null,
      errors: const [],
      recoveryRequired: false,
      deploymentPhase: verifiedTarget,
      phaseSource: 'verify_recovery',
      phaseReason: 'barrier_cleared_verified',
      phaseGeneration: session.generation,
      recoveryVerified: true,
      recoveryProof: recoveryProof,
      activationProof: activationProof,
    );
    notifyListeners();
    return true;
  }

  // ---------------------------------------------------------------- diagnostics (F-OVR-5)

  /// The config that is running now: prefers exact [activeDeployment] evidence
  /// (R1), returning null if running without confirmed deployment rather than
  /// reading an unrelated profile's `last_good` row.
  Future<String?> runningConfig() async {
    final dep = activeDeployment;
    if (dep != null) return dep.configYaml;
    if (core.isRunning) return null;
    final curProfile = active?.id;
    if (curProfile == null) return null;
    final last = await (db.select(db.appliedConfigs)
          ..where((c) => c.profileId.equals(curProfile) & c.status.equals('last_good'))
          ..orderBy([(c) => OrderingTerm.desc(c.createdAt)])
          ..limit(1))
        .getSingleOrNull();
    if (last == null) return null;
    final f = File('${dataDir.path}/${last.relPath}');
    return await f.exists() ? f.readAsString() : null;
  }

  Future<List<AppliedConfig>> recentApplies() => (db.select(db.appliedConfigs)
        ..orderBy([(c) => OrderingTerm.desc(c.createdAt)])
        ..limit(30))
      .get();

  /// For the diagnostics page: a short JSON summary of the app state.
  String diagnosticsSummary() => const JsonEncoder.withIndent('  ').convert({
        'status': status.state.name,
        'profile': active?.name,
        'ruleSource': active?.ruleSource,
        'mode': settings.runMode,
        'appMode': settings.appMode.name,
        'groups': groups.length,
        'warnings': lastWarnings,
        'lastError': lastError == null ? null : redact(lastError!),
        'runtimeFacts': runtimeFacts.toDiagnosticsJson(),
      });

  /// F-SET-10: exports a redacted diagnostics bundle (.zip) containing
  /// device/runtime info, redacted running config, recent applies, and logs.
  Future<List<int>> exportDiagnosticsBundle() async {
    final cfg = await runningConfig();
    final applies = await recentApplies();
    String? winUpdateLog;
    if (Platform.isWindows && !demoMode) {
      try {
        final f = File('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}updates${Platform.pathSeparator}mimox-update.log');
        if (await f.exists()) winUpdateLog = await f.readAsString();
      } catch (_) {}
    }
    return buildDiagnosticsBundle(
      deviceInfo: {
        'coreState': status.state.name,
        'profile': active == null
            ? null
            : {
                'id': active!.id,
                'name': active!.name,
                'kind': active!.kind,
                'sourceFormat': active!.sourceFormat,
                'ruleSource': active!.ruleSource,
              },
        'settings': {
          'runMode': settings.runMode,
          'uiMode': settings.uiMode.name,
          'mixedPort': settings.mixedPort,
          'allowLan': settings.allowLan,
          'ipv6': settings.ipv6,
          'dnsForce': settings.dnsForce,
          'hasCustomDns': settings.customDns != null,
          'sniffer': settings.sniffer,
          'tunStack': settings.tunStack,
          'tunMtu': settings.tunMtu,
          'appMode': settings.appMode.name,
          'appsCount': settings.apps.length,
          'androidLightweight': settings.androidLightweight,
          'androidLightweightDelaySec': settings.androidLightweightDelaySec,
          'systemProxy': settings.systemProxy,
          'systemProxyActive': systemProxyActive,
          'desktopTun': settings.desktopTun,
          'desktopProxify': settings.desktopProxify,
          'desktopTunStack': settings.desktopTunStack,
          'autoUpdate': settings.autoUpdate,
          'logLevel': settings.logLevel,
        },
        'groupsCount': groups.length,
        'warnings': lastWarnings,
        'runtimeFacts': runtimeFacts.toDiagnosticsJson(),
        'telemetryBuffers': {
          'recentLogs': recentLogs.length,
          'droppedLogLines': droppedLogLines,
          'trafficHistory': trafficHistory.length,
          'droppedTrafficSamples': droppedTrafficSamples,
        },
        if (lastError != null) 'lastError': redact(lastError!),
      },
      runningConfigYaml: cfg,
      recentApplies: applies,
      recentLogs: List<LogLine>.of(recentLogs),
      tunStatus: TunService.supported ? tunStatus : null,
      windowsUpdateLog: winUpdateLog,
    );
  }

  /// Ordered asynchronous lifecycle close barrier (F4-11). Idempotent.
  /// Stops timers/subscriptions, waits for in-flight revoke cleanup and
  /// [SessionCoordinator.shutdown] (including journal persistence), and
  /// optionally closes the database so callers/tests can safely dispose and
  /// remove dataDir without racing background writes.
  Future<void> close({bool closeDb = true}) {
    final base = _shutdownFuture ??= _performClose();
    if (!closeDb) return base;
    return base.then((_) async {
      if (!_dbClosed) {
        _dbClosed = true;
        await db.close();
      }
    });
  }

  Future<void> _performClose() async {
    _shuttingDown = true;
    _stopTunLeaseRenew();
    _cancelLightweightExit();
    _autoUpdate?.cancel();
    _autoUpdate = null;
    await _statusSub?.cancel();
    _statusSub = null;
    _detach();
    while (_pendingLifecycleTasks.isNotEmpty) {
      final snapshot = _pendingLifecycleTasks.toList();
      await Future.wait(snapshot);
    }
    await session.shutdown();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _shuttingDown = true;
    _stopTunLeaseRenew();
    session.dispose();
    _cancelLightweightExit();
    _autoUpdate?.cancel();
    _statusSub?.cancel();
    _detach();
    if (!_dnsAdvisories.isClosed) _dnsAdvisories.close();
    if (!_notices.isClosed) _notices.close();
    if (!_takeoverNeeds.isClosed) _takeoverNeeds.close();
    core.dispose();
    if (!_dbClosed) {
      _dbClosed = true;
      unawaited(db.close());
    }
    super.dispose();
  }
}
