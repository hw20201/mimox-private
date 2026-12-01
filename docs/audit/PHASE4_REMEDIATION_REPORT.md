# MimoX Phase 4 Remediation Report

- **Branch:** `fix/post-refactor-audit`
- **Audited Base HEAD:** `109edf82c43d1854041e57989ad7cc3087702470`
- **Audit Baseline:** `df35570ba60ba1ef288adf8e5b6f8785234379b5`
- **Code & Test Remediation HEAD:** `2db75d9` (12 atomic commits across Batches 1–5)
- **Principles Enforced:** Fail-Closed, Crash-Consistent, Single-Writer, Evidence-Based Recovery

---

## 1. Executive Summary

All 11 Phase 4 defects (`F4-01` through `F4-11`) and all 6 cross-module lifecycle integration suites (`IT-01` through `IT-06`) have been remediated strictly within MimoX's existing modular boundaries (`Domain`, `App / Application`, `Data`, `Core Bridge`, `Platform Native`, `Windows Service`, `Runtime / Session`). Zero existing tests were deleted or weakened, zero production/test execution-path divergences remain, and all 4 GitHub Actions CI jobs (`Flutter Analyze & Test`, `Go Core (ubuntu-latest)`, `Go Core (windows-latest)`, `Android Kotlin Compile`) pass.

---

## 2. Commit Map & Batch Progression

| Batch | Item(s) | Commit | Summary |
| --- | --- | --- | --- |
| Batch 1 | `F4-11` | `98d9f07` | `fix(phase4): add async shutdown barrier for session and journal lifecycle` |
| Batch 1 | `F4-02` | `088e4ba` | `fix(phase4): make restore crash consistent` |
| Batch 1 | `F4-01`, `F4-06` | `26830aa` | `fix(phase4): harden android startup recovery and native restore barrier` |
| Batch 2 | `F4-05` | `e3af53a` | `fix(phase4): enforce strict service v6 lease` |
| Batch 2 | `F4-04` | `64e3121` | `fix(phase4): restore session ownership and leases` |
| Batch 2 | `F4-03` | `25b88c4` | `fix(phase4): fence all global side effects` |
| Batch 3 | `F4-07` | `53d4406` | `fix(phase4): verify cross-platform core identity` |
| Batch 4 | `F4-08` | `058658b` | `fix(phase4): harden script purity analysis` |
| Batch 4 | `F4-09` | `b951f75` | `fix(phase4): complete immutable deployment snapshot` |
| Batch 4 | `F4-10` | `693365a` | `fix(phase4): enforce evidence-based deployment transitions` |
| Batch 5 | `IT-01..IT-06` | `8f6c867` | `test(phase4): complete lifecycle fault injection` |
| Batch 5 | CI Hardening | `2db75d9` | `ci(phase4): configure robolectric gcs mirror and go race scope` |

---

## 3. Item-by-Item Remediation Summary (`F4-01` – `F4-11`)

### F4-01 — Android Startup Recovery State Initialization Race (P1)
- **Root Cause:** `AppState._init()` reconciled persisted deployments before `AndroidCore` had received an authoritative state from `:core`, treating unbound/uninitialized state as `IDLE`. `MainActivity.kt` also initialized `lastState` to a fabricated `IDLE` map prior to service bind.
- **Fix:**
  - Introduced `CoreState.unknown`, `CoreLifecycleState` (`uninitialized`, `confirmedStopped`, `starting`, `running`, `revoked`, `unknown`), `CoreStatus.{deploymentId, configHash, initialized}`, and `CoreController.initializeState()`.
  - Added synchronous `MSG_GET_STATE` (`25`) in `CoreProtocol.kt` / `CoreVpnService.kt` and `getInitialState` in `MainActivity.kt` (`lastState = null` before bind; never fabricates `IDLE`).
  - `AndroidCore.initializeState()` queries native `getInitialState`, guards monotonic `generation` in `_applyStateMap`, and maps timeout/null/error/`UNKNOWN` to `CoreLifecycleState.unknown`.
  - `AppState._init()` subscribes `_statusSub` and awaits `core.initializeState()` **before** restore recovery and `_reconcilePersistedDeploymentOnStartup()`. `unknown` activates `CORE_STATE_UNKNOWN` + Android native restore barrier without clearing `DeploymentStore`.
- **Files:** `lib/core_bridge/core_controller.dart`, `lib/core_bridge/android_core.dart`, `lib/app/app_state.dart`, `android/app/src/main/kotlin/io/github/seweratian/mimox/{MainActivity.kt,core/CoreProtocol.kt,core/CoreVpnService.kt}`.

### F4-02 — Cross-Storage Restore Crash Consistency (SQLite + SharedPreferences + Files) (P1)
- **Root Cause:** `restoreBackup()` used a test-only branch (`postCommitPromotion = injectCrashAt != null || injectFaultAt != null`) that diverged from production execution order, and did not track per-file rollback manifests or `settingsUndo`/`settingsRedo` across crashes.
- **Fix:**
  - Eliminated the test-only branch completely; production and fault-injection execute the exact same single code path inside `db.transaction`: `loadDb` -> `switching_files` (`_promoteFilesManifest`) -> `switching_settings` (`settings.import`) -> `committing_db` -> SQLite commit -> Phase B SHA-256 verification (`raw/`, `mihomo/`, DB epoch, settings, mandatory `verifySystemState`) -> `committed` journal -> journal delete -> barrier clear.
  - Upgraded Restore Journal to v3 with `restoreId`, `phase`, `dbCommitted`, `previousEpoch`, `targetEpoch`, `settingsUndo`, `settingsRedo`, `settingsApplied`, per-file manifest (`area`, `relPath`, `targetPath`, `stagedPath`, `backupPath`, `originalExists`, `originalHash`, `targetHash`, `promoted`), `removedRawFiles`, `createdDirs`, and SHA-256 `checksum`.
  - Added idempotent crash-resilient `_rollbackFromManifest` restoring original files (verified by `originalHash`), deleting newly introduced files, restoring `settingsUndo`, and cleaning empty created directories.
- **Files:** `lib/app/backup.dart`.

### F4-03 — Unified Fencing Across All Global Side Effects (P1)
- **Root Cause:** `applier.apply()`, intermediate `DeploymentStore.save`/`clear` writes (`Preparing`, `Applying`, `Verifying`, rollback/failure paths), `disconnect()`, `_onStatus()` revoke/stop cleanup, `setSystemProxy()`, and `_setTakeover()` executed outside unified cross-process ownership fencing.
- **Fix:**
  - Centralized cross-process fencing via `AppState._runFenced(ctx, action)` and `_verifyFencedOwnership(ctx)` backed by `SessionCoordinator.runFencedSideEffect` (OS exclusive file lock + disk journal reload + generation/owner/unexpired lease check).
  - Pre- and post-`applier.apply()` ownership verification: if ownership is lost mid-start on a cold start, the fenced instance compensates by stopping **only** its own newly spawned orphaned core and never mutates `DeploymentStore`, system proxy, or TUN.
  - Fenced every `DeploymentStore.save`/`clear` across all phases, every global step in `disconnect()`, every step in platform `revoke` cleanup, `_onStatus` non-running fallback, `setSystemProxy()`, and `_setTakeover()`.
- **Files:** `lib/app/app_state.dart`, `lib/app/session_coordinator.dart`.

### F4-04 — Restart Session Ownership Reacquisition & Lease Renewal (P1)
- **Root Cause:** Restarted instances recovering a verified `ActiveDeployment` did not reacquire durable `SessionCoordinator` ownership, did not restart session heartbeat or TUN lease renewal loops, treated `activeOwnerLeaseExpiresAtMs == 0` as permanently valid, and swallowed TUN renew exceptions (`catch (_) {}`).
- **Fix:**
  - Added `SessionCoordinator.reacquireOwnershipForActiveDeployment(deploymentId:, force:)` under cross-process lock: refuses to steal an unexpired lease held by another live instance/PID, reclaims cleanly after prior instance exit / expiry / invalid `expiry == 0`, bumps generation, and persists a fresh positive lease.
  - Fixed `expiry <= 0` handling across `_reloadFromDiskLocked`, `verifyOwnership`, `renewLease`, `_isOwnedByOtherLocked`, and `runFencedSideEffectImpl` (`owner != null` with `expiry <= 0` is never valid).
  - Wired session ownership reacquisition, immediate TUN lease renewal, session heartbeat restart, and periodic TUN lease renewal into `AppState._reconcilePersistedDeploymentOnStartup()`.
  - Hardened `AppState._startTunLeaseRenew()`: verifies session ownership before each tick, tracks tasks via `_trackLifecycleTask`, never swallows errors or non-running status, and transitions to `DeploymentPhase.degraded` with `TUN_LEASE_RENEW_FAILED`.
- **Files:** `lib/app/session_coordinator.dart`, `lib/app/app_state.dart`.

### F4-05 — Strict Windows Service v6 Protocol & Watchdog Lease Enforcement (P1)
- **Root Cause:** `TunStatus.wantVersion` remained `5`, `VerifyCoreHealth` allowed empty `payload.LeaseID`, v6 `start`/`proxify` did not mandate all lease/identity fields, and `status` could report running after lease expiry.
- **Fix:**
  - `core/svc/server.go`: `validateAuthHealthRequirement` enforces all 9 mandatory v6 fields (`HealthAddr`, `HealthSecret`, `CoreInstanceID`, `DeploymentID`, `ConfigHash`, `Owner`, `LeaseID`, `Generation > 0`, `5 <= LeaseTTLSec <= 300`); `VerifyCoreHealth` strictly requires `payload.LeaseID == target.LeaseID`; `renew` enforces exact `DeploymentID`, `CoreInstanceID`, and TTL bounds; `status`/`hello` stops expired captures immediately and reports `lease expired`.
  - `lib/core_bridge/tun_service.dart`: raised `TunStatus.wantVersion = 6` and always transmits `'protocol_version': 6`.
  - `lib/app/app_state.dart`: `_syncTun` rejects `tunStatus.outdated || !tunStatus.ownershipProvable` as `SERVICE_OUTDATED` (never `Active`).
- **Files:** `core/svc/server.go`, `lib/core_bridge/tun_service.dart`, `lib/app/app_state.dart`.

### F4-06 — Android Native Restore Barrier Complete Lifecycle Coverage (P1)
- **Root Cause:** Native restore barrier was not activated on startup corruption/inconsistency (`SESSION_JOURNAL_CORRUPT`, `DEPLOYMENT_RECORD_CORRUPT`, `DEPLOYMENT_INTERRUPTED`, `DEPLOYMENT_INCONSISTENT`, `CORE_STATE_UNKNOWN`), `stopCoreAndWait` returned fake success when unbound, and `verifyAndClearRecoveryBarrier()` did not verify all resources or clear the native barrier fail-closed.
- **Fix:**
  - `MainActivity.kt`: `stopCoreAndWait` waits up to 5s for service bind and fails closed with `stop_unconfirmed` rather than faking `IDLE`.
  - `AppState`: activates Android native restore barrier on all startup recovery/corruption/unknown-state entries; `restore()` calls stop even when core state is `unknown`/`uninitialized`; `verifyAndClearRecoveryBarrier()` verifies core, `!session.journalCorrupt`, `DeploymentStore`, sysproxy, TUN, and clears Android native barrier fail-closed before clearing local barrier.
- **Files:** `android/app/src/main/kotlin/io/github/seweratian/mimox/MainActivity.kt`, `lib/app/app_state.dart`.

### F4-07 — Cross-Platform Core Health & Full Deployment Identity Verification (P2)
- **Root Cause:** `AndroidCore` did not override `verifyHealth()`, `DesktopCore.updateHealthMetadata()` was only invoked inside `_syncTun()` (leaving Windows `/health` missing `deployment_id`/`config_hash` when TUN was off), and TUN startup reconciliation did not check `coreInstanceId`, `configHash`, or `generation > 0`.
- **Fix:**
  - Implemented `AndroidCore.verifyHealth()` querying authoritative native `getInitialState` (overwriting stale cached identity on snapshot) and strictly verifying `running`, `!revoked`, `initialized`, `instanceId`, `deploymentId`, `configHash`, and `generation`.
  - Added `MSG_UPDATE_IDENTITY` (`26`) across `CoreProtocol.kt`, `CoreVpnService.kt`, `MainActivity.kt`, and `AndroidCore.syncDeploymentIdentity()` so hot reloads and rollbacks update native identity.
  - Updated `DesktopCore.start()` to pass `-deployment-id` / `-lease-id`, implemented `DesktopCore.syncDeploymentIdentity()` and `DesktopCore.verifyHealthEndpoint()`, and called `core.syncDeploymentIdentity()` on every start, reload, and rollback in `AppState._apply()` regardless of TUN state.
  - Added strict `coreInstanceId`, `configHash`, and `generation > 0` verification to TUN startup reconciliation in `AppState`.
- **Files:** `lib/core_bridge/{core_controller.dart,android_core.dart,desktop_core.dart}`, `lib/app/app_state.dart`, `android/app/src/main/kotlin/io/github/seweratian/mimox/{MainActivity.kt,core/CoreProtocol.kt,core/CoreVpnService.kt}`.

### F4-08 — Script Purity Optional-Chaining & Unparseable Syntax Hardening (P2)
- **Root Cause:** `lib/domain/script_purity.dart` did not treat `?.[` as a property subscript (allowing `config?.[key]`, `config?.['po' + 'rt']`, `config?.[obj?.[key]]` to bypass bracket inspection as array literals), did not inspect `?.(` optional calls or tagged templates, and treated unrecognized characters as benign punctuation.
- **Fix:**
  - Extended subscript detection to `?.[` and string/template receivers; extended method/function call verification to `?.(` and indirect `expr?.()`; added tagged template detection, malformed `?.` detection, and tokenizer fail-closed `_TokKind.error` on unrecognized characters.
- **Files:** `lib/domain/script_purity.dart`.

### F4-09 — Complete ImmutableDeploymentSnapshot v2 (P2)
- **Root Cause:** `ImmutableDeploymentSnapshot` v1 omitted `ManagedSettings`, `extraListeners`, policy `selections`, and snapshot integrity checksum; startup recovery read mutable `settings.managed`; `tryParse` silently filtered invalid elements in `bindingSlots`, `nameByNodeId`, and `xrayNodeIds`.
- **Fix:**
  - Added `ManagedSettings.toJson()` / strict `ManagedSettings.tryParse()` in `lib/domain/generator.dart`.
  - Upgraded `ImmutableDeploymentSnapshot` to `currentVersion = 2` storing `managed`, `extraListeners`, `selections`, and SHA-256 `snapshotChecksum`.
  - Hardened `tryParse` to fail closed on missing/invalid `managed`, any non-Map element in `bindingSlots`/`extraListeners`, any invalid entry in `nameByNodeId`/`xrayNodeIds`/`selections`, bad checksum, or unmigrated version (`!= 2`).
  - Updated `ConfigApplier.apply()` to populate full v2 snapshots, `DeploymentStore.tryParseVerified()` to fail closed on corrupt snapshots, and `AppState` startup recovery to restore `ActiveDeployment` strictly from `snap.managed`, `snap.extraListeners`, and `snap.selections` (and verify `snap.managed.mixedPort == rec.mixedPort`).
- **Files:** `lib/domain/generator.dart`, `lib/app/runtime_facts.dart`, `lib/app/deployment_store.dart`, `lib/app/config_applier.dart`, `lib/app/app_state.dart`.

### F4-10 — Evidence-Based DeploymentStateMachine & Outcome Consistency (P2)
- **Root Cause:** `DeploymentStateMachine` allowed `RecoveryRequired -> Recovering -> Active` and `Degraded -> Active` without structured proof objects, and `AppState._updateRuntimeFacts()` could set `SessionOutcome.active` even when FSM rejected transitioning into `DeploymentPhase.active`.
- **Fix:**
  - Added `RecoveryVerificationProof` and `DeploymentActivationProof` in `lib/app/runtime_facts.dart`.
  - Tracked `awaitingRecoveryVerification` inside `DeploymentStateMachine`: leaving `recoveryRequired` (directly to `idle` OR via `recovering -> idle/active`) requires a valid `RecoveryVerificationProof`; ANY transition into `active` (`verifying -> active`, `recovering -> active`, `degraded -> active`) requires a valid `DeploymentActivationProof`; stale generation on transition or proof objects is rejected.
  - Enforced strict phase-to-outcome alignment in `AppState._updateRuntimeFacts()` and `_setDeploymentPhase()`: `SessionOutcome.active` is mathematically impossible unless `deploymentStateMachine.phase == DeploymentPhase.active`.
- **Files:** `lib/app/runtime_facts.dart`, `lib/app/app_state.dart`.

### F4-11 — Ordered Async Shutdown Barrier (P2)
- **Root Cause:** `AppState.dispose()` and `SessionCoordinator` left background heartbeats, TUN renew loops, revoke cleanups, `loadOfflineGroups`, and journal temp writes racing with DB close and temp directory teardown.
- **Fix:**
  - Implemented idempotent `SessionCoordinator.shutdown()` draining `_serialTail`, `_heartbeatInFlight`, and `_inFlightLockOps` while rejecting new commands/renewals and deregistering live in-process instance tracking.
  - Implemented idempotent `AppState.close({bool closeDb = true})` (and wired `shutdown()` to await it), tracking all async lifecycle tasks (`_trackLifecycleTask`) and preventing `_detach()` from scheduling `loadOfflineGroups()` after shutdown/disposal.
- **Files:** `lib/app/session_coordinator.dart`, `lib/app/app_state.dart`.
