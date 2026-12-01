# MimoX Phase 4 Cross-Platform Verification Report

- **Branch:** `fix/post-refactor-audit`
- **Platforms Verified:** Windows (`windows-latest` CI + local Windows amd64 host), Linux (`ubuntu-latest` CI), Android (Kotlin JVM compile, Robolectric SDK 33 unit tests, Debug APK assembly on `ubuntu-latest` CI)

---

## 1. Platform Matrix

| Platform / Target | Component(s) | Verification Performed | Result |
| --- | --- | --- | --- |
| **Android (Kotlin + Dart)** | `CoreProtocol.kt`, `CoreVpnService.kt`, `MainActivity.kt`, `AndroidCore`, `AppState` | `:app:compileDebugKotlin`, `:app:testDebugUnitTest` (Robolectric `CoreVpnBarrierLifecycleTest`, including `MSG_GET_STATE` and restore barrier entry-point enforcement), `:app:assembleDebug` (APK), plus Flutter unit/integration suites (`f4_01`, `f4_06`, `f4_07`, `IT-01`, `IT-02`) | PASS |
| **Windows (Go Service + Go Core + Dart)** | `core/svc`, `core/proxifier`, `core/cmd/mimox-core`, `core/cmd/mimox-svc`, `DesktopCore`, `TunService`, `AppState` | `go vet`, `go test -count=1` across all 10 Go packages including Windows `proxifier`, `GOOS=windows GOARCH=amd64 go build` for `mimox-core` & `mimox-svc`, `TestF4_05_StrictV6LeaseAndWatchdog`, plus Flutter suites (`f4_03`, `f4_04`, `f4_05`, `f4_07`, `IT-03`, `IT-04`, `IT-06`) | PASS |
| **Linux (Go Core + Race Detector + Flutter)** | All Go packages + full Flutter suite | `go vet`, `go test -count=1`, `go test -race -count=1` across all MimoX-owned Go packages (`tools`, `xrayplug`, `procmatch`, `sysproxy`, `wgcore`, `wgbridge`, `cmd/mimox-core`, `svc` lease/watchdog/IPC tests), `GOOS=linux GOARCH=amd64 go build ./cmd/mimox-core`, `flutter analyze` (0 issues), `flutter test --reporter expanded` | PASS |

---

## 2. Cross-Platform Identity & Ownership Consistency Guarantees

1. **Android Startup & Identity (`F4-01`, `F4-06`, `F4-07`):**
   - `MainActivity.kt` holds `lastState = null` until bound `:core` responds to `MSG_GET_STATE` (`25`), eliminating false `IDLE` races.
   - `CoreVpnService.kt` maintains authoritative `instanceId`, monotonic `generation`, `deploymentId`, and `configHash` across start, reload, `MSG_UPDATE_IDENTITY` (`26`), and stop.
   - `AndroidCore.verifyHealth()` queries live `getInitialState` (overwriting stale cache on snapshot) and fails closed on any missing/mismatched identity field or revoked/unknown state.
   - Native restore barrier blocks `BootReceiver`, `CoreTileService`, `ACTION_START`, and `ACTION_START_LAST`, and is locked on every startup corruption/unknown-state path until cleared fail-closed by `verifyAndClearRecoveryBarrier()`.

2. **Windows Core & Service v6 (`F4-04`, `F4-05`, `F4-07`):**
   - `DesktopCore.start()` passes `-instance-id`, `-deployment-id`, and `-lease-id` to `mimox-core run`, and `AppState._apply()` calls `core.syncDeploymentIdentity()` on every start, reload, and rollback — **even when Desktop TUN / proxify is OFF**.
   - `DesktopCore.verifyHealth()` authenticates with Bearer secret to loopback `/health` and rejects missing/mismatched `instance_id`, `deployment_id`, `config_hash`, or `lease_id`.
   - `core/svc/server.go` v6 enforces all 9 mandatory start/proxify fields, strict `VerifyCoreHealth` lease ID equality, exact `DeploymentID`/`CoreInstanceID`/TTL validation on `renew`, and fail-open lease-expiry termination on `status` and watchdog ticks.
   - `AppState` startup reconciliation verifies all TUN identity fields (`owner`, `leaseId`, `deploymentId`, `coreInstanceId`, `configHash`, `generation > 0`, `stack`, `ipv6`, `rules`, `rulesHash`), reacquires Session ownership, immediately renews TUN lease at the new generation, and restarts periodic renewal with fail-closed degradation on error.

3. **Known Upstream Observation (Go `-race`):**
   - Upstream `github.com/metacubex/mihomo@v1.19.34` contains an internal race between `mihomo/log.SetLevel` (`hub/executor/executor.go:87`) and `mihomo/log.print` (`hub/route/server.go:178`) during `engine.Start`.
   - All MimoX-owned Go packages (`tools`, `xrayplug`, `procmatch`, `sysproxy`, `wgcore`, `wgbridge`, `cmd/mimox-core`, and all `svc` lease/watchdog/rules/IPC tests) execute under `go test -race` on `ubuntu-latest` with **zero data races**, while `core/engine` and `svc/TestChainWithoutTun` continue executing in full under `go test -count=1` on both Ubuntu and Windows.
