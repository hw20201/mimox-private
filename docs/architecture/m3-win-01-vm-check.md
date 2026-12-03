# M3-WIN-01 Windows 真机/VM 核对步骤

本文件是 [M3-WIN-01](implementation.md#m3-第一张任务卡m3-win-01) 的人工验证清单。开发机上的自动测试只用假内核，不改注册表；以下步骤由用户在 Windows 真机或 VM 上执行，结果决定是否启用 `session.host`。

## 准备

- 用本分支的构建，普通用户身份运行，不开 TUN、进程代理或服务模式。
- 准备两份能区分的配置 A、B。另准备一个外部代理值（例如在 Windows 设置里手动填 `10.0.0.1:3128`，或一个 PAC 地址），用于检查外部修改是否保留。
- 系统代理只读回读命令（不写注册表）：

```powershell
Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' | Select-Object ProxyEnable, ProxyServer, ProxyOverride, AutoConfigURL
```

- 宿主日志：应用支持目录（`getApplicationSupportDirectory`，在 `%APPDATA%` 下，与 `mihomo` 数据同一目录）里的 `session\host.json`。其中只有配置编号、代次、实例号与资源状态，没有订阅地址或凭证。`session\host.lock` 是会话锁，开关关闭时也存在（旧路径同样持有它）。

## 步骤与期望

| # | 操作 | 期望（界面 + 回读 + 日志） |
| --- | --- | --- |
| 1 | 默认状态下连接、切换 A→B、断开 | 与上一版本相同；「高级设置 → 实验 → 单一会话宿主」为关；`session` 目录只有 `host.lock`，没有 `host.json` |
| 2 | 连接 A，打开开关 | 副标题显示宿主实例与代次；`host.json` 的 `handoffs` 末条 `from: legacy`、`deploymentId` 为 A 的部署、`observed.systemProxy: on`、`osProxyOwner: mimox`；回读与开关前一致 |
| 3 | 宿主模式下切换 A→B、B→A、断开、再连接 | 每步后回读与首页一致；`receipts` 的 `generation` 递增、每条 `after` 与回读一致；断开后系统代理回到准备时的值 |
| 4 | 连续快速点 A、B 多次 | 最终运行最后一次点击的配置；回读一致；没有重复或交叉的系统代理设置（`receipts` 逐条 succeeded/failed，没有两条同时 running） |
| 5 | 连接后在 Windows 设置里改成外部代理值，然后断开 | 首页显示被其他程序修改；断开后外部值保留（M1 规则）；回读为外部值 |
| 6 | 宿主模式下切换途中用任务管理器结束 MimoX，再启动 | 启动后 `host.json` 中那条请求为 `interrupted`、没有被再执行；`handoffs` 末条记录新实例；回读与首页一致（M1 回执处理残留系统代理） |
| 7 | 连接状态下关闭开关 | `handoffs` 末条 `from: host:…`、`to: legacy`、`unsettled: 0`，`observed` 与回读一致；之后旧路径连接、切换、断开正常，回读一致 |
| 8 | 再打开开关、再关闭 | 新实例号；代次继续增大，不回退 |
| 9 | 开关关闭、已连接时，同一用户的另一个登录会话（或快速用户切换）再启动 MimoX；在第二个窗口拨动系统代理开关、点退出 | 第二个窗口提示另一个窗口正在管理连接；三步之后回读都不变，第一个窗口的首页不变；第一个窗口随后断开，系统代理回到准备时的值 |
| 10 | 开关打开时重复第 9 步 | 同第 9 步；`host.json` 没有第二个实例的记录 |
| 11 | 宿主模式下连接，在连接尚未完成时从托盘点退出 | 进程退出后回读为准备时的值；`handoffs` 末条 `to: exit`，`observed.systemProxy` 为 off 或 external |
| 12 | 宿主模式下连接 A，从本地备份恢复（备份中 A 为当前配置）；恢复进行中点 B | 点 B 时提示正在恢复资料；恢复后不运行 B；`host.json` 的 `catalogEpoch` 已变；回读与首页一致 |
| 13 | 宿主模式下连接，关闭开关后立即从托盘点退出 | 进程退出后回读为准备时的值；`handoffs` 末条为 `to: legacy`（交回先完成，旧路径释放）或 `to: exit`（宿主释放），不会两者都没有 |

## 需要带回的结果

每步的回读输出、首页截图（「部分生效」面板如有）、步骤 2/6/7/11/12/13 后的 `host.json`。任何一步出现回读与界面不一致、断开后系统代理没有回到原值、或日志出现两条同时 running，都暂停启用并附上这些材料。
