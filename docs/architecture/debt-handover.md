# M1、M2 遗留债务交接

本文件记录 M3-WIN-01 第二轮整改时列出、但本轮按要求**不处理**的 M1、M2 遗留债务，供后续统一处理时接手。每项写明现象、相关代码、已知分析、建议的验收方式与约束。处理时按 [实施路线](implementation.md) 的范围分开提交、分开验证，不混入 PR #6。

记录日期 2026-12-03，代码基准 `4c77232`（`refactor/m3-win-01`）。下文行号以该提交为准。

## 处理原则（来自审计要求）

- 每项先写修复前失败的用例，再修复；跑宿主开关两种模式（`flutter test` 与 `flutter test --dart-define=MIMOX_M3_HOST=true test/app`）、`flutter analyze` 和 CI。
- 优先收口状态所有权和提交顺序；不做跨层重复校验、不吞错兜底、不引入通用框架。
- M1、M2 债务按窄范围分开提交，各自按所属切片的契约审查。

## M1 遗留

### M1-1　READY 失败后，旧进程等待退出确认期间界面短暂显示已停止

- **现象**　冷启动时内核没有输出 `READY`（输出 `ERROR …`、超时或提前退出），`DesktopCore.start` 进入清理并等待旧进程退出。等待期间 `AppState.runtimeFacts.core` 为 `off`、结果为 Idle，直到退出被确认或等待超时（超时后变为 unknown）。
- **相关代码**
  - `lib/core_bridge/desktop_core.dart` `start` 的 `catch`（约 151—164 行）：先 `_emit(CoreStatus(CoreState.error, …))`，再 `_end(p, graceful: false)` 等待退出。这时 `_proc` 仍在、`_ending` 为真、`_unconfirmed` 为假，`_endpoint` 已清空。
  - `exitUnconfirmed` 只在等待超时后为真（`_proc != null && _unconfirmed`），`isRunning` 要求 `_endpoint != null`。
  - `lib/app/app_state.dart` `runtimeFacts`（约 2012 行）：状态为 error 时落到 `_ => core.isRunning ? unknown : off`，于是显示 `off`。
  - `lib/app/config_applier.dart` `_startAndWait`（约 814 行）靠 `CoreState.error` 判断启动失败；`AppState._onStatus`（约 219 行）只从 error 状态取 `lastError`。
- **已知分析**　DesktopCore 已经持有同一进程的退出证据：`_proc` 在退出被看到前不释放，`_ending` 表示已要求结束、尚未看到退出。缺的只是在等待期间把这个状态报给界面。可选做法（按审计要求复用现有退出状态，不加应用层标志）：
  1. `catch` 中进程仍在时发出 `CoreStatus(CoreState.stopping, error: 原因)`，与 `stop()` 一致；`_startAndWait` 与 `_onStatus` 改为“非 running 且带错误即失败”，退出被看到后由已有的退出监听发出 idle。
  2. 或让 `exitUnconfirmed` 在 `_ending` 期间也为真，并在 `runtimeFacts` 中把等待期显示为 stopping、超时后显示 unknown。
  需要注意 `exitUnconfirmed` 的其他读者（`shutdown`、`restore`、`_stopAfterFailedStart`）的语义不变。
- **验收用例**（`test/app/m1_desktop_exit_test.dart`，用其中的 `_FakeProcess`；当前 `exitWait`、`killWait` 为 100 ms）
  - READY 失败、进程在终止等待期内迟到退出：等待期间 `runtimeFacts.core` 为 stopping 或 unknown、结果不是 Idle；退出后回到 off / Idle；`lastError` 仍含失败原因（例如 `bad config`）。
  - 停止重试：第一次等待超时（unknown），重试期间为 stopping，退出后 off / Idle。
  - 重新连接：等待确认期间点连接不启动新进程，确认后启动。
  - 现有 5 项用例保持通过。

## M2 遗留

### M2-1　自动换引擎的候选判断重复解码节点、重复计算能力

- **现象**　同一次候选判断中，同一节点被多次解码、能力被多次计算。
- **相关代码**　`lib/app/app_state.dart` `_autoEngine`（约 1535 行）及其调用者（约 1395、1409、1604、1879 行）；`lib/app/auto_engine.dart` `tryOnXray`（约 56 行）；`lib/domain/engine_capability.dart`、`engine_policy.dart`（`decideEngine`）。
- **要求**　收敛到同一次判断内复用的能力结果；保留等待异步操作后对当前部署（`ConfigApplier.serving` 的 `applied_configs` 行）和节点身份（`nodeConfigKey`）的重新核对（M2-ENG-01 第三、四轮整改）。单次编译中的重复节点生成已收拢，复用现有实现，不另建缓存层。
- **验收**　用计数的假解码或能力函数证明一次判断内每个节点只算一次；第三、四轮的时序用例（测速中切换、改 outbound、部署被拒恢复同一行）保持通过。

### M2-2　混合批次试用把首次试用的 mihomo 延迟显示在最终部署上

- **现象**　一批节点中部分在 Xray 试用、部分留在 mihomo 时，`delays` 可能显示首次试用时在 mihomo 上测得的值，而最终部署里该节点已换到另一后端或另一部署。
- **相关代码**　`lib/app/app_state.dart` 约 1571 行 `delays[name] = trial.onXray[name] ?? trial.onMihomo[name] ?? -1`；`lib/app/auto_engine.dart` `XrayTrial`（约 31 行）；索引加载时的延迟剪除 `_loadNodeIndex`（M2-ENG-01 第四轮 P2-02）。
- **要求**　延迟结果能对应实际测量的部署（部署行与后端）；后续部署改变该节点的后端或归属时，丢弃过期样本或重新测量。
- **验收**　混合批次中节点 X 先在 mihomo 测得、随后部署改为 Xray：最终界面不显示 mihomo 的旧值；同一部署、同一后端的值保留。

### M2-3　XrayPorts 的端口与凭据按进程生命周期保留

- **现象**　`XrayPorts` 以节点 ID 保存端口与 SOCKS 凭据，进程存续期间不按部署保存、恢复和释放；只在插件出现变化或恢复备份时整体 `reset`。
- **相关代码**　`lib/app/xray_ports.dart`（`XrayPorts._byNode`）；`lib/app/config_applier.dart` 约 328 行 `if (gen.xrayPlugin != null) xrayPorts.reset()`；`lib/app/app_state.dart` 恢复备份时 `applier.xrayPorts.reset()`（约 2491 行）。
- **要求**　评估并实现按部署保存、恢复和释放；覆盖失败切换（新部署被拒、旧部署恢复）、恢复旧部署、删除节点后重新添加；仍在服务的部署不能失去绑定。改动留在现有部署与端口管理边界内（`ConfigApplier`、`XrayPorts`），不另建分配服务。
- **验收**　新部署被拒并恢复旧部署后，旧部署的入站端口与账号不变、SOCKS5 认证通过；删除节点再添加得到新绑定，旧绑定不被复用到别的节点。

### M2-4　mihomo mixed-port 健康检查不能确认监听者属于当前部署

- **现象**　`ConfigApplier._healthy`（约 846 行）在桌面端只做 `Socket.connect(127.0.0.1, mixedPort)`；端口被其他进程占用时也会判为健康。
- **相关代码**　`lib/app/config_applier.dart` 约 275、286、307、663、846—860 行。
- **要求**　健康检查能确认监听者属于当前部署（例如经当前控制器确认端口、或通过该端口做一次只有当前部署能应答的请求）；覆盖端口被其他进程占用的场景，此时报端口被占用而不是成功。
- **验收**　测试先用另一个监听者占住 mixed-port，再部署：结果为失败并指出端口被占用；正常部署仍通过。

### M2-5　Xray 插件版本握手（单列任务）

- **现状**　插件可用性只经 `xrayPluginProbe` 判断是否存在、能否加载，没有版本协商。
- **要求**　明确如何识别：版本匹配、版本不兼容、无法识别版本，三种结果各自的界面提示与部署行为；覆盖现有插件（不提供版本信息的已发布插件）的兼容路径。
- **相关代码**　`core/xrayplug`、`core/engine`（`TestPluginProbe`）、`lib/app/config_applier.dart` 中的插件探测调用；插件构建见 `plugins/xray`（固定 xray-core v1.260327.0）。
- **验收**　Go 侧对三种结果各有用例；Dart 侧对不兼容与无法识别各有提示用例；现有插件走兼容路径不回归；CI 的 Real Xray acceptance 作业保持通过。

### 保留在其他里程碑的项

- **订阅刷新的条件写入**（防止旧结果覆盖新结果）由 M5 处理，不在本批。
- **mihomo 上游竞态**　保留已记录的受限 `-race` 覆盖（M2-ENG-01 第二轮整改），作为依赖升级后的复验项。

## M3 第二轮整改中发现的既有测试波动

两处问题在 M3 之前就存在，与会话宿主的修复无关，本轮未改。在宿主模式下跑全量测试时较易出现（12 次中各 1 次）。

1. **`_stopLiveStreams` 不等待取消**　`lib/app/app_state.dart` 约 1047 行 `_trafficSub?.cancel()`、`_logSub?.cancel()` 不等待也不处理返回值；日志流 `MihomoApi.logs`（`lib/core_bridge/mihomo_api.dart` 约 212 行，`async*` 中 `await for`）在测试服务被强制关闭时，取消返回 `HttpException: Connection closed while receiving data`，成为未处理的错误，落到 `lifecycle_test` 的「lightweight background mode …」用例。
2. **`lifecycle_test` 固定 120 ms 等待接管**　「background sleep pauses UI streams …」用 `Future.delayed(120 ms)` 等待接管完成；宿主模式下接管经过宿主循环并多一次日志写入，负载高时超过 120 ms，`state.api` 仍为空。应改为等待接管完成的条件，而不是延长等待。

## M3-WIN-01 剩余的 Windows 真机/VM 验证

代码通过独立复审后，由用户按 [M3-WIN-01 核对步骤](m3-win-01-vm-check.md) 执行，结果决定是否启用宿主：

- 真实注册表回读与界面一致（第 1—8 步）；
- 跨登录会话的第二个窗口不改动第一个窗口的系统代理（第 9、10 步）；
- 连接途中退出、恢复期间的点击、关闭开关后立即退出（第 11—13 步）；
- 交回旧路径后的回退（第 7、8 步）。
