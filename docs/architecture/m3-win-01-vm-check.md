# M3-WIN-01 Windows 真机/VM 核对步骤

本文件是 [M3-WIN-01](implementation.md#m3-第一张任务卡m3-win-01) 的人工验证清单。开发机上的自动测试只用假内核，不改注册表；以下步骤由用户在 Windows 真机或 VM 上执行，结果决定是否启用 `session.host`。

## 准备

- 用本分支的构建，普通用户身份运行，不开 TUN、进程代理或服务模式。退出平时安装的 MimoX：两者共用数据目录和系统代理回执。
- 准备两份能区分的配置 A、B。另准备一个外部代理值（例如在 Windows 设置里手动填 `10.0.0.1:3128`，或一个 PAC 地址），用于检查外部修改是否保留。
- 系统代理只读回读命令（不写注册表）：

```powershell
Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' | Select-Object ProxyEnable, ProxyServer, ProxyOverride, AutoConfigURL
```

- 宿主日志：应用支持目录（`getApplicationSupportDirectory`，在 `%APPDATA%` 下，与 `mihomo` 数据同一目录）里的 `session\host.json`。其中只有配置编号、代次、实例号与资源状态，没有订阅地址或凭证。`session\host.lock` 是会话锁，开关关闭时也存在（旧路径同样持有它）。关闭开关后 `host.json` 保留：再打开时代次接着它增长。
- `receipts` 的状态：执行中的 `running` 只在内存里，盘上看到的是 `accepted`（已受理、未落定）和终态。判断“同时执行”看未落定（`accepted` 或 `running`）的条数。内部写入（恢复备份、系统代理开关、重载）占一个代次但不写回执，所以回执的代次可以有空号；落定较早的回执按保留时间清理。

## 步骤与期望

| # | 操作 | 期望（界面 + 回读 + 日志） |
| --- | --- | --- |
| 1 | 默认状态下连接、切换 A→B、断开 | 与上一版本相同；「高级设置 → 实验 → 单一会话宿主」为关；`session` 目录只有 `host.lock`，没有 `host.json` |
| 2 | 连接 A，打开开关 | 副标题显示宿主实例与代次；`host.json` 的 `handoffs` 末条 `from: legacy`、`deploymentId` 为 A 的部署、`observed.systemProxy: on`、`osProxyOwner: mimox`；回读与开关前一致 |
| 3 | 宿主模式下切换 A→B、B→A、断开、再连接 | 每步后回读与首页一致；`receipts` 的 `generation` 递增、每条 `after` 与回读一致；断开后系统代理回到准备时的值 |
| 4 | 连续快速点 A、B 多次 | 最终运行最后一次点击的配置；回读一致；没有重复或交叉的系统代理设置（`receipts` 逐条 succeeded/failed，未落定的不超过 1 条，代次逐条递增） |
| 5 | 连接后在 Windows 设置里改成外部代理值，然后断开 | 断开时首页提示被其他程序修改（提示随断开时的释放给出，改动当下不一定有提示）；断开后外部值保留（M1 规则）；回读为外部值。之后手动关掉外部代理 |
| 6 | 宿主模式下切换途中用任务管理器结束 MimoX，再启动 | 启动后 `host.json` 中那条请求为 `interrupted`、没有被再执行；`handoffs` 末条记录新实例，`unsettled: 1`（就是那条被打断的请求）；回读与首页一致（M1 回执处理残留系统代理）。`observed.systemProxy` 为 `unknown` 时，`systemProxyReason` 写明原因（回执未完成需要用户决定，或恢复没有确认），首页应给出同样的提示，带回这一条 |
| 7 | 连接状态下关闭开关 | `handoffs` 末条 `from: host:…`、`to: legacy`、`unsettled: 0`，`observed` 与回读一致；之后旧路径连接、切换、断开正常，回读一致 |
| 8 | 再打开开关、再关闭 | 新实例号；代次不回退、不归零（开关只记交接，不占代次；下一条命令接着增大） |
| 9 | （已取消，2026-12-04）另一个登录会话里的第二个窗口 | 不再手工核对：没有能开第二个登录会话的 Windows。同一会话里再启动只会唤出已有窗口（原生单实例按会话区分），代替不了。第二个窗口拿不到会话锁、拨动系统代理开关和退出都不改动连接，由 `m3_session_host_test.dart` 中“a second window on the same data directory gets AlreadyOwned and changes nothing”和第二窗口拨动开关、退出的用例覆盖 |
| 10 | （已取消）开关打开时的第 9 步 | 同第 9 步 |
| 11 | 宿主模式下连接，在连接尚未完成时从托盘点退出，再多点几次 | 窗口立即隐藏，托盘提示“正在退出”、菜单只剩不可点的“正在退出…”；正在进行的连接先完成（回执为 `succeeded`，不是 `interrupted`），然后释放并退出；进程退出后回读为准备时的值；`handoffs` 末条 `to: exit`，只有一条，`observed.systemProxy` 为 off 或 external |
| 12 | 宿主模式下连接 A，从本地备份恢复（备份中 A 为当前配置） | 恢复后没有运行配置；`host.json` 的 `catalogEpoch` 已变；回读与首页一致。恢复只占约 1 秒，期间恢复页盖住导航、托盘在溢出区要点三下，手工点不进这个窗口，所以“恢复期间托盘「连接/断开」被拒并提示”由 `m3_session_host_test.dart` review 2 第 3 组覆盖，不再手工核对。恢复期间点「退出」按第 11 步处理：恢复先完成，再退出 |
| 13 | 宿主模式下连接，关闭开关后立即从托盘点退出 | 进程退出后回读为准备时的值；`handoffs` 末条为 `to: legacy`（交回先完成，旧路径释放）或 `to: exit`（宿主释放），不会两者都没有 |

## 需要带回的结果

每步的回读输出、首页截图（「部分生效」面板如有）、步骤 2/6/7/11/12/13 后的 `host.json`。任何一步出现回读与界面不一致、断开后系统代理没有回到原值、或日志出现两条以上未落定的回执，都暂停启用并附上这些材料。
