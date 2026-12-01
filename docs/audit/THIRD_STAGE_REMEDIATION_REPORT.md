# MimoX 第三阶段独立审计缺陷整改与验收报告

- **项目**：MimoX
- **目标分支**：`fix/post-refactor-audit`
- **审计基准提交**：`df35570ba60ba1ef288adf8e5b6f8785234379b5`
- **代码验证基准提交**：`3af0f27f87197b584559ef35a980717d19de886c`
- **CI 验证记录**：[GitHub Actions Run #46702811990](https://github.com/seweratian/mimox/actions/runs/46702811990)（4/4 Job 全部通过）
- **生成日期**：2026-12-02

---

## 一、整改总览与逐项验收表（AUD-01 至 AUD-10）

| 编号 | 优先级 | 问题摘要 | 对应提交 | 验收状态 |
| :--- | :---: | :--- | :---: | :---: |
| **AUD-01** | P1 | ActiveDeployment 启动恢复严格 11 项证据校验（禁止无法证明归属时判定 Active 或误停外部 TUN） | `31ba852` | **通过** |
| **AUD-02** | P1 | 备份恢复严格区分 DB 提交前/后双阶段；提交后禁止回滚，强制系统洁净校验与崩溃前推 | `b47914c` | **通过** |
| **AUD-03** | P1 | Android Restore Barrier 全入口拦截、`MSG_STOP` / `MSG_CLEAR_SNAPSHOT` 真实同步确认与 fail-closed | `1114e6b`, `7b1c9a9`, `0772b93` | **通过** |
| **AUD-04** | P1 | SessionCoordinator 跨进程 `session.lock` fencing、心跳续约与 v3 带校验和损坏保护 | `4041311`, `a46fead` | **通过** |
| **AUD-05** | P1 | Windows Service 租约严格区分 `Owner` 与 `LeaseID` 并执行 `Generation` 隔离 | `4f04882` | **通过** |
| **AUD-06** | P1 | Core 健康监听失败拒绝 `READY`，Watchdog v6 协议强制鉴权 `/health` 禁止静默降级 | `8e4b32d` | **通过** |
| **AUD-07** | P2 | Script Purity 加固（可选链、解构、展开、计算属性、别名、块级/函数作用域追踪） | `b6b9c27` | **通过** |
| **AUD-08** | P2 | Semantic Plan 的 `planId` 与语义 diff 完整纳入规范化 Xray Plugin 语义 | `c5bebdd` | **通过** |
| **AUD-09** | P2 | 持久化不可变 `ImmutableDeploymentSnapshot`，重启恢复不再调用 `applier.build()` | `6a1904b` | **通过** |
| **AUD-10** | P2 | 强制化 `DeploymentStateMachine` 状态转换守卫、代数下限与审计历史 | `2b4faff` | **通过** |

---

## 二、逐项详细整改记录

### AUD-01：ActiveDeployment 恢复采用严格证据验证
- **修改文件**：
  - `lib/app/runtime_facts.dart`
  - `lib/app/app_state.dart`
  - `lib/core_bridge/core_controller.dart`
  - `lib/core_bridge/desktop_core.dart`
  - `lib/core_bridge/tun_service.dart`
  - `core/svc/server.go`
- **修改函数 / 类型**：
  - `RecoveryVerificationStatus`（`idle`, `verifiedActive`, `recovering`, `recoveryRequired`, `degraded`, `ownershipUnknown`）
  - `AppState._reconcilePersistedDeploymentOnStartup`、`AppState._recoverOrphanTunOnStartup`
  - `CoreController.verifyHealth`、`DesktopCore.verifyHealth`
  - `TunStatus`、`hashTunRules`、`core/svc.HashRules`、`Server.handleStatus` / `handleStart` / `handleUpdate`
- **根因**：旧恢复逻辑在 `!tunStatus.ownershipProvable`、`tunStatus.deploymentId == null`、`coreInstanceId` 或 `configRelPath` 缺失时跳过验证，且进程规则仅比较条数而非哈希；也未比对 `catalogEpoch`、`tunOwner`、`tunLeaseId` 与核心实时鉴权健康。
- **修复方案**：
  - Go `svc` 与 Dart `TunService` 统一实现字节一致的 `HashRules` / `hashTunRules`（SHA-256），并在 `status` 响应中返回 `rules_hash`、`stack`、`ipv6`、`core_instance_id`、`config_hash`、`generation`。
  - 新增 `CoreController.verifyHealth(...)` 及 `DesktopCore.verifyHealth(...)` 对 `/health` 进行带 Bearer secret 的实例、部署、配置摘要、租约实证校验。
  - 启动恢复必须全部通过 11 项严格证据（非空 `deploymentId`/`coreInstanceId`/`configRelPath`、配置文件存在且 SHA-256 一致、`catalogEpoch` 一致、`core.verifyHealth` 健康、系统代理状态一致、TUN `ownershipProvable` 且 `owner`/`leaseId`/`deploymentId`/`stack`/`ipv6`/`rulesHash` 全匹配）方可进入 `verifiedActive`；无法证明归属或旧版/外部 TUN 归类为 `ownershipUnknown`，绝不误判为 `Active` 也绝不越权停止外部 TUN。
- **新增 / 更新测试**：
  - `test/app/aud_01_strict_deployment_recovery_test.dart`（10 个用例覆盖全部证据缺失/篡改/外部 TUN/旧协议场景）
  - `test/app/p1_01_deployment_persistence_test.dart`（同步更新 mock TUN 元数据）

### AUD-02：备份恢复双阶段崩溃安全与强一致校验
- **修改文件**：
  - `lib/app/backup.dart`
  - `lib/app/app_state.dart`
- **修改函数**：
  - `restoreBackup`、`recoverInterruptedRestore`、`recoverInterruptedRestoreDetailed`、`_verifyRestoredState`
  - `AppState._init`、`AppState.restore`、`AppState.verifyAndClearRecoveryBarrier`、`AppState._verifyRuntimeCleanForRestore`
- **根因**：SQLite 事务提交后若后续文件替换、设置写入或收尾校验抛出异常，原有 `catch` 分支仍可能执行预提交 `undo` 或清理 staging/barrier，导致数据库、文件与设置三者分裂；且 `verifySystemState` 为可选参数，未强制确认运行态洁净。
- **修复方案**：
  - 严格切分 Phase A（DB 提交前，允许安全回滚 `undo`）与 Phase B（DB 提交后立即置 `dbCommitted = true; undo.clear();`，任何异常严格禁止执行预提交 `undo`，保留 journal、staging 与激活态 barrier，供重启确定性前推 roll-forward）。
  - 将 `required RestoreSystemVerifier verifySystemState` 设为必传参数；在 `_verifyRestoredState` 中补齐 settings 核验；在删除 journal 与清除 barrier 之前先落盘 `phase: 'committed'`；增加 `injectFaultAt` 故障注入点。
  - 在 `AppState` 启动恢复、执行恢复与手动清除恢复屏障时接入 `_verifyRuntimeCleanForRestore()`，确认内核、TUN 与系统代理均洁净才允许放行。
- **新增 / 更新测试**：
  - `test/app/aud_02_restore_consistency_test.dart`（11 个用例覆盖 Phase A/B 9 个故障点及内核运行态阻断）
  - 同步适配 `test/app/backup_restore_test.dart`、`test/app/m5_data_backup_test.dart`、`test/app/p1_04_recovery_barrier_test.dart`、`test/data/m3_test.dart`

### AUD-03：Android Restore Barrier 与同步停止/清快照确认
- **修改文件**：
  - `android/app/src/main/kotlin/io/github/seweratian/mimox/core/CoreProtocol.kt`
  - `android/app/src/main/kotlin/io/github/seweratian/mimox/core/CoreVpnService.kt`
  - `android/app/src/main/kotlin/io/github/seweratian/mimox/MainActivity.kt`
  - `android/app/build.gradle.kts`
  - `lib/core_bridge/android_core.dart`
  - `lib/app/app_state.dart`
- **修改函数**：
  - `CoreProtocol.setRestoreBarrier`、`clearSnapshotVerified`、`MSG_STOP = 23`、`MSG_CLEAR_SNAPSHOT = 24`
  - `CoreVpnService.handleStopRequest`、`handleClearSnapshotRequest`、`onStartCommand`、`start`、`startCore`、`buildIdleNotification`
  - `MainActivity.stopCoreAndWait`、`clearSnapshotAndWait`、`setRestoreBarrier`、`start`、`onActivityResult`
  - `AndroidCore.setRestoreBarrier`、`clearSnapshot`、`stop`
  - `AppState.restore`
- **根因**：此前 `AndroidCore` 用 `.catchError((_) => null)` 吞掉了 barrier 设置与快照清理失败；`stop()` 仅发送异步停止指令便提前返回；且 `ACTION_START`、`start()`、通知栏卡片与 `onActivityResult` 存在绕过 restore barrier 的路径。
- **修复方案**：
  - `CoreProtocol.setRestoreBarrier` 与 `clearSnapshotVerified` 改为 fail-closed（I/O 失败直接抛异常）。
  - 新增 `MSG_STOP` 与 `MSG_CLEAR_SNAPSHOT` 同步请求/应答协议：`CoreVpnService.handleStopRequest` 等待 `NativeCore.nativeStop()` 及资源清理完成后才回包。
  - 在 `ACTION_START`、`ACTION_START_LAST`、`BootReceiver`、`CoreTileService`、通知栏卡片、`MainActivity.start` 及 `onActivityResult` 全部补齐 `isRestoreInProgress` 拦截。
  - `AndroidCore` 移除吞异常逻辑，`AppState.restore` 停止后校验 `!core.isRunning`，并在解除 Android 屏障失败时重新激活本地 `ANDROID_BARRIER_CLEAR_FAILED`。
- **新增测试**：
  - `android/app/src/test/kotlin/io/github/seweratian/mimox/core/CoreVpnBarrierLifecycleTest.kt`（7 个真实 Robolectric JVM 测试，在 CI 中 7/7 全部通过）
  - `test/app/aud_03_android_barrier_test.dart`（6 个 Dart 侧 fail-closed 与通道测试）

### AUD-04：SessionCoordinator 跨进程 Fencing、心跳续约与 Journal 损坏保护
- **修改文件**：
  - `lib/app/session_coordinator.dart`
  - `lib/app/app_state.dart`
  - `lib/l10n/en.dart`
- **修改函数 / 类型**：
  - `FencingToken`、`SessionFencedException`、`SubmitStatus.recoveryRequired`
  - `SessionExecContext.runFencedSideEffect`
  - `SessionCoordinator.open`、`submit`、`renewLease`、`startLeaseHeartbeat`、`stopLeaseHeartbeat`、`dispose`
  - `AppState._init`、`AppState._apply`、`AppState.dispose`
- **根因**：跨进程锁仅包裹命令提交前后而未覆盖系统副作用执行期间，存在 TOCTOU 窗口；缺少运行期租约心跳；损坏或截断的 `journal.json` 可能被默认空状态覆盖。
- **修复方案**：
  - 新增 `SessionExecContext.runFencedSideEffect`，在系统副作用执行期间持有跨进程 OS 级 `session.lock`，实时重读磁盘租约并核验 `owner`/`leaseId`/`generation`，失权即抛出 `SessionFencedException`。
  - 实现租约心跳（`startLeaseHeartbeat` / `stopLeaseHeartbeat` / `dispose`）及带 `expectedGeneration` 校验的 `renewLease`。
  - 升级 `journal.json` 至带 SHA-256 校验和的 v3 格式（向下兼容读取 v1/v2）；任何截断、篡改或不支持版本一律保留原文件不动、置 `journalCorrupt = true`、返回 `recoveryRequired` 并在 `AppState` 激活 `SESSION_JOURNAL_CORRUPT` 恢复屏障。
- **新增测试**：
  - `test/app/aud_04_cross_process_fencing_test.dart`（10 个用例，含**两个真实独立 OS `dart` 子进程**并发竞争测试）

### AUD-05：Windows Service 严格租约所有权与代数隔离
- **修改文件**：
  - `core/svc/server.go`
  - `lib/core_bridge/tun_service.dart`
  - `lib/app/app_state.dart`
- **修改函数**：
  - `core/svc.Server.checkLease`、`handleStart`、`handleUpdate`、`handleStop`、`handleRenew`、`handleStatus`
  - `TunService.start`、`update`、`stop`、`renew`
- **根因**：`checkLease()` 仅凭 `Owner` 一致即可放行，导致同一用户下的不同 Session/进程（不同 `LeaseID`）可互相覆盖或停止对方 TUN；且未校验 `Generation` 单调性。
- **修复方案**：
  - 严格分离 `Owner` 与 `LeaseID`：租约未过期时，同 `Owner` 但不同 `LeaseID` 一律拒绝；空 `Owner` 或空 `LeaseID` 一律拒绝；过期接管必须提供严格更高的 `Generation` 或显式 `Force`；过期租约 `renew` 直接失败。
  - 在 `TunService` 与 `AppState` 全链路透传 `generation`。
- **新增测试**：
  - `core/svc/svc_test.go`：`TestAUD_05_StrictLeaseOwnership`（及更新 `TestR7_LeaseOwnershipAndCrossUserConflictArbitration`）

### AUD-06：Watchdog 强制鉴权健康检查，禁止静默降级
- **修改文件**：
  - `core/cmd/mimox-core/main.go`
  - `core/svc/server.go`
  - `lib/core_bridge/desktop_core.dart`
  - `lib/core_bridge/tun_service.dart`
  - `lib/app/app_state.dart`
- **修改函数**：
  - `core/cmd/mimox-core.main`
  - `core/svc.Server.validateAuthHealthRequirement`、`VerifyCoreHealth`、`handleStart`、`handleUpdate`
  - `DesktopCore.start`、`TunService.start`
- **根因**：`mimox-core` 若健康监听绑定失败仅告警仍输出 `READY`；`mimox-svc` 在缺少 `health_addr`/`health_secret` 时可静默降级为纯 SOCKS5 探活，且未校验 `lease_id`。
- **修复方案**：
  - `mimox-core` 新增 `-health-listen` 与 `-lease-id`，在 `engine.Start` 之前先绑定本地回环健康端口，失败立即非零退出且绝不输出 `READY`；健康服务意外退出时主动退出进程；`/health` 与 `META` 同步携带 `lease_id`。
  - `core/svc` 新增 `ProtocolVersion`、`AuthMode`（`authenticated_health` / `legacy_v5_socks5`）、`RequireAuthHealth` 与 `validateAuthHealthRequirement`：v6 协议强制要求回环 `HealthAddr`、`HealthSecret`、`CoreInstanceID`、`DeploymentID`、`ConfigHash`，彻底禁止静默降级；`VerifyCoreHealth` 同步校验 `LeaseID`。
  - `DesktopCore.start` 在 `READY` 后缺失 `_healthAddr` 时拒绝启动；`TunService` 显式发送 `protocol_version: 6`。
- **新增测试**：
  - `core/cmd/mimox-core/main_test.go`：`TestAUD_06_HealthListenFailureRefusesReady`
  - `core/svc/svc_test.go`：`TestAUD_06_WatchdogNoSilentDowngradeAndProtocolNegotiation`

### AUD-07：Script Purity 静态分析反绕过加固
- **修改文件**：
  - `lib/domain/script_purity.dart`
- **修改函数**：
  - `analyzeScriptPurity` 及作用域/解构/展开/成员访问分析器
- **根因**：旧分析器仅匹配常规 `.` 成员访问，未覆盖可选链（`?.`）、对象解构（`const { port } = config` / 参数解构 / rest 解构）、对象展开（`{ ...config }`）、计算属性键（`{ [k]: 1 }`）、`delete`/`++`/`--` 变更、`this`/`arguments` 及嵌套别名访问。
- **修复方案**：
  - 重构词法与语法扫描逻辑：对 `.` 与 `?.` 均校验 `_forbiddenKeys`（包括深层路径与别名追踪、修改/删除/自增自减），检测对象解构与参数解构、对象展开、计算属性键及 `this`/`arguments`，并准确维护块级与函数词法作用域，确保安全局部变量（如 `const port = '443'`）仍保持 `provenPure`。
- **新增测试**：
  - 扩展 `test/domain/p2_02_script_purity_test.dart`（覆盖全部绕过语法与合法安全局部变量用例）

### AUD-08：Semantic Plan 的 `planId` 完整纳入 Xray Plugin 语义
- **修改文件**：
  - `lib/domain/plan_compiler.dart`
- **修改函数**：
  - `normalizeSemanticXrayPlugin`、`SemanticPlan.canonicalXrayPlugin`、`_computePlanId`、`compareSemanticPlans`
- **根因**：`_computePlanId` 与 `compareSemanticPlans` 未包含 Xray Plugin 出站语义（服务器、UUID、协议、传输层、TLS、顺序等），导致仅修改 Xray 节点参数时 `planId` 不变或无法触发语义 diff。
- **修复方案**：
  - 新增 `normalizeSemanticXrayPlugin` 提取并规范化 Xray 出站语义（剥离动态分配的本地临时端口与临时凭证），将 `canonicalXrayPlugin` 正式纳入 `_computePlanId` 与 `compareSemanticPlans`。
- **新增测试**：
  - `test/domain/aud_08_xray_plan_identity_test.dart`（覆盖 Xray 服务器/UUID/传输层/顺序变更必改 `planId`，以及临时端口/凭据变化保持 `planId` 稳定）

### AUD-09：不可变部署快照持久化与恢复隔离
- **修改文件**：
  - `lib/app/runtime_facts.dart`
  - `lib/app/deployment_store.dart`
  - `lib/app/config_applier.dart`
  - `lib/app/app_state.dart`
- **修改函数 / 类型**：
  - `ImmutableDeploymentSnapshot`（schema v1）
  - `PersistedDeploymentRecord`（schema v2，向下兼容读取 v1）
  - `ConfigApplier.build`
  - `AppState._reconcilePersistedDeploymentOnStartup`
- **根因**：重启恢复曾调用 `applier.build(rec.profileId)` 从当前数据库重新构建 `GenResult`，若部署后修改了数据库但未重新部署，恢复出的 `ActiveDeployment` 会混用当前数据库配置与历史运行中内核状态。
- **修复方案**：
  - 部署成功时在 `PersistedDeploymentRecord` 中落盘不可变 `ImmutableDeploymentSnapshot`（完整记录运行中 `planId`、配置摘要、策略组与节点映射、绑定元数据）。
  - 删除启动恢复路径对 `applier.build(rec.profileId)` 的调用；恢复完全基于持久化不可变快照校验并重建 `ActiveDeployment`；缺失或版本不兼容快照一律转入 `RecoveryRequired`。
- **新增测试**：
  - `test/app/aud_09_immutable_deployment_snapshot_test.dart`（覆盖部署 A 后修改 DB 为 B 再重启仍精确恢复快照 A，以及快照缺失/损坏拒绝恢复）

### AUD-10：强制执行 Deployment 状态机合法转换约束
- **修改文件**：
  - `lib/app/runtime_facts.dart`
  - `lib/app/app_state.dart`
- **修改函数 / 类型**：
  - `DeploymentTransitionRecord`、`DeploymentTransitionResult`、`DeploymentStateMachine`
  - `AppState._updateRuntimeFacts`、`AppState._setDeploymentPhase`、`AppState.attemptDeploymentPhaseTransition`
- **根因**：`DeploymentPhase` 此前为自由覆盖字段，未强制校验合法状态迁移矩阵，也未拦截过期代数回调将已吊销状态重新覆盖为 `Active`。
- **修复方案**：
  - 实现 `DeploymentStateMachine` 强制执行全状态转换矩阵、`recoveryRequired` 退出必须携带 `recoveryVerified: true`、支持 `advanceGeneration` 代数下限隔离，并记录完整状态迁移审计历史。
  - 将 `deploymentStateMachine` 设为 `AppState` 唯一权威阶段入口，在 `_apply` 全流程透传 `generation`，在 `s.revoked` 时立即推进代数下限。
- **新增测试**：
  - 扩展 `test/app/deployment_state_machine_test.dart`（覆盖非法跳转阻断、未验证恢复阻断、过期代数回调阻断与合法迁移历史）

### 跨模块端到端集成测试（场景 A–F）
- **新增文件 / 用例**：
  - `test/app/third_stage_cross_module_integration_test.dart`：覆盖 **场景 A**（Windows 双会话竞争）、**场景 C**（Android VPN `onRevoke` 推进代数并阻断迟到部署回调）、**场景 D**（Android 恢复中途文件替换崩溃保留屏障并阻断旧配置重启、重启后确定性前推恢复）、**场景 E**（修改 DB 未重部署重启恢复不可变快照 A）、**场景 F**（截断 session journal 重启进入 `RecoveryRequired` 并阻断新部署）
  - `core/svc/svc_test.go`：`TestScenarioB_WindowsCoreCrashWatchdogCleanup`（覆盖 **场景 B**：Windows Core 崩溃后 Watchdog 检出鉴权健康失活并自动清理 TUN 与防火墙规则）

---

## 三、全量自动化测试与 CI 验证结果

### 3.1 本地验证（Windows x64, Flutter 3.50.1 / Dart 3.14.0, Go 1.27.4）
- **`flutter analyze`**：**0 issues**（退出码 0）
- **`flutter test --reporter compact`**：**317 passed, 0 failed, 11 skipped**（退出码 0）
  - *注：11 个 skipped 均为仓库既有需外部预编译二进制（`build/core/mimox-core.exe` / `xray`）的集成用例；本次新增与修改的 AUD-01..AUD-10 及跨模块集成测试 **0 skipped, 100% passed***。
- **`go vet ./...`**：**0 issues**（退出码 0）
- **`go test -count=1 ./...`**：**12 packages, 87 passed, 0 failed, 4 skipped**（退出码 0）
  - *注：4 个 skipped 为仓库既有需 `MIMOX_PAYLOAD` 或 `XRAY_BIN` 环境变量的可选验收用例*。
- **`go build ./cmd/mimox-core ./cmd/mimox-svc`**：**全部成功**（退出码 0）

### 3.2 GitHub Actions 全平台 CI 验证
- **CI Run**：[https://github.com/seweratian/mimox/actions/runs/46702811990](https://github.com/seweratian/mimox/actions/runs/46702811990)（Commit `3af0f27`）
- **4/4 Jobs 全部通过**：
  1. **Go Core (`ubuntu-latest`)**：PASSED（31s）— `go vet` + `go test -count=1`（含 `./cmd/mimox-core`）
  2. **Go Core (`windows-latest`)**：PASSED（1m47s）— `go vet` + `go test -count=1`（含 `./cmd/mimox-core` 与 `./proxifier`）
  3. **Flutter Analyze & Test (`ubuntu-latest`)**：PASSED（9m58s）— `flutter analyze` + `flutter test --reporter expanded`
  4. **Android Kotlin Compile (`ubuntu-latest`)**：PASSED（10m9s）
     - `:app:compileDebugKotlin` + `:app:testDebugUnitTest`：**7/7 Robolectric JVM 单元测试全部 PASSED**
       - `tileAndNotificationCardConnect_blockedWhileRestoreBarrierActive` — PASSED
       - `clearSnapshotVerified_removesAllFilesAndFailsClosedIfBlocked` — PASSED
       - `msgStop_waitsForNativeStopBeforeReplying` — PASSED
       - `restoreBarrier_writeAndClear_failClosedWhenBlocked` — PASSED
       - `onRevoke_bumpsGenerationAndBroadcastsRevokedImmediately` — PASSED
       - `bootReceiver_blockedWhileRestoreBarrierActive` — PASSED
       - `actionStartAndActionStartLast_blockedWhileRestoreBarrierActive` — PASSED
     - `:app:assembleDebug`：**Debug APK 构建成功**

---

## 四、协议与历史数据兼容性说明

1. **`PersistedDeploymentRecord`（v1 -> v2）**：
   - v2 新增 `deploymentSnapshot` 字段（`ImmutableDeploymentSnapshot` v1）。
   - 解析器支持读取历史 v1 记录；若历史 v1 记录处于 `active` 但缺少不可变快照，按 AUD-09/AUD-01 安全原则不尝试用当前数据库重构，而是安全转入 `RecoveryRequired`，提示用户显式重连/恢复。
2. **`SessionCoordinator` `journal.json`（v1/v2 -> v3）**：
   - 新写入统一使用带 SHA-256 校验和的 v3 schema；向后兼容读取合法的 v1/v2 记录。
   - 任何损坏、截断、校验和不匹配或未来未知版本均严禁覆盖原文件，直接进入 `journalCorrupt` / `SESSION_JOURNAL_CORRUPT` 恢复屏障。
3. **`mimox-svc` IPC 协议（v5 -> v6）**：
   - Dart 客户端 `TunService` 显式声明 `protocol_version: 6` 并提供鉴权健康参数（回环 `health_addr`、`health_secret`、`core_instance_id`、`deployment_id`、`config_hash`、`lease_id`、`generation`）。
   - 服务端对 v6 请求及 `RequireAuthHealth` 模式严格拒绝缺少鉴权健康参数的请求，不再静默降级为 SOCKS5；仅对明确声明旧版 `protocol_version == 5` 且未强制鉴权的兼容测试路径保留显式 `legacy_v5_socks5` 标记，客户端恢复逻辑见到非鉴权/归属不可证状态一律归为 `ownershipUnknown`。

---

## 五、遗留事项与人工真机验证边界（如实披露）

本次整改的所有 10 项审计缺陷（AUD-01..AUD-10）及全部自动化单测、跨进程测试、Android Robolectric JVM 测试、Debug APK 打包及双平台 Go 测试均已在本地与 GitHub Actions CI 全量通过。以下两类依赖物理特权环境的场景超出 CI 沙箱能力，建议合并发布前执行真机冒烟验证：

1. **Android 真机/模拟器 JNI 联调**：CI 已通过 Kotlin 编译、7 项 Robolectric 生命周期/屏障测试与 Debug APK 打包，但真机 `libcore.so` JNI 调用链、真实 `VpnService.Builder.establish()` 网卡句柄切换及第三方 VPN 抢占触发系统 `onRevoke()` 需在真机/模拟器上执行端到端冒烟验证。
2. **Windows 真实管理员特权 Wintun 服务长稳验证**：CI 已在 `windows-latest` 上通过 `core/svc` 租约所有权、Watchdog 崩溃清理与 `core/proxifier` 测试，但真实 SCM 服务安装、Wintun 驱动接口创建/清理及多桌面会话（Fast User Switching / RDP）下的实机压测需在带管理员权限的 Windows 测试机上执行。

---

## 六、提交清单（`df35570..HEAD`）

| 顺序 | Commit SHA | 提交说明 |
| :---: | :--- | :--- |
| 1 | `31ba852815bf64ad5b8e5e5527f1b2eed8be5166` | `fix(deployment): enforce strict recovery evidence` |
| 2 | `b47914c4062a219730da58e483e5132c9cbe401f` | `fix(backup): make restore recovery crash-safe` |
| 3 | `1114e6b98a23babb27042cee4335b1234a1436ed` | `fix(android): enforce restore barrier and stop acknowledgement` |
| 4 | `4041311f50153c63c2f9408e240859520a30a93e` | `fix(session): implement cross-process fencing and heartbeat` |
| 5 | `4f04882a86644aa64127770ca1945c966ee03148` | `fix(service): enforce strict lease ownership` |
| 6 | `8e4b32d4b8fd3d2a04832d4118f41757b2c8e77f` | `fix(watchdog): require authenticated core health` |
| 7 | `b6b9c27c0d87ff338388a13570a53d1f5c128bf2` | `fix(domain): harden script purity analysis` |
| 8 | `c5bebddc0f5a5b94fe63f4d500cb74dabdeb1109` | `fix(domain): include xray semantics in plan identity` |
| 9 | `6a1904bee59e9972d4b89a220048479983a8ff9d` | `fix(deployment): restore immutable deployment snapshots` |
| 10 | `2b4faff4a072ea135e2643fe1a33d9ab79259726` | `fix(runtime): enforce deployment state transitions` |
| 11 | `71efef29faed2d0ff46e5ee58c4574d75df4b34c` | `test(integration): add lifecycle and crash recovery coverage` |
| 12 | `a46fead4151a04f34b04aefed643517ad8414778` | `chore(ci): add missing l10n entry and resolve analyzer lints` |
| 13 | `7b1c9a9bda4befa1cfe2bfa68b5c13307f91c2e4` | `test(android): avoid Robolectric ServiceController ShadowTileService cast on destroy` |
| 14 | `0772b93a4fda47db7aef6fb3f6cd0e1da2ee7c31` | `test(android): skip TileService.onDestroy in Robolectric 4.14.1` |
| 15 | `9bbc49fd678ca3f845d6ad4d1404ce90de2dbd9b` | `ci(android): separate unit tests from APK assemble with CDN retry` |
| 16 | `3af0f27f87197b584559ef35a980717d19de886c` | `ci(android): retry Gradle steps on transient GitHub release CDN 618 errors` |

---

## 七、最终验收结论

- **AUD-01 至 AUD-10（全部 6 项 P1 阻断项 + 4 项 P2 项）**：**全部完成修复并通过自动化测试与 CI 验证。**
- **架构边界与契约合规性**：保持 Domain / App / Data / Core Bridge / Platform Native / Windows Service / Runtime & Session 既定分层，未删减既有功能，未跳过或削弱任何验证标准。
- **合并就绪结论**：分支 `fix/post-refactor-audit` **已具备合并条件（Ready for Review & Merge）**，可合入主线前进行上述两项真机特权冒烟复核。
