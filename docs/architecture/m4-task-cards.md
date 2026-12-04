# M4 平台接管任务卡

本文按[实施路线](implementation.md) M4 一行与[运行时契约](runtime-contract.md) §1、§4 的「Windows 特权接管」「Android VPN、JNI 与 UI 附着」，把 M4 拆成按平台独立放量的小切片。每张卡写明所有者、原生授权与撤销、失败回读和回退条件。验收证据按[审计规范](https://github.com/seweratian/mimox/blob/bcd5bea/docs/architecture/audit-standard.md)（PR #8）提交。

## 基线与依赖

- **基线**　`refactor/m3-win-01`。M4 分支 `refactor/m4-win-01` 从 `ce8d6d9`（M3 第四轮整改）开出，之后 M3 的每轮整改以合并方式同步，目前同步到 `7a67b7c`（第六轮及 #11）。
- **对 M3 的依赖**　Windows 各卡依赖 M3 的 `SessionLock`、`SessionHost` 串行循环、回读与交接记录。宿主默认关闭，M4-WIN 各卡在宿主关闭时不改变行为。M4-WIN-02 起的写入切片要等 M3 完成 Windows 真机/VM 验收（R1—R4）后才能放量。Android 各卡不依赖 M3 的 Windows 代码。它们依赖 M3 定下的协议语义：回执、实例号、世代、`Inspect`／`Watch`。
- **不变的边界**　不改数据库 schema，不改资料世代（M5），不移除旧入口（M6），不改 mihomo 与 Xray 版本。每张卡默认关闭或只读，关闭时行为与基线一致。

## 共同规则

- 一个资源只有一个写入者。表中「所有者」是唯一能改这个资源的执行者，其他入口只能提交请求或只读回读。
- 「失败回读」是指主动作失败、补偿失败或回读失败后，用来判断资源实际状态的观测点。观测不到时报告未知，不能用默认值替代。
- 「回退」分两层：运行时回退由开关或协议降级完成；代码回退靠撤销该切片的提交，数据格式要保持旧版本可读。

## Windows 特权接管

现状：`TunService`（`lib/core_bridge/tun_service.dart`）每次经 `mimox-core svc <json>` 调用 `mimox-svc`。服务协议 v5（`core/svc/server.go`）有 `status`、`start`、`rules`、`stop`、`proxify`、`proxify_stop`、`conns` 这几个命令。服务只认命令内容，不认调用者，`stop` 会停掉任何人的捕获。`AppState._syncTun`／`_stopTun` 在 `_apply`、断开和退出时调用它；宿主开启时，这些写入跟着所在命令进入宿主循环。安装、卸载服务经 `_elevated` 走 UAC。

| 卡 | 范围 | 所有者 | 原生授权与撤销 | 失败回读 | 回退条件 | 验收 |
| --- | --- | --- | --- | --- | --- | --- |
| **M4-WIN-01** 捕获回读（只读，默认关闭） | 宿主回读时用 `TunService.captureState` 读一次服务状态，得到捕获状态（off／tun／proxify／unknown），写进回执、`inspect` 和交接记录（`HostObservation.capture`）。v5 不能证明部署归属，本卡只记录状态，不记录归属。**观测与停止资格分开**：回读不写 `AppState.tunStatus`；应用能否停止捕获仍只看自己的写入结果，所以已有的捕获可以被记录，但开启宿主后退出不会因此多发停止命令。本卡不用捕获状态拦截交回（`verified` 不变） | 写入者不变：捕获仍由 `_syncTun`／`_stopTun` 所在的执行者写（旧路径或宿主）。本卡只加读 | 不涉及授权：`status` 不需要提权 | 一个时间预算（默认 5 秒）覆盖启动 `mimox-core svc`、等它退出、读取输出和回收：到预算的五分之四还没结束就结束进程，剩余时间用来回收；启动本身超时的进程在迟到时结束并回收。解码边界是 `TunService.decodeCapture`，按退出码和最后一行回复，给出状态和证据（`CaptureRead`，记为 `HostObservation.captureEvidence`）。状态回复里 `running` 必须是布尔；`proxify` 可以省略（服务在 false 时省略，旧服务不发），按 false 读，发了就必须是布尔，否则为 unknown。只有两种情况记为 off：状态回复确认没有捕获，或者 `mimox-core` 报告服务管道不存在（`absent`，只在 `ERROR_FILE_NOT_FOUND` 时给出）。超时、拒绝访问、无法启动、旧版 `mimox-core`、无效或非状态回复一律记为 unknown，证据写明原因，不重试，也不沿用上一次的值 | 只在宿主回读时调用，宿主默认关闭，所以默认不调用；没有服务的平台记为 null。日志里的新字段只在有值时写入，旧版本读取时忽略。`absent` 是可选字段，旧 Dart 不读它，退出码 3 的含义不变。撤销提交即可，不需要迁移 | `test/core_bridge/tun_service_capture_test.dart`（33 项：12 种回复的解码与证据、证据截断；与 `core/svc/reply_test.go` 共用 `core/svc/testdata/status_replies.json` 的 13 种服务原始回复，经管道原样传到 Dart 后缺 `running`、`running` 或 `proxify` 类型不对（含显式 null）均为 unknown，省略 `proxify` 仍按 false；预算内回答、无法启动、启动超时后迟到进程被结束并回收、启动和退出各自没超时但合起来超时、不退出、退出后输出仍未关闭、结束不了时有界返回）；`test/app/m4_win_capture_test.dart`（10 项，含证据随交接记录落盘、已有捕获被记录但退出不发停止） |
| **M4-WIN-02** 捕获写入归宿主 | 宿主拥有会话时，TUN 和进程代理的启动、停止、换规则都作为宿主内部写入，有回执，写后回读。TUN 与进程代理互斥，切换时先停旧捕获再启新捕获，回执记录中间的捕获间隙 | 宿主（开启时）或旧路径（关闭时），按 M3 的方式在轮到执行时判定。服务是资源持有者，不做决策 | 不新增授权。服务缺失或驱动缺失时返回 Degraded，本机代理继续可用（R2） | 每次写入后调用 `status`。写入失败要把主错误、补偿错误和最终回读一起记进回执。交回宿主时如果捕获状态未知，就不交回 | 关闭开关就交回旧路径，交回前排空捕获写入并回读。撤销提交后，日志里的捕获回执由旧版本忽略 | 互斥切换、启动失败后的补偿、停止失败（`FakeTun.stopFails`）、退出时释放，所有 OS 修改都按 zone 归属到写入者；真机：TUN／进程代理切换、驱动缺失 |
| **M4-WIN-03** 服务 v6 会话租约 | 服务协议加入握手（版本、能力）、调用者身份（命名管道客户端的用户 SID 与会话 ID）和会话租约。`start`／`proxify` 返回租约；`stop`、换规则、释放都必须带该租约。v5 服务走兼容适配器：只公开能证实的状态，崩溃后状态标为未知 | 服务按租约裁决捕获所有权。用户态宿主只能操作自己的租约 | 安装、升级、卸载服务经 UAC（沿用 `_elevated`）。管道 ACL 只允许已登录的交互用户访问。卸载服务即撤销：宿主回读得到 `notInstalled`，降为 Degraded | 租约不匹配、过期或所有者未知时，命令被拒绝，并返回当前所有者摘要（脱敏）。宿主根据它显示冲突，不抢占 | 握手失败时降到 v5 兼容路径（只读加原流程）。新服务对 v5 客户端保持原有命令，直到 M6 的兼容窗口结束 | R4（旧服务握手）、R7（两登录会话竞争、服务重启、资源占用）；Go 侧对租约、SID 和过期各有用例；VM：两个用户会话 |
| **M4-WIN-04** 失联与崩溃后的归属 | 看门狗原来只看 TCP 可达，改为由服务与原用户宿主之间做绑定身份的存活应答。宿主崩溃或端口被复用后，服务把捕获标为孤儿；新宿主取得会话锁后，凭租约接手或释放 | 服务（孤儿判定）与新宿主（接手） | 不新增授权 | 存活应答失败只说明「无法确认」，不能当作「宿主已死」。孤儿捕获的释放需要宿主持有会话锁，并带有原租约或用户确认 | 关掉存活应答，退回 v5 看门狗行为 | VM：杀掉宿主进程、端口复用、父进程 EOF（契约 §5.3） |

最小切片是 **M4-WIN-01**：只读、默认关闭，不改服务，也不改任何写入顺序。

**留给 M4-WIN-02 的问题**　旧路径的 `TunService._call`（启动、停止、换规则）仍然没有时限，服务卡住时 `_syncTun` 会一直等。M4-WIN-02 把这些写入交给宿主时，再按写入的语义定时限与结果。

**M4-WIN-02 的第一个切片（`refactor/m4-win-02`，默认关闭）**　开关 `session.hostCapture`（「高级设置 → 实验 → 捕获写入归宿主（M4）」），只在宿主拥有会话时生效；关闭或没有宿主时，捕获写入与基线完全相同。复用 M3 的宿主队列与回执，不新增命令，也不新增写入者：
- **记录**　`AppState._captureWrite` 包住每一次 `start`／`proxify`／`stop`／`proxify_stop`，在所在宿主写入的回执里追加一条 `captureWrites`：服务的命令名、原因（`apply`、`retry`、`compensate`、`switch`、`release`）、时刻、抛出的错误或服务回复里的错误，以及写后立即 `captureState` 读到的状态与证据；同一宿主写入里先停后启时，启动那条带 `gapMs`（中间没有捕获的时长）。命令的写入记进命令的回执；内部写入（规则或配置改动后的重载、恢复备份、切换捕获方式）原本没有回执，写了捕获时补一张已落定的回执（`command: internal:<label>`），在写入结束、回读之后写入，不先受理，所以中途崩溃时由下次回读判断捕获状态。
- **单一写入者**　设置里切换 TUN／进程代理（`setDesktopCapture`）原来在队列外先停旧捕获，再排队重载；开启后整个切换（先停旧、再启新）是一次宿主内部写入。
- **时限**　宿主的捕获写入带 `captureWriteBudget`（默认 20 秒）：`TunService` 到时结束 `mimox-core svc` 进程并抛出 `TimeoutException`，捕获记为未知，由回读决定实际状态。旧路径不带时限，与基线相同。
- **交回**　`SessionHost.recordCapture` 打开时，交回前的回读里捕获为 `unknown` 就不交回，宿主继续管理会话。退出不受影响（退出不交回旧路径）。
- **未覆盖**　内核意外退出时的紧急释放（`emergency`）与退出时的释放不在回执里，只由交接记录 `exit` 的回读体现；Windows 真机/VM 上的 TUN 与进程代理切换、驱动缺失还要核对。

## Android 前后台入口

现状：`:core` 进程里的 `CoreVpnService`（`onStartCommand`、`start`、`startCore`、`stop`、`onRevoke`、`onDestroy`）持有 VPN、前台通知、MediaSession 与网络回调。它经 Messenger（`handleRequest`、`pushState`）与 UI 通信。`CoreTileService`、`NodeTileService`、`BootReceiver`、通知和 MediaSession 都能在没有 Flutter UI 时启停或换点。FD 由 Kotlin 建立后交给 JNI（`NativeCore`）。Dart 侧入口是 `lib/core_bridge/android_core.dart`。

| 卡 | 范围 | 所有者 | 原生授权与撤销 | 失败回读 | 回退条件 | 验收 |
| --- | --- | --- | --- | --- | --- | --- |
| **M4-AND-01** 会话事实投影（只读，默认关闭） | `:core` 服务的状态推送加入实例号（服务进程启动 ID）、世代（每次 start／stop 递增）、授权状态（已授予／被撤销／未知）与当前内核身份。UI 端只用 `Inspect`／`Watch` 读取，界面重建时重新读，不改服务状态 | 写入者不变：`CoreVpnService` 仍是 VPN 唯一写入者。本卡只扩展推送字段 | 不改授权流程，只记录 `VpnService.prepare` 的结果与 `onRevoke` 事件 | Messenger 断开或推送缺字段时，UI 显示未知，不沿用旧值。重新绑定后以新实例号的快照为准 | 开关关闭时，UI 忽略新字段（旧 UI 本来就忽略未知键）。撤销提交即可 | Kotlin 单测：实例号与世代的递增；Dart：缺字段显示未知、换实例后丢弃旧推送 |
| **M4-AND-02** 授权撤销与迟到结果 | `onRevoke` 的优先级最高：撤销后，迟到的启动结果、JNI 回调和 reload 都按实例号与世代丢弃，不因「回滚」重启被撤销的 VPN（契约 §3） | `CoreVpnService` | 授权由系统 VPN 对话框授予，系统设置或其他 VPN 应用可以撤销。撤销后，下一次启动必须重新经 `prepare` 取得授权 | 撤销后回读三项：VPN 接口已关、前台服务已停、内核已停。三项任一无法确认就报告未知 | 关闭开关后恢复现有处理顺序 | R6（系统撤权后迟到的启动响应）；契约 §5.4（启动期间撤权）；真机 |
| **M4-AND-03** FD「调用即移交」 | 约定 PFD 的所有权：在 detach 成功之前由 Kotlin 持有；进入约定的 native 调用后，由适配器在所有成功和失败路径上恰好关闭一次，或者转交内核；调用没有进入 native 时仍由 Kotlin 关闭。Kotlin、JNI、Go 与测试同步修改，新旧 ABI 不混用 | 移交前是 Kotlin，移交后是 Go 适配器 | 不改授权 | 每个 FD 记录关闭者。同一个数值被不同 FD 复用时，靠打开序号区分 | ABI 版本号不匹配就拒绝启动，回到旧 ABI 的构建 | 契约 §5.4：建立失败、JNI 未进入、native 接手后失败，每个 FD 恰有一个关闭者 |
| **M4-AND-04** 无界面入口 | 磁贴、通知、MediaSession、卡片换点与开机启动，只能执行已批准且同世代的计划操作。卡片换点只切选择，不重载整个会话。UI 被杀后再附着只做 `Inspect`／`Watch` | `CoreVpnService`（执行），资料由普通进程提供的同世代计划 | 开机启动依赖 `BootReceiver` 与「始终开启 VPN」的系统设置，撤销后不自启 | 世代不符时拒绝执行，并在通知里说明原因；执行后回读选择 | 关闭开关后恢复现有入口行为 | R6（UI 退出后卡片选点、页面重新附着，不多一次 reload）；契约 §5.4、§5.5 |
| **M4-AND-05** 网络变化与重建预检 | 网络变化按网络身份合并。VPN 拓扑与权限预检先于 Xray 的可变动作；需要重建 VPN 时先报告 | `CoreVpnService`（网卡）与内核（Xray） | 不改授权 | 预检失败时不做任何可变动作，报告需要重建或权限缺失 | 关闭开关后恢复现有顺序 | R5；契约 §5.4（网络切换） |

最小切片是 **M4-AND-01**：只读，默认关闭，不改授权与 FD。

## 放量顺序

1. M4-WIN-01 与 M4-AND-01 可以并行开发、各自合入，两者都默认关闭。
2. M4-WIN-02 等 M3 的 Windows 真机/VM 验收；M4-WIN-03 要有服务端 Go 改动和 VM 两用户会话证据。
3. M4-AND-02 到 M4-AND-05 都需要 Android 真机或模拟器证据，按卡逐一放量。
4. 每个平台独立撤回：Windows 关宿主开关或捕获开关，Android 关对应开关。归还捕获资源，原生授权保持原样。
