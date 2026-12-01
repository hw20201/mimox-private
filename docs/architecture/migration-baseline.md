# M0 — Migration baseline inventory

Baseline commit: `ce712ad3a087d5bd00127bbe2ff9ea1f6b585176` (2026-12-01).

This file records the repository state before architecture migration. It is an
inventory, **not** a claim that the M0 verification gate has passed.

## Repository facts captured

- Flutter/Dart owns the application workflow in `lib/app/app_state.dart` and
  `lib/app/config_applier.dart`.
- `AppState._guard` serializes in-process UI operations, but it is not a
  durable cross-process session coordinator.
- `AppliedConfigs` is schema 6 and records candidate / last-good files. It
  does not identify the deployment currently owned by a particular running
  session.
- `ConfigApplier._rollback` selects the newest `last_good` row globally.
  It neither scopes the query to the deployment active before the current
  operation nor checks the file digest before reloading it.
- The desktop core protocol is line-oriented stdin/stdout with request IDs on
  reload responses. Android has a separate Kotlin service protocol and
  lifecycle.
- Windows system proxy and privileged capture are separate resources. Android
  VPN ownership remains in `:core`.
- Existing CI tests selected Go packages rather than the complete Go module.
  In particular, `wgcore`, `wgbridge`, `proxifier`, and
  `cmd/mimox-setup` are not in the baseline CI Go test command.
- The Xray acceptance test skips when its binary is unavailable. A skipped
  acceptance test is not a passed real-binary verification.
- The repository documents Android wrapper and release-signing prerequisites;
  these must be verified in a clean CI build and against an actual release
  artifact before M6 release sign-off.

## M0 evidence still required

| Gate | Evidence | State |
| --- | --- | --- |
| Clean checkout | Commit, toolchain versions, clean worktree | Not run in this environment |
| Flutter | `flutter analyze`, complete `flutter test --reporter expanded`, skip inventory | Not run in this environment |
| Go | `go vet ./...`, `go test -count=1 ./...` on Linux and Windows | Not run in this environment |
| Native Android | Clean wrapper bootstrap and Kotlin compile | Not run in this environment |
| Product fixtures | A/B/C apply and failure traces; proxy, TUN and Android VPN state | Pending |
| Release artifact | APK signature identity and in-place upgrade test | Pending |

Do not mark M0 complete based on a successful documentation commit. The
implementation phase may proceed with hermetic regression tests, while
platform/device-only gates remain explicitly pending.
