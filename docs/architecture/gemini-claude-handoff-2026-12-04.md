# MimoX 开发交接｜Gemini → Claude（仅 #7 & #12）

**交接日期**：2026-12-04  
**交接范围**：仅限 [PR #7](https://github.com/seweratian/mimox/pull/7)（`9b352b7`）与 [PR #12](https://github.com/seweratian/mimox/pull/12)（`10d3988`）。后续代码修改、分支同步、复验与合入全部由 Claude 接手。

---

## 1. 最终提交与分支关系

| PR | 分支 | 最终 HEAD（完整 SHA） | Base / 分叉基线 | 状态 |
| --- | --- | --- | --- | --- |
| [#7](https://github.com/seweratian/mimox/pull/7) | `fix/m1-m2-technical-debt` | `9b352b7faa53407278b288c6d2c8b4c529a78da9`（`9b352b7`） | Base: `refactor/m3-win-01`；已合入最终 M3 `2c5f12febad41982475056d69ed8c9542427b8a2`（`2c5f12f`，含 #6 退出修复与 #11 `1531a92`） | Draft · CI 5/5 PASS |
| [#12](https://github.com/seweratian/mimox/pull/12) | `fix/m2-proxies-history-attribution` | `10d3988500fdba444063a241c4cfc89793c9113f`（`10d3988`） | Base: `fix/m1-m2-technical-debt`；从 #7 的 `fd62249ad0154a2fca34c30ad81a41a67c5d699a`（`fd62249`）分出 | Draft · CI 5/5 PASS |

### #7 核心提交脉络（`origin/refactor/m3-win-01..9b352b7`）
- `c5f165e` / `a96ef05`：M1 READY 失败后的退出状态保留与立即退出结构化 `ERROR` 竞态修复。
- `e38ab55` / `aa8b0a8` / `d76fb9b`：M2 自动换引擎能力单次求值、测速样本绑定节点/后端/部署，以及部署行变化时重测或丢弃旧 Xray 样本。
- `df08dc8` / `4471889` / `28f2371` / `02e1822`：`XrayPorts` 按部署管理、Xray 版本握手（非零退出归为 `unknown`）、订阅内容校验与本机插件兼容性分离。
- `8c83fd2` / `6d73803` / `a8a2e89` / `2c859c6` / `83ad95e` / `7e7d088`：`mihomo` `mixed-port` 监听发布顺序收口（保留 `ApplyConfig` 为唯一配置入口）、Linux `inode 0` 等待、`//go:build windows` 与 `//go:build linux && !android` 平台限制、不支持平台/Android 绝不将未检查归属报告为已验证并保留 Android 原启动/重载语义。
- `9b352b7`：独立同步提交，合入最终 M3 `2c5f12f`（无冲突，未扩大 #7 范围）。

### #12 提交与改动范围（`fd62249..10d3988`）
- `c169136`：`fix(m2): verify deployment provenance and timestamps before adopting /proxies history delays`
- `10d3988`：`fix(m2): pause /proxies history adoption while candidate deployment is unsettled`
- 涉及文件（共 6 个，见 [#12 Files](https://github.com/seweratian/mimox/pull/12/files)）：
  - [`lib/core_bridge/mihomo_api.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/lib/core_bridge/mihomo_api.dart)
  - [`lib/app/config_applier.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/lib/app/config_applier.dart)
  - [`lib/app/runtime_facts.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/lib/app/runtime_facts.dart)
  - [`lib/app/app_state.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/lib/app/app_state.dart)
  - [`test/app/support/m1_fakes.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/test/app/support/m1_fakes.dart)
  - [`test/app/m2_proxies_history_test.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/test/app/m2_proxies_history_test.dart)

---

## 2. 重点核对项

### 2.1 #12 仍需同步最新 #7（`9b352b7`）
- `git merge-base 9b352b7 10d3988` 为 `fd62249ad0154a2fca34c30ad81a41a67c5d699a`。
- `git rev-list --left-right --count 9b352b7...10d3988` 为 `3  2`：#12 尚未包含 #7 的最终同步提交 `9b352b7` 及其带入的 M3 提交（`038b7b6`、`2c5f12f`）。
- 合并预演无代码冲突；Claude 同步 `9b352b7` 后，需在新的同步 SHA 上复跑 `m2_proxies_history_test.dart`、`m2_engine_test.dart`、宿主双模式，并确认同一 SHA 的 5 项 CI 通过。

### 2.2 候选 B 失败回退后 A 的测速样本保留机制与验收点
- **实现机制**：
  - `DeployAttempt.isUnsettled`（[`lib/app/runtime_facts.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/lib/app/runtime_facts.dart)）复用现有 `DeployPhase`：`coreChanging`、`loaded`、`healthy`、`rollingBack` 返回 `true`；`prepared` 与所有终态（`committed`、`rolledBack`、`rollbackFailed`、`stopped`、`stopUnconfirmed`）返回 `false`。
  - `AppState.refreshGroups()`（[`lib/app/app_state.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/lib/app/app_state.dart)）在跨异步边界前后检查 `applier.lastAttempt?.isUnsettled` 及 `(api, serving, attemptSeq, servingLoadedAt)` 快照：
    - 候选已加载但未结算时，**暂停采纳 `/proxies` 历史**，不写入也不清空现有可信 `delays`；
    - 回退到 A 后，`ConfigApplier.restore()` 刷新 `servingLoadedAt`，`_pruneDelaysForServing()` 仍按 `A.rowId` + 节点身份 + 后端保留 A 的既有内存样本，同时拒绝早于 `servingLoadedAt` 的过期 `/proxies` 历史，仅接受回退后新测得的 `/proxies` 历史。
- **回归用例**：[`test/app/m2_proxies_history_test.dart`](https://github.com/seweratian/mimox/blob/10d3988500fdba444063a241c4cfc89793c9113f/test/app/m2_proxies_history_test.dart) 中 `B loaded -> refreshGroups -> B fails and rolls back to A` 覆盖完整链路：
  1. A 服务中实测 `A-node = 70 ms`；
  2. 切换 B 通过 `beforeEndpoint` 暂停在 `DeployPhase.loaded`（此时 `serving` 仍为 A），注入带新时间戳的候选 `/proxies` 历史 `999 ms` 并调用 `refreshGroups()`（修复前被覆盖为 `999 ms`；修复后保持 `70 ms`）；
  3. 放行 B 触发健康检查失败并回退至 A（`DeployPhase.rolledBack`），验证 `delays['A-node']` 仍为 `70 ms`；
  4. 调用 `reloadNodeIndex()` 触发 `_pruneDelaysForServing()`，验证 `delays['A-node']` 依然稳定保留 `70 ms`。

---

## 3. 验证命令与结果

### 3.1 PR #7（`9b352b7`，联合 M3 基线 `2c5f12f`）

| 验证项 | 命令 | 结果 |
| --- | --- | --- |
| Go `mixed-port` 全套（占端口/真实回退/外部代理拒认/认证切换/重载/构建选择/Android 语义） | `cd core && go test -count=1 -v -run TestMixedPort ./engine` | **7/7 PASS** |
| Real Xray 验收（8 协议 + 版本探针 + 拒绝出站定位） | `cd core && $env:XRAY_BIN="...\build\core\xray.exe"; go test -count=1 -run '^(TestPluginVersionProbeCodes\|TestPluginProbe\|TestRealXrayNamesTheRejectedOutbound\|TestXrayAcceptance)$' ./engine` | **PASS**（8/8 协议全通） |
| 静态分析 | `flutter analyze` | **No issues found** |
| 全量 Flutter 测试（宿主开关 OFF，含 [`test/app/m2_mixed_port_real_test.dart`](https://github.com/seweratian/mimox/blob/9b352b7faa53407278b288c6d2c8b4c529a78da9/test/app/m2_mixed_port_real_test.dart)） | `flutter test` | **+665 PASS**（0 跳过） |
| 应用层测试（宿主开关 ON） | `flutter test --dart-define=MIMOX_M3_HOST=true test/app` | **+324 ~1 PASS**（1 项按设计跳过：`Skip: the suite runs with the host on`） |
| Android 原生交叉测试与 APK 启动/重载（基于 `7e7d088`，`9b352b7` 未改 `core/`） | `GOOS=android GOARCH=amd64` 编译执行 `TestMixedPortUnsupportedAndAndroidSemantics` + `libmimox_core.so`（`x86_64`/`arm64-v8a`）+ `app-profile.apk` 于 Android 14（API 34 `emulator-5554`）实测连接与模式热重载 | **PASS**（`ErrMixedPortOwnerUnsupported`、`MixedPortOwnershipVerified() == false`、`tun0` + `127.0.0.1:7890` 启动及 `rule -> direct -> rule` 重载无端口归属错误） |
| GitHub Actions CI（`9b352b7`） | [PR #7 Checks](https://github.com/seweratian/mimox/pull/7) | **5/5 PASS**（`Android Kotlin Compile`、`Flutter Analyze & Test`、`Go Core (ubuntu-latest)`、`Go Core (windows-latest)`、`Real Xray acceptance (Linux)`） |

### 3.2 PR #12（`10d3988`，基于 `fd62249`）

| 验证项 | 命令 | 结果 |
| --- | --- | --- |
| `/proxies` 跨部署归属独立回归（含 B 加载未确认暂停与回退保 70 ms） | `flutter test test/app/m2_proxies_history_test.dart` | **6/6 PASS**（修复前 6/6 均复现失败） |
| 静态分析 | `flutter analyze` | **No issues found** |
| M2 / 回退 / 生命周期回归 | `flutter test test/app/m2_proxies_history_test.dart test/app/m2_engine_test.dart test/app/m1_rollback_live_selection_test.dart test/app/lifecycle_test.dart` | **+117 PASS**（0 跳过） |
| GitHub Actions CI（`10d3988`） | [PR #12 Checks](https://github.com/seweratian/mimox/pull/12) | **5/5 PASS** |

---

## 4. 已知限制与跳过项说明

1. **宿主开关 ON 模式下的 1 项跳过**：`flutter test --dart-define=MIMOX_M3_HOST=true test/app` 中跳过的 1 项为 [`test/app/m3_session_host_test.dart`](https://github.com/seweratian/mimox/blob/9b352b7faa53407278b288c6d2c8b4c529a78da9/test/app/m3_session_host_test.dart) 的“默认关闭”断言（`Skip: the suite runs with the host on`），属按设计跳过。
2. **不支持平台的 `mixed-port` 归属检查**：Android 与 macOS/其他平台不具备 `/proc/net/tcp` 或 IP Helper loopback 进程归属校验，#7 显式返回 `ErrMixedPortOwnerUnsupported` 且 `MixedPortOwnershipVerified()` 恒为 `false`，不会将未检查归属误报为已验证。
3. **Android 模拟器调试 APK 的既有基线问题（非 #7/#12 引入）**：`flutter build apk --debug` 在 Android 启动时会触发基线 [`lib/app/providers.dart`](https://github.com/seweratian/mimox/blob/9b352b7faa53407278b288c6d2c8b4c529a78da9/lib/app/providers.dart) 中 `settingsProvider` 监听 `appStateProvider` 导致的 Riverpod 3 `AppSettings was used after being disposed` 断言（仅 Debug 模式 `assert` 生效）；本次 Android APK 实测使用 `--profile` APK 完成，未在 #7 中越界修改 `providers.dart`。
4. **#12 尚未在本地跑 `MIMOX_M3_HOST=true` 与同步 `9b352b7` 后的整套联验**：本地仅在 `10d3988`（基于 `fd62249`）上跑了 `m2_proxies_history_test` + M2/回退/生命周期回归及 5/5 CI；同步 `9b352b7` 后的双模式全套由 Claude 在同一 SHA 上补齐。
5. **#12 时间戳过滤语义**：`ConfigApplier.servingLoadedAt` 在 `core.start`/`core.reload`/`restore` 发起前取本机 UTC 时间；在跟踪部署（`serving != null`）下，无 `time` 字段或 `time < servingLoadedAt` 的 `/proxies` 历史条目均被拒绝（已采纳但无本进程尝试记录的 `adopted core`，即 `serving == null && attemptSeq == 0` 仍兼容）。

---

## 5. 未推送改动与工作区状态

- **未推送提交**：**无**。`fix/m1-m2-technical-debt`（`9b352b7`）与 `fix/m2-proxies-history-attribution`（`10d3988`）均已推送至 `origin` 且与远端完全一致。
- **工作区脏改动**：**无**。检出分支为 `fix/m1-m2-technical-debt`（`9b352b7`），`git status -sb` 干净，无未提交修改或未跟踪源码文件。
- **本地 gitignored 构建产物（仅供复用或清理）**：`build/core/mimox-core.exe`、`build/core/xray.exe`、`android/app/src/main/jniLibs/{x86_64,arm64-v8a}/libmimox_core.so`、`build/app/outputs/flutter-apk/app-profile.apk`、`build/app/outputs/flutter-apk/app-debug.apk`。

---

## 6. Claude 接手顺序

1. **合入 / 推进 #7（`9b352b7`）**：
   - #7 已包含最终 M3 `2c5f12f` 且 5/5 CI 全绿，保持当前范围不再扩写；按主线/M3 集成节奏完成合入准备（转 Ready 并合入 `refactor/m3-win-01` 或按既定顺序合入）。
2. **同步 #12（`fix/m2-proxies-history-attribution`）到最新 #7（`9b352b7`）**：
   - 将 `9b352b7`（或 #7 合入后的目标基线）同步进 `fix/m2-proxies-history-attribution`（合并预演无冲突；若 #7 已合入 `refactor/m3-win-01`，顺手将 #12 的 PR base 改回 `refactor/m3-win-01`）。
3. **在同步后的 #12 新 SHA 上执行复验与 CI 确认**：
   - 复跑 `flutter test test/app/m2_proxies_history_test.dart test/app/m2_engine_test.dart`（确认候选 B 加载未结算期不覆盖 A 的 `70 ms`，且失败回退后及 `reloadNodeIndex()` 后仍保留 `70 ms`）；
   - 复跑宿主双模式（`flutter test test/app` 与 `flutter test --dart-define=MIMOX_M3_HOST=true test/app`）；
   - 推送并确认该同步 SHA 的 5 项 GitHub Actions CI 全绿后合入 #12。
