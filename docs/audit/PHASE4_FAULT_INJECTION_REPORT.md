# MimoX Phase 4 Fault-Injection Verification Report

- **Branch:** `fix/post-refactor-audit`
- **Coverage:** Every Phase 4 task (`F4-01` – `F4-11`) plus all 6 cross-module lifecycle integration tests (`IT-01` – `IT-06`)

---

## 1. Fault-Injection Matrix

| Task | Test Suite | Faults Injected & Verified | Status |
| --- | --- | --- | --- |
| `F4-01` | `test/app/f4_01_android_startup_init_test.dart`, `CoreVpnBarrierLifecycleTest.kt` | Running `:core` with zero EventChannel delivery; delayed bind wait; out-of-order lower-generation EventChannel event; `getInitialState` timeout / null / `UNKNOWN` -> `CORE_STATE_UNKNOWN` + preserved `DeploymentStore` + native barrier | PASS |
| `F4-02` | `test/app/f4_02_restore_crash_consistency_test.dart`, `test/app/aud_02_restore_consistency_test.dart` | Crash after file promotion before settings (`after_files_swap`); crash after settings import before DB commit (`after_settings_import`); crash immediately before DB commit (`before_db_commit`); crash after DB commit (`after_db_commit`, roll-forward only — pre-commit undo forbidden); crash during rollback + idempotent retry; corrupted v3 journal checksum -> fail-closed `RecoveryRequired` | PASS |
| `F4-03` | `test/app/f4_03_global_side_effect_fencing_test.dart` | Ownership lost mid-`applier.apply` (orphan core stopped, zero `DeploymentStore`/sysproxy/TUN writes); stale `disconnect()` rejected; ownership lost mid-`disconnect()` fences TUN stop, core stop, and store clear; fenced `setSystemProxy(false)` blocked; superseded platform `revoke` cleanup blocked from clearing newer owner's `DeploymentStore` | PASS |
| `F4-04` | `test/app/f4_04_session_reacquisition_test.dart` | Restart reacquires Session ownership + restarts heartbeat + allows subsequent reload/disconnect; restart with active TUN immediately renews TUN lease & restarts periodic renew loop; journal with `activeOwnerInstanceId != null` and `expiry == 0` rejected (`verifyOwnership == false`, `renewLease == false`); live concurrent owner lease blocks startup takeover (`SESSION_OWNERSHIP_CONFLICT`); injected TUN renew transport exception never swallowed -> `Degraded` (`TUN_LEASE_RENEW_FAILED`) | PASS |
| `F4-05` | `core/svc/svc_test.go` (`TestF4_05_StrictV6LeaseAndWatchdog`), `test/app/f4_05_strict_v6_service_lease_test.dart` | Legacy v5 service refused as `SERVICE_OUTDATED` (never `Active`); v6 `start`/`proxify` missing any of the 9 mandatory fields (`health_addr`, `health_secret`, `core_instance_id`, `deployment_id`, `config_hash`, `owner`, `lease_id`, `generation`, bounded `lease_ttl_sec`) rejected; empty `payload.LeaseID` rejected by `VerifyCoreHealth`; `renew` deployment/instance/TTL mismatch rejected; expired lease causes `status` to fail-open stop immediately | PASS |
| `F4-06` | `test/app/f4_06_android_restore_barrier_test.dart`, `CoreVpnBarrierLifecycleTest.kt` | Restore while Android service unbound/unknown waits for stop ack and fails closed (`stop_unconfirmed`) without touching DB/files; startup `SESSION_JOURNAL_CORRUPT` / `DEPLOYMENT_RECORD_CORRUPT` / `DEPLOYMENT_INTERRUPTED` / `DEPLOYMENT_INCONSISTENT` / `CORE_STATE_UNKNOWN` locks native restore barrier; `verifyAndClearRecoveryBarrier()` verifies all resources and fails closed if native barrier clear throws | PASS |
| `F4-07` | `test/app/f4_07_core_health_identity_test.dart` | `AndroidCore.verifyHealth()` fails closed on mismatched/missing `deploymentId`, `configHash`, `instanceId`, or stale `generation`; `DesktopCore.verifyHealthEndpoint()` against loopback HTTP server rejects wrong Bearer token (401), empty/mismatched `deployment_id`/`config_hash`/`lease_id`; `AppState` syncs core identity on start, reload, and rollback even with TUN OFF; TUN startup reconciliation fails closed on `coreInstanceId`, `configHash`, or `generation == 0` mismatch | PASS |
| `F4-08` | `test/domain/p2_02_script_purity_test.dart` | `config?.[key]` (`unprovable`), `config?.['port']` (`violatesPurity`), `config?.['po' + 'rt']` (`unprovable`), `config?.[obj?.[key]]` (`unprovable`), `obj.evilMethod?.()`, `config?.['__proto__']`, tagged template `` tag`port` ``, malformed/unparseable syntax (`config?. + 1`, `@@invalid`, `#privateField`, unclosed paren) -> never `provenPure` | PASS |
| `F4-09` | `test/app/f4_09_immutable_snapshot_test.dart`, `test/app/aud_09_immutable_deployment_snapshot_test.dart` | Restart restores deployed `ManagedSettings` + `selections` even after SharedPreferences & DB mutated; missing `managed` rejected; corrupt element inside `bindingSlots`, `nameByNodeId`, `xrayNodeIds`, `extraListeners`, or `selections` rejected without silent filtering; tampered field failing SHA-256 `snapshotChecksum` rejected; unmigrated v1 snapshot rejected | PASS |
| `F4-10` | `test/app/deployment_state_machine_test.dart` | `RecoveryRequired -> Recovering -> Active` without `RecoveryVerificationProof` rejected; `RecoveryRequired -> Recovering -> Idle` without proof rejected; `Degraded -> Active` without `DeploymentActivationProof` rejected; incomplete proof (`coreOn: false`, `barrierCleared: false`) or stale proof generation rejected; `AppState` never emits `SessionOutcome.active` when FSM rejects Active | PASS |
| `F4-11` | `test/app/f4_11_async_shutdown_test.dart` | Delayed `onBeforePersistJournal` drains before `SessionCoordinator.shutdown()` returns; `AppState.close()` drains in-flight revoke, heartbeat, and TUN renew tasks before returning; post-shutdown commands/renewals rejected; immediate `dataDir.delete(recursive: true)` succeeds cleanly on Windows | PASS |

---

## 2. Cross-Module Integration Suite (`test/app/phase4_cross_module_integration_test.dart`)

| Scenario | Description | Result |
| --- | --- | --- |
| `IT-01` | Android cold restart with running `:core` & zero EventChannel events -> `initializeState()` + full health identity verification + snapshot A `ManagedSettings` restore + Session ownership reacquisition + reload identity sync + clean disconnect | PASS |
| `IT-02` | Pre-commit restore crash (`after_settings_import`) -> restart rolls back SQLite + SharedPreferences + `mihomo/` files atomically; unverified recovery barrier locks Android native barrier (`RecoveryRequired`) -> `verifyAndClearRecoveryBarrier()` clears both native & local barriers cleanly to `Idle` | PASS |
| `IT-03` | Windows v6 TUN full lifecycle: deploy -> restart -> verify all TUN identity fields -> reacquire Session & renew TUN lease -> periodic renewal -> injected renew rejection degrades (`TUN_LEASE_RENEW_FAILED`) -> `disconnect()` restores sysproxy, stops TUN & core, clears `DeploymentStore` | PASS |
| `IT-04` | Multi-instance race: Instance B takes over mid-apply -> Instance A compensates orphan core and touches zero global resources (`DeploymentStore`, sysproxy, TUN); stale `disconnect()` and `setSystemProxy(false)` completely blocked | PASS |
| `IT-05` | Tampered v2 snapshot (`bindingSlots` corruption) -> restart fails closed into `RecoveryRequired` -> FSM blocks `RecoveryRequired -> Recovering -> Active` bypass without `RecoveryVerificationProof` and maintains strict phase/outcome consistency | PASS |
| `IT-06` | Active heartbeat + rapid TUN renew + delayed journal write + platform revoke followed by `AppState.close()` -> all async tasks drain before `close()` resolves and immediate `dataDir.delete(recursive: true)` succeeds cleanly | PASS |

---

## 3. Execution-Path Integrity Confirmation

- `lib/app/backup.dart` contains **zero** test-only branching (`postCommitPromotion` was deleted in `088e4ba`); fault injection hooks (`injectCrashAt`, `injectFaultAt`) observe exact production stages without altering transaction or file-promotion order.
- `lib/app/session_coordinator.dart` `onBeforePersistJournal` observes the real durable journal write path without skipping lock acquisition or atomic rename.
- `DesktopCore.verifyHealth()` delegates directly to `DesktopCore.verifyHealthEndpoint()`, which is exercised against live loopback HTTP servers with real Bearer auth checks.
