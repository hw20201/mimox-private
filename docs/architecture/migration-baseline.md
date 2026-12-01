# M0–M6 Architecture Migration Baseline & Verification Record

Baseline commit: `ce712ad3a087d5bd00127bbe2ff9ea1f6b585176` (2026-12-01).
Environment: Windows x64 (`pwsh`), Flutter 3.50.1 / Dart 3.14.0, Go 1.27.4.

This file records the pre-migration baseline, the implemented M1–M6 architectural
milestones, the exact automated verification results observed in this
environment, and the platform/device-only gates that remain explicitly pending.

## Implemented Milestones Summary

| Milestone | Scope | Key Modules |
| --- | --- | --- |
| **M1 (R1–R3 / M1-WIN-01)** | Explicit runtime facts (`ResourceState`, `SessionOutcome`, `ActiveDeployment`, `RollbackEvidence`, `StructuredRuntimeError`), exact deployment rollback with SHA-256 verification, Windows 4-field sysproxy snapshot + durable v2 receipt + external-modification preservation | `lib/app/runtime_facts.dart`, `lib/app/config_applier.dart`, `lib/app/app_state.dart`, `core/sysproxy/*`, `core/cmd/mimox-core/main.go` |
| **M2 (D2–D3 / DATA-03..05)** | Frozen compile input, binding-independent `SemanticPlan` + `planId`, separate `materializePlan` with port collision checks, deterministic equal-priority override tie-breaking, explicit `EngineRegistry` capability model | `lib/domain/plan_compiler.dart`, `lib/domain/engine_capabilities.dart`, `lib/domain/overrides.dart`, `lib/app/config_applier.dart` |
| **M3 (R4)** | Single user-mode `SessionCoordinator` (`hello`, `inspect`, `watch`, `submit`, `revoke`, `acceptCallback`), separate durable `session/journal.json` WAL/receipt store, dedup-before-CAS, `IdConflict`/`StaleGeneration`/`EpochMismatch`/`SnapshotRequired`, wired through `AppState` | `lib/app/session_coordinator.dart`, `lib/app/app_state.dart` |
| **M4 (R5–R7)** | Core topology preflight (`PreflightReload`) before mutating Xray sidecar, `PING#<id>`/`PONG#<id>`, Windows privileged service protocol v6 (`owner`, `lease_id`, `deployment_id`, `hello`, cross-user refusal, stale lease rejection), Android `instanceId`/`generation` + `onRevoke` priority fencing + single-close FD handoff + cross-process `restore-barrier` | `core/engine/engine.go`, `core/cmd/mimox-core/main.go`, `core/svc/server.go`, `lib/core_bridge/tun_service.dart`, `lib/core_bridge/android_core.dart`, `android/.../core/*`, `android/.../MainActivity.kt` |
| **M5 (DATA-01 / DATA-06..08)** | Schema v7 (`CatalogMeta` + `Profiles.refreshSeq`), pre-transaction core validation with conditional `catalog_revision`/`catalog_epoch`/`refresh_seq` commit, raw-file pinning & deferred GC, backup format v2 (SHA-256 manifest, secret stripping, preflight quotas, v1 compatibility across schemas 1..6), durable `restore-journal.json` (`Prepared -> Switching -> Committed`) | `lib/data/db.dart`, `lib/data/db.g.dart`, `lib/data/profile_repo.dart`, `lib/app/backup.dart` |
| **M6 (Q1–Q3)** | Bounded telemetry drop counters (`droppedLogLines`, `droppedTrafficSamples`), recursive secret redaction in diagnostics bundle, non-color accessible `Semantics` labels in takeover controls, architectural purity/version/redaction CI gates, expanded CI Go + Android Gradle checks | `lib/app/app_state.dart`, `lib/app/diagnostics.dart`, `lib/ui/takeover.dart`, `test/architecture_gates_test.dart`, `.github/workflows/ci.yml` |

## Observed Verification Results (Hermetic / Host)

| Gate | Command | Observed Result |
| --- | --- | --- |
| Flutter static analysis | `flutter analyze` | **Passed** — `No issues found!` |
| Flutter unit & widget suite | `flutter test --reporter compact` | **Passed** — 250 passed, 0 failed, 11 skipped (existing platform/real-core skipped tests; never counted as passed) |
| Go formatting (modified files) | `gofmt -l core/sysproxy/*.go core/engine/engine*.go core/svc/server.go core/svc/svc_test.go core/cmd/mimox-core/main.go` | **Passed** — 0 unformatted files |
| Go vet & tests (all 9 testable packages) | `go vet` + `go test -count=1 ./engine ./tools ./xrayplug ./svc ./procmatch ./sysproxy ./wgcore ./wgbridge ./proxifier` | **Passed** — 9/9 packages passed |
| Windows Go binary compile smoke | `go build ./cmd/mimox-core ./cmd/mimox-svc` | **Passed** — clean compile (temp output removed) |

## Platform / Device-Only Gates Still Pending

The following gates cannot be verified without dedicated CI/VM/device environments and remain explicitly pending before release sign-off:

| Gate | Required Evidence | State |
| --- | --- | --- |
| Linux CI Go suite | `go vet` & `go test -count=1` on `ubuntu-latest` | Pending CI run |
| Android Gradle / Kotlin compile | `gradle :app:compileDebugKotlin --no-daemon` in CI/Android SDK environment | Pending CI run |
| Real-binary Xray acceptance | `TestXrayAcceptance` with real `xray` binary (skipped when binary absent) | Pending |
| Windows VM end-to-end | Live registry PAC/proxy recovery across crash/reboot + real `mimox-svc` multi-session lease arbitration | Pending |
| Android device end-to-end | Live `VpnService` revoke/FD handoff, Quick Settings tile, boot receiver, and release APK signature / in-place upgrade verification | Pending |
