# M6c — 进程代理引擎：Windows Packet Filter

> 0.6.8：用户实测可用，成为进程代理唯一的引擎；WinDivert 引擎已移除（SPEC #45）。
> 驱动由 MimoX 从官方发布页下载并打开厂商安装程序（见 `TunService.downloadAndInstallNdis`）。

SPEC §6.5.1、决策 #44。2026-11-28。

## 为什么

TUN（默认引擎）要建虚拟网卡和路由，没选中的程序也会经过 TUN，然后直连。
Windows Packet Filter（WinpkFilter，ProxiFyre 用的 NDIS 过滤驱动）不建虚拟网卡：
只有选中程序的新连接被接管，其他程序照常直连。驱动由厂商签名，不用我们自己签。

## 授权与分发

- 驱动免费授权的适用范围是个人研究、学生、教学和非营利评估，**不含再分发权**；
  随软件分发要买开发者授权（3000 美元起）。所以 MimoX **不打包驱动**，由用户从官方发布页
  <https://github.com/wiresock/ndisapi/releases> 自行安装。这是 ProxiFyre 的做法。
- 用户态库 `github.com/wiresock/ndisapi-go` 是 MIT 协议，直接作为 Go 依赖。
- 正式推荐给其他用户之前，最好写信向 NT Kernel 确认：免费的 GPL-3.0 软件这样引导用户安装，是否允许。

## 做了什么

| 部分 | 位置 |
|------|------|
| 与驱动无关的部分（NAT、监听、socks5 转交）从 WinDivert 引擎里抽出 | `core/proxifier/relay_windows.go` |
| WinDivert 引擎改为复用它 | `core/proxifier/engine_windows.go` |
| NDIS 引擎：每个以太网 / Wi-Fi 网卡的发出路径设为 tunnel，读包、判断、放行 / 反射 / 丢弃 | `core/proxifier/ndis_windows.go` |
| 没有 socket 事件时的判断（`Redirector.TableFirst`） | `core/proxifier/redirect.go` |
| 服务协议 4：`proxify` 请求带 `engine`（`windivert` / `ndis`），`status` 回 `ndis`（驱动是否可用） | `core/svc`、`cmd/mimox-svc` |
| 设置 → 进程代理与 TUN → 服务 → 进程代理引擎（三选一） | `lib/ui/tun_page.dart`、`lib/ui/takeover.dart` |

### 数据路径

```
每个 802.3 网卡：MSTCP_FLAG_SENT_TUNNEL（只拦发出的包；收到的包不经过我们）
发出的帧 → 去掉以太网头，按 IP 长度截断（去掉短帧的填充）→ Redirector
  ├ 来自我们监听的回包                  → NAT → 改写 → 交换 MAC → 作为收到的包交给协议栈
  ├ 已在 NAT 里的流                     → 反射给监听（同上）
  ├ TCP 非 SYN                          → 放行（已建立的连接，不查表）
  ├ UDP 已判定过的五元组                → 按缓存放行 / 丢弃（闲置 2 分钟后忘掉）
  ├ 新流：查系统连接表（GetExtendedTcpTable / UdpTable）
  │   ├ 查不到                          → 扣住，每 3 ms 重试，50 ms 后放行（计为 misses）
  │   ├ 规则：core / listener           → 分配 NAT 端口，反射给监听 → socks5 交给用户内核
  │   ├ 规则：direct / 没有规则         → 放行
  │   └ 规则：reject                    → 丢弃
  └ 非 IPv4 / IPv6 的 TCP / UDP、分片、IP 长度超过帧（分段卸载） → 原样放行
```

停止时先关监听，再等循环退出，最后把网卡模式恢复为 0 并关闭驱动句柄。
服务异常退出时句柄关闭，驱动会自行恢复，等于直连。

## 在这台电脑上验证过的（没加载驱动）

- `go test ./proxifier`：帧解析（v4 / v6、短帧填充不进校验和、非 IP、IP 长度超出帧）、交换 MAC、
  查表判断（TCP 只在 SYN 时查、扣住后放行、UDP 一次查表后走缓存、reject 一直丢、游戏的 UDP 反射、缓存过期）。
  WinDivert 引擎原有的测试都还通过。
- `go test ./svc`：引擎切换会重启进程代理、未知引擎被拒绝、`status` 报告驱动是否可用、协议版本 4。
- `flutter analyze`、`flutter test`。

**没有验证：** 任何加载了驱动的运行，也就是全部真实效果。

## 实测步骤（需要你来测）

1. 从 <https://github.com/wiresock/ndisapi/releases> 安装 Windows Packet Filter（x64 MSI），按提示重启。
2. MimoX 0.6.7：设置 → 进程代理与 TUN → 服务 → **更新服务**（协议 4）。
3. 进程代理引擎选 **Windows Packet Filter**，添加一个程序（例如浏览器之外的一个测速工具或游戏），打开「进程代理」并连接。
4. 看「进程代理计数」：
   - `adapters`：大于 0；
   - `owner_by_table`：增长；
   - `reflected_tcp` / `reflected_udp`：选中程序有流量时增长；
   - `misses`：应该很少，多的话说明查表赶不上，需要把扣住时间加长。
5. 对比：
   - 选中程序的出口 IP 是节点的 IP；
   - 其他程序是你自己的 IP；
   - 游戏延迟和下载速度与 TUN 引擎比较；
   - CPU 占用（其他程序的发出包也要过一遍服务）。
6. 换 Wi-Fi、睡眠唤醒后再试：0.7.6 起新出现的网卡会自动接管（计数里的 adapters 会变化）。

## 已知限制

- 驱动只能按地址和端口过滤，所以其他程序的发出包也要送到服务里判断一遍，不是零开销。
  这和 WFP callout 不同，开销大概率接近 TUN 引擎，需要实测。
- 每次读、写都是一次 IOCTL（还没用批量读写）；测下来瓶颈在这里的话，再改成 `ReadPackets` 批量读。
- ~~只在启动时枚举网卡~~：0.7.6 起监听网卡变化（驱动通知，另每 5 秒复查），新网卡自动接管。
- 以太网头之外的封装（802.1Q 标签帧）原样放行。
- IP 长度超过帧的包（分段卸载 LSO 的超长包）原样放行。驱动的缓冲区是 1514 字节，正常情况下不该出现；
  万一出现在被接管的连接里，这个连接会断。实测时选中程序大流量下载断流，先看这一条。
