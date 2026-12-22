# MimoX 产品规格与历史决策

> **当前分支说明（2026-12-22，Acra 2.0.0+132）**：这是 `hw20201/mimox-private` 上的 MimoX fork。Android 发布路径使用 Rust Concord，包名为 `io.github.hw20201.acra`，作为与原 MimoX 分离的安装，不会自动迁移旧应用私有数据；用户仍可通过明确的备份恢复操作导入旧 MimoX 归档。Windows 保留 Go mihomo / Xray 路径；界面固定为地球模式，主导航为「地球／配置／设置」。远程订阅仅提供节点与节点源，规则借用仅限完整本地 YAML；应用侧内置融合分流已通过 [Dart 规则模板](../lib/domain/rule_template.dart) 接入；独立 Rust QuickJS / Dart FFI 脚本桥也已实现，但 Android 的配置生效入口目前仍在调用桥之前拒绝 JS 覆写，当前 APK 工作流不构建脚本库。下文旧条目中的双内核、界面模式、脚本引擎、构建／签名与未来架构描述，不可直接当作当前分支已启用能力。实现状态与实际验收结果须分别核对。
>
> 规格正文版本：v0.3.5 草案（2026-11-26）
> 总体分层图见 [ARCHITECTURE.md](ARCHITECTURE.md)。
> 标记说明：
> - 「⚠ 待核实」：实现前先读上游源码或文档确认；
> - 「❓ 待决策」：需要你拍板；
> - 「✅ 验收」：可验证的要求，必须有对应的测试或真机检查。

## 修订记录

**2026-12-22（Acra 分支决定）**：品牌改为 Acra；Android `applicationId` 更换为 `io.github.hw20201.acra`，采用分离安装且不自动迁移原 MimoX 私有数据。新备份标识为 Acra，同时接受用户手动选择导入的历史 MimoX 归档；私有 fork 的 slug 仍为 `hw20201/mimox-private`，不创建公开 Release。

**2026-12-05 生效约定**：§3.8 的地图出口决定覆盖下表中旧的订阅规则保留、规则借用及 DNS 优先级约定；远程订阅只提供节点，规则借用仅限完整本地 YAML。

**v0.3**（采纳 Astra 审查意见，并写入你的决策）

| # | 变更 | 涉及章节 |
|---|---|---|
| 1 | 「订阅和自建节点一起用」升为 P0：自建节点进入**节点库**，「加入当前策略组」是首版功能 | §1、§2.3、§3.4 |
| 2 | 节点身份重做：内部引用一律用数据库永久 ID；订阅更新按多级指纹匹配，有歧义时不转移用户数据。废弃 `originKey#n` | §3.3、§3.5 |
| 3 | 策略组的当前选择由 App 自己按节点 ID 保存并恢复，不依赖名称 | §3.6 |
| 4 | 配置生效改为事务：候选 → 检查 → 应用 → 成功后才提交；失败回滚到「最近成功版本」。空策略组不再补 DIRECT，而是报错 | §3.9 |
| 5 | Android 分应用：白名单和黑名单分别构建（两种 API 不能在同一个 Builder 混用）；名单变化后重建 TUN；补充真机验收项 | §6.1 |
| 6 | 控制端点安全：订阅和覆写里的所有监听入口一律剥离，再按设置重新生成；桌面默认用回环 TCP + secret | §3.9 ⑥、§6.2 |
| 7 | 多内核：节点记录来源原文和各引擎专属配置，单独标注能力（能导入、能编辑、能运行、能导出）；删除「加 sing-box 不用改模型和 UI」的承诺 | §3.2、§3.10 |
| 8 | 只有 `proxy-providers` 的订阅单独设计 | §3.7 |
| 9 | 导入时先判断意图再联网；批量导入逐行给结果 | §4.1 |
| 10 | 首页显示「默认出口」而不是「当前节点」；代理页区分手选组和自动组 | §7 |
| 11 | 规则编辑理解终止规则（MATCH）；链式代理改用 `dialer-proxy`（mihomo 已弃用 relay，旧配置里的 relay 会被转换） | §2.5、§4.2 |
| 12 | 备份包含订阅原文等文件，支持加密；错误信息脱敏；订阅没提供额度/到期时显示「未提供」 | §2.8、§5 |
| 13 | 你的决策：名称 MimoX；需要脚本覆写（改为 Go 内嵌 JS 引擎，四平台一致）；单一完整版；最低 Android 8；纯节点来源默认「绕过大陆」；改名保留修改、已移除节点保留，两者都确认 | §11 |
| 14 | 里程碑按「先跑通平台 → 再跑通核心体验」重排；M0 增加一个很薄的 Windows 验证 | §10 |

**v0.3.1**

| # | 变更 | 涉及章节 |
|---|---|---|
| 15 | 包名定为 `io.github.seweratian.mimox` | §11 |
| 16 | 新增「借用订阅规则」：纯节点来源（如单个自建节点）可以直接使用某个已有订阅的分流规则和策略组结构，订阅更新后自动跟随 | §2.3 F-PRO-11、§3.2、§3.8.2、§3.9、§9、§10 |

**v0.3.2**

| # | 变更 | 涉及章节 |
|---|---|---|
| 17 | 新增桌面专属「进程代理」（类似 Proxifier）：按 exe / 进程把流量交给 MimoX，不依赖系统代理，也不开 TUN | §2.9、§6.5、§10 M6、§11 |
| 18 | M0 实测发现并修复：Android 内核必须带 `cmfa` 编译 tag（否则 TUN 启动时读 `/data/system/packages.xml` 被拒）；桌面 core 的 mihomo 日志改走 stderr（stdout 只留给 READY 握手） | §6.1、§8、[M0.md](M0.md) |

**v0.3.3**（采纳对进程代理的审查意见）

| # | 变更 | 涉及章节 |
|---|---|---|
| 19 | WinDivert 从「已采用」改为「优先验证」；M6 拆成 M6a 可行性验证 + M6b 用户功能 | §6.5.1、§6.5.9、§10 |
| 20 | 改正数据流：SOCKET 层与 NETWORK 层没有先后保证，网络层过滤器不能查动态 NAT 表；新增首包等待 / 系统连接表兜底 / 漏判统计 | §6.5.2 |
| 21 | 流标识改为完整五元组 + 地址族，进程实例用 PID + 创建时间；UDP 同一 socket 多目标列为必测 | §6.5.2、§6.5.4 |
| 22 | 强制策略组失效：继续接管并拒绝新流量，不回落直连；区分不同配置里的同名组；写清关闭 / 崩溃 / 已有连接的后果 | §6.5.5 |
| 23 | mihomo 接入写实（已核对 v1.19.34）：`HandleTCPConn` / `HandleUDPPacket` / `SpecialProxy`；进程查找会按源端点覆盖进程名，交接时必须填应用原始端点 | §6.5.3 |
| 24 | 特权边界：只有受限的 Windows 服务以 SYSTEM 运行，命名管道 DACL 只允许安装用户 | §6.5.6 |
| 25 | M5 先交付 TUN 模式下的按程序选策略组；DLL 注入移出路线图；系统代理只由你本人测试 | §6.5.7、§10、§11 |

**有一处没有完全照审查意见做**：审查建议 JS 覆写延期，但你确认需要，所以保留，放在 M3。

**v0.3.4**（M2 实现中发现的问题与决定，详见 [M2.md](M2.md)）

| # | 变更 | 涉及章节 |
|---|---|---|
| 26 | 运行模式（规则 / 全局 / 直连）改为托管键 `mode`，切换时重新生效配置：Android 上 mihomo 处于 embed 模式，`PATCH /configs` 被禁用 | §2.1 F-RUN-2、§3.9 ⑥ |
| 27 | 内置 `GeoSite.dat` / `geoip.metadb`（MetaCubeX/meta-rules-dat，GPL-3.0）：订阅里有 GEOSITE / GEOIP 规则时，mihomo 首次解析会去 GitHub 下载，下载失败是致命错误 | §3.8 |
| 28 | 没有自带 `dns` 的来源（节点库、Base64、借用规则）使用默认 DNS 模板（fake-ip + 国内 DoH）；Android TUN 劫持 53 端口，没有 DNS 就无法解析 | §2.8 F-SET-2 |
| 29 | 借用规则细化：`follow_main` 组改为手选组（可切到 DIRECT 等）；从主组可达的组不能跟随主组（会成环），自动改为「我的全部节点」；直接指向机场节点的规则改指主组；`sub-rules` 一并借用 | §3.8.2 |
| 30 | 桌面端默认本地端口改为 7897，避免和同机其他 Clash 客户端的 7890 冲突；Android 仍为 7890 | §2.8 F-SET-1 |
| 31 | 订阅自动更新 M2 先做「App 打开时按间隔检查」；后台 WorkManager 推迟：后台 isolate 拿不到 `:core` 的内核校验，会绕过 §3.9 的事务 | §2.3 F-PRO-2 |

**v0.3.5**（M3 实现中的决定，详见 [M3.md](M3.md)）

| # | 变更 | 涉及章节 |
|---|---|---|
| 32 | 已核实 Clash Verge Rev 当前的 Merge 语义：顶层键转小写；映射深度合并，列表和标量整体替换；`dns` 只合并一层；`hosts` 整体替换。它已不再处理 `prepend-*` / `append-*`（改成了单独的 prepend / append / delete 编辑器）。MimoX 仍支持这六个旧键（`append-rules` 插在 MATCH 之前），另外支持 Clash Party 的 `+key` / `key+` / `key!` | §3.11 |
| 33 | 可视化覆写增加 `deleteRules` / `deleteProxies` / `deleteGroups` / `prependProxies` / `appendProxies` / `hosts`，对应 Clash Verge Rev 的 prepend / append / delete 编辑器；新增节点像 CVR 一样放进第一个手选组 | §3.11 |
| 34 | 覆写之后重新执行托管层和一遍静态检查（名称重复、引用不存在、空组、规则目标），失败时报「覆写后检查」及具体项；TUN 段改为托管层输出 `enable: false` + stack / mtu，覆写可以改 stack / mtu，开关仍由平台决定 | §3.9 ④ ⑥ ⑦ |
| 35 | 内核新增通用工具调用 `call`（脚本覆写、备份加解密），载荷经 App 私有目录里的文件传递：Android 上 binder 事务有大小上限，配置可能有数 MB | §3.11、§6.1 |
| 36 | 备份的 Argon2id + AES-256-GCM 在 Go 内核里实现（`golang.org/x/crypto/argon2`），不引入 Dart 加密库；参数 t=2、m=19 MiB、p=1，写在文件头里并参与认证。数据库按表导出为 JSON（保留 ID），不复制 SQLite 文件；不带生效记录和内置 geodata | §2.8 F-SET-8 |
| 37 | 界面语言：中文为源语言，所有界面文字经 `tr()` 查英文表；测试保证每条都有英文、占位符一致。模板组名（如「节点选择」）是配置内容，不翻译 | §2.8 F-SET-6 |
| 38 | DNS 设置：默认「订阅自带时用订阅的」，可选「总是使用自定义 DNS」；嗅探默认关闭，开启后只在订阅没有 `sniffer` 时补默认值；Android 的 TUN 协议栈固定 gVisor，MTU 随连接传给 `VpnService.Builder` | §2.8 F-SET-2 / F-SET-3 |

**v0.6.4**（进程代理的实际实现，详见 [M6b.md](M6b.md)）

| # | 变更 | 涉及章节 |
|---|---|---|
| 39 | 进程代理默认跑在服务的 TUN 上：只有规则里的程序进 MimoX，其余 `MATCH,DIRECT`。不需要 WinDivert（Defender 将其识别为 Misleading:Win32/Malgent，用户无法随包安装）；WinDivert 方案保留为默认关闭的实验引擎。代价：仍会创建虚拟网卡和路由，只是不选中的程序直连 | §6.5.1、§6.5.6 |
| 40 | 「包含子进程」由服务按进程快照（父 PID + 创建时间，700 ms 一次）跟踪，代替 ETW；父进程实例命中后，它的子孙进程按路径加到同一条规则之后（配置热重载，不断开 TUN）。启动器在两次快照之间就退出时会漏掉 | §6.5.4 |
| 41 | 连接页「按程序」直接读服务里 TUN 的连接（用户内核只能看到服务这个客户端，看不到程序名） | F-PXF-5 |
| 42 | 地球主页按窗口大小分三档：完整、紧凑（单行节点、图标化接管行、小开关球，地球保持大小）、迷你（只剩开关、节点、网速条）；切换带回差，按各档面板的实测高度判断；底栏在极小窗口只显示图标 | §7 |
| 43 | 快捷开关在后台启动被系统拒绝（前台服务限制、国产系统的自启动管控）或缺少 VPN 授权时，改为打开 MimoX 并由前台连接；设置里的引导按厂商（小米、OPPO/一加/真我、vivo/iQOO、华为/荣耀）给出添加步骤和自启动入口，系统不响应 requestAddTileService 时 20 秒后转为手动步骤 | F-RUN-7 |
| 44 | 进程代理引擎改为三选一：TUN（默认）、Windows Packet Filter（实验，用户自行安装驱动，MimoX 不打包）、WinDivert（实验）。Windows Packet Filter 引擎复用 M6a 的 NAT、监听和 socks5 转交；进程归属只查系统连接表（TCP 只在 SYN 时查，UDP 的判定按五元组缓存 2 分钟），查不到先扣住 50 ms 再放行。服务协议升到 4（请求里的 engine、status 里的 ndis） | §6.5.1、M6c |
| 45 | 进程代理只用 Windows Packet Filter（用户实测可用；WinDivert 被报毒且不能用，移除）。没装驱动时，开进程代理会弹窗：从官方 GitHub 发布页取最新的、与系统架构匹配的 MSI，校验数字签名后打开厂商的安装程序（MimoX 不打包驱动）。「包含子进程」在进程代理里以路径规则的形式紧跟在原规则之后 | §6.5.1、M6c |
| 46 | 简洁模式（开关、节点、规则 / 全局 / 直连、接管方式、网速）：窗口在两个方向上都小（宽 < 680 且高 < 640）或小于卡片时淡入简洁模式，松开鼠标后窗口收成卡片大小；之后把它拉得比卡片大一点再松开，窗口弹回上次的完整尺寸（默认 1040×720）。窄而高、宽而矮的窗口仍用完整界面。窗口最小可以比卡片小 48 像素，用来触发切换 | UI |
| 47 | Windows 界面字体用微软雅黑（Microsoft YaHei UI），默认字体回退会把部分汉字画成别的字形 | UI |
| 48 | 借用规则时，跟随主组的策略组如果原本默认是 DIRECT / REJECT（如「国内网站」），保持这个默认，主组排第二；以前一律把主组放第一，国内流量（微信等）被送到国外节点 | §3.8.2 |
| 49 | 安卓断开后通知不消失，变成带「连接」「隐藏」的卡片，可以随时一键重连（音乐播放器那样） | F-RUN-7 |
| 50 | 接管方式（系统代理 / 进程代理 / TUN）在所有地方用同一套按钮：描边 = 已选择，连接后生效；填充高亮 = 正在生效。设置里不再有单独的开关和三选一 | UI |
| 51 | 简洁模式自己的 Navigator 不使用 MaterialApp 的 HeroController（`HeroControllerScope.none`）：共用会在它销毁后让主 Navigator 的跳转全部失效（0.6.8 的设置子页面打不开） | UI |
| 52 | 安卓通知卡片用自定义布局，开关按钮在折叠状态就显示（澎湃 / ColorOS / OriginOS 只在展开后显示通知按钮）；已连接时按钮高亮，点了断开，断开后点了连接 | F-RUN-7 |
| 53 | 「程序与服务」里可以卸载 Windows Packet Filter（调用它自己的 MSI 卸载，Windows 会请求管理员授权）；卸载前先关掉进程代理 | §6.5.1 |
| 54 | 安卓通知卡片：新的通知渠道用默认重要性（静音、不震动），澎湃等系统不再把它收进「更多通知」；连接时卡片里有 ◀ ▶ 切换出口组的节点（在 VPN 进程里通过内核的控制接口切换，App 关着也能用），文字显示当前节点 | F-RUN-7 |
| 55 | Windows 安装器 `MimoX-<版本>-setup.exe`（core/cmd/mimox-setup，tools/build_installer.ps1）：Win32 向导（MimoX 图标、微软雅黑、按显示器 DPI 缩放），默认装在 C 盘的 %LOCALAPPDATA%\Programs\MimoX（不需要管理员），可以「浏览…」改到任意位置，选了需要管理员的位置（如 Program Files）时由提权的副本安装；可选桌面快捷方式，完成页可直接打开 MimoX；登记到「设置 → 应用」；附带 uninstall.exe（装在需要管理员的位置时卸载也会提权），卸载时可顺带卸载 MimoX 服务。用户数据在 AppData\Roaming，安装和卸载都不动。图标和版本信息由 rc.exe 编译、core/cmd/res2syso 转成 Go 能链接的 .syso（cvtres 的输出 Go 不接受）。`setup.exe -preview DIR` 在屏幕外画出各页并存成 PNG，用来检查排版 | 发布 |
| 56 | 安卓通知：默认是媒体卡片（MediaSession + MediaStyle，澎湃等系统固定在第一页；⏮ ⏭ 切换节点，中间按钮连接 / 断开，断开后保留 ▶，点「隐藏」收起）；设置里关掉则是最初的普通通知（只显示网速，低重要性，断开即消失）。0.7.2 试过自绘卡片 + 小米焦点通知：在「更多通知」里每秒刷新闪烁，已撤回 | F-RUN-7 |
| 57 | 选了进程代理（或 TUN）但驱动 / 服务没装时，连接不再静默失败：应用马上弹出对应的安装窗口，装好后自动重新应用 | §6.5.1 |
| 58 | `--demo`（lib/app/demo.dart）：README 截图和动图用的演示模式。设置在内存里、数据库在内存里、数据和内核目录都是临时的；系统代理、TUN、进程代理关闭，不调用 MimoX 服务，内核用 17897 端口，示例节点的服务器不存在。`--tour DIR` 自动截图并录制缩放动画的帧，tools/make_demo_gif.py 合成 GIF | 文档 |
| 59 | Windows 应用内更新的替换脚本：在没有控制台的隐藏 PowerShell 5.1 里，Expand-Archive 画进度条会出错，0.7.4 及以前的脚本因此在复制前就退出，更新静默失败。改为关闭进度输出、用 .NET ZipFile 解压、先停掉还在安装目录里运行的辅助进程（内核、Xray，路径按 8.3 短名比较）、每一步写日志（mimox-update.log），无论成败都重新启动 MimoX；下次启动若日志里有失败，提示原因。注意：0.7.4 及以前的版本用的是旧脚本，要升级到 0.7.5 需手动运行安装器 | 发布 |
| 60 | 0.7.5 审查（Astra）的修复：①Windows 安装总是装进名为 MimoX 的文件夹，安装时写文件清单（.mimox-files），卸载只删清单里的文件和变空的文件夹（旧安装没有清单时只删 MimoX 的已知文件，且只在名为 MimoX 的文件夹里）；②切换配置失败时数据库和界面回到原来的配置；③备份缺数据库或缺引用文件时拒绝恢复，恢复先写暂存目录、可回退地替换 raw 目录，数据库失败时恢复原样；④安卓白名单里的应用都不在了时拒绝连接；⑤进程代理 NAT 端口用尽时丢弃该流量，不再直连；⑥进程代理随网卡变化（驱动通知 + 每 5 秒）接管新网卡；⑦生效检查在 5 秒总时限内同时确认控制接口和代理端口；⑧订阅更新后，运行配置用到它的节点（或节点被删）时重新应用；⑨桌面内核热重载按请求编号匹配应答，内核退出时结束所有等待中的请求；⑩进程代理模式下连接页按程序显示（服务协议 5）；⑪通知栏切换的节点保存为用户的选择；⑫进程代理和子进程跟踪共用一个按字符匹配的通配符（core/procmatch） | 审查 |

---

## 0. 开发环境（已就绪）

| 工具 | 版本 |
|---|---|
| Flutter / Dart | 3.50.1 / 3.14.0（`C:\src\flutter`） |
| Go | 1.27.4 |
| Android SDK / NDK | platform 36、build-tools 36.0.0 / NDK 27.0.12077973 |
| JDK | Temurin 17 |
| VS Build Tools | 2022 17.14（编译 Windows 桌面版） |

---

## 1. 产品定位与核心体验

**一句话**：我已经在用一份订阅，扫一个自建节点的二维码，就能在当前策略组里选它；明天订阅更新，我的节点、备注和选择都还在。

**✅ 核心体验验收（M1 必须全部通过，全程不写任何 YAML）：**

1. 导入一份 Clash YAML 订阅，并连接。
2. 扫描一个自建 VLESS + Reality 节点的二维码，在预览页选择「加入策略组：节点选择」。
3. 在「节点选择」里选中这个自建节点，实际出口 IP 变成自建服务器的 IP。
4. 给一个订阅节点改备注、收藏，并在地图的「节点选择」出口组里选中它。
5. 更新订阅。用以下四类样本各测一次：
   - 同名节点：两个节点名称相同；
   - 订阅重排：节点顺序打乱，部分改名；
   - provider-only：订阅只有 `proxy-providers`，没有静态 `proxies`；
   - 更新失败：订阅地址返回 500 或格式错误的内容。
6. 重启 App 和 VPN。

检查点：自建节点仍在地图出口组里；备注和收藏落在正确的节点上；地图手选出口不变；实际出口与界面显示一致；更新失败时一切保持原状。

**产品原则：**
- 简单模式下只隐藏高级入口，但「设置 → 界面模式」始终可见。
- 任何操作失败，都不能让正在运行的网络变成错误状态，比如悄悄改成直连。

---

## 2. 功能清单

优先级：**P0** = 首版（M0–M2）必须有；**P1** = 正式版必须有；**P2** = 后续增强。

### 2.1 连接与运行

| ID | 功能 | 优先级 | 实现方式 | 参考 |
|---|---|---|---|---|
| F-RUN-1 | 一键连接 / 断开 | P0 | Android：Flutter → MethodChannel → `CoreVpnService`（`:core` 进程）→ JNI → Go `Start`；桌面：管理 core 子进程 | CMFA、FlClash |
| F-RUN-2 | 运行模式：规则 / 全局 / 直连 | P0 | `PATCH /configs {"mode"}` | mihomo REST API |
| F-RUN-3 | 代理方式：TUN / 系统代理（桌面）/ 仅本地端口 | P0 | §6 | Clash Verge Rev |
| F-RUN-4 | 分应用代理：全部 / 黑名单 / 白名单 | P0 | §6.1；名单变化后重建 TUN | v2rayNG、CMFA |
| F-RUN-5 | 防回环 | P0 | §6.1、§6.2 | CMFA、v2rayN |
| F-RUN-6 | 开机自启、常驻通知（速率 + 默认出口 + 断开按钮） | P1 | `BOOT_COMPLETED` + 前台服务 | CMFA |
| F-RUN-7 | 快捷设置开关 | P1 | `TileService` | v2rayNG |
| F-RUN-8 | 桌面小部件 | P2 | Glance | — |
| F-RUN-9 | 网络切换处理（Wi-Fi ⇄ 蜂窝） | P0 | `ConnectivityManager.NetworkCallback` → `setUnderlyingNetworks` + 关闭旧连接 | CMFA |
| F-RUN-10 | VPN 授权被撤销或被其他 VPN 抢占 | P0 | 在 `onRevoke()` 里停止 core，把状态同步给 UI | Android 官方 VPN 指南 |

### 2.2 导入

| ID | 功能 | 优先级 | 实现方式 |
|---|---|---|---|
| F-IMP-1 | 剪贴板导入 | P0 | §4.1：先识别意图，再预览 |
| F-IMP-2 | 扫描二维码（相机 / 图片） | P0 | `mobile_scanner` |
| F-IMP-3 | 分享链接（单条或多行） | P0 | §4.2；批量时逐行给出结果，坏行不影响其他行 |
| F-IMP-4 | 订阅 URL：Clash YAML / Base64 / sing-box JSON | P0（sing-box P1） | §5 |
| F-IMP-5 | 本地文件 | P1 | 与剪贴板走同一流程 |
| F-IMP-6 | Xray 完整 JSON | P2 | 预览页明确列出能提取的出站、会被忽略的路由和 DNS（§3.10） |
| F-IMP-7 | 深链接 `clash://install-config?url=`、`mimox://` | P1 | intent-filter / URL scheme；只弹出导入预览，不会自动导入 |
| F-IMP-8 | 导入预览 | P0 | 逐条显示新增、重复、失败（附原因）；确认的独立节点直接加入节点库，不再提供「仅导入／导入并加入节点库」二选一。完整本地 YAML 保留为库内的本地来源，原文、规则、DNS 与节点身份不丢失，节点通过引用加入库 |

### 2.3 配置、订阅与节点库

| ID | 功能 | 优先级 | 说明 |
|---|---|---|---|
| F-PRO-1 | 订阅卡片：流量进度、到期、上次更新、错误红点 | P0 | 订阅没提供额度或到期时显示「未提供」，不显示 0 或「已过期」 |
| F-PRO-2 | 手动 / 自动更新 | P0 | WorkManager；默认间隔取 `profile-update-interval` |
| F-PRO-3 | 自定义 UA | P0 | 预置 `clash.meta` / `v2rayN` / 自定义 |
| F-PRO-4 | 通过代理更新 | P1 | — |
| F-PRO-5 | 更新后保留用户数据 | P0 | §3.5 |
| F-PRO-6 | 多配置切换（同一时间一个激活） | P0 | 走 §3.9 的事务 |
| F-PRO-7 | **节点库** + **「加入当前策略组」** | **P0** | 自建节点属于节点库，不属于任何订阅；配置里只保存对它的引用（§3.4） |
| F-PRO-8 | 节点库独立运行：没有订阅时，可以只用自建节点 + 规则模板 | P0 | §3.8 |
| F-PRO-9 | 跨订阅组合：把订阅 B 的节点引入订阅 A 的组 | P1（M3） | 与 F-PRO-7 是同一套成员引用机制，只是来源换成另一个订阅 |
| F-PRO-10 | 订阅官网链接 | P2 | — |
| F-PRO-11 | **借用本地配置规则**：节点库的「规则来源」可以选内置模板，或借用带规则的完整本地 YAML；本地配置保存后规则与组映射随之更新。远程订阅固定使用地图出口，既不提供借用规则，也不能借用其他配置的规则 | **P0（M2）** | §3.8.2 |

### 2.4 策略组与节点

| ID | 功能 | 优先级 | 说明 |
|---|---|---|---|
| F-PRX-1 | 策略组列表：类型徽标（手选 / 自动 / 故障转移 / 负载均衡）、当前选择 | P0 | §7 |
| F-PRX-2 | 节点卡片网格、选中、延迟 | P0 | — |
| F-PRX-3 | 单个节点测速 / 整组测速 | P0 | `/proxies/{n}/delay`、`/group/{n}/delay` |
| F-PRX-4 | 自动组的「固定」和「恢复自动」 | P0 | mihomo 允许对 url-test 和 fallback 组固定选择；界面要明确显示当前处于固定状态，并提供恢复按钮 |
| F-PRX-5 | 选择持久化（按节点 ID） | P0 | §3.6 |
| F-PRX-6 | 排序、筛选、收藏、隐藏、备注 | P0（收藏和备注）/ P1 | — |
| F-PRX-7 | 节点表单编辑 / 新建 | P0 | §6.3；只对「可编辑」的节点开放（§3.10） |
| F-PRX-8 | 导出：链接 / 二维码 / YAML | P0 | §4.3 |
| F-PRX-9 | 链式代理：表单里选「前置代理」，生成 `dialer-proxy` | P1 | 不再新建 relay 组 |
| F-PRX-10 | provider 节点：展示、选择、测速、「复制为本地节点」 | P1 | §3.7 |
| F-PRX-11 | 已移除节点（stale）：标记、默认退出自动组、一键清理 | P0 | §3.5 |
| F-PRX-12 | 切换到 Xray 引擎 | P2（M4） | §6.4 |

### 2.5 规则

| ID | 功能 | 优先级 | 说明 |
|---|---|---|---|
| F-RUL-1 | 查看生效规则 | P1 | `/rules`、`/providers/rules` |
| F-RUL-2 | 订阅统一使用地图出口；节点库可选规则模板（默认「绕过大陆」） | P0 | §3.8；完整本地 Clash YAML 沿用自己的规则，节点库也可借用完整本地配置规则（F-PRO-11） |
| F-RUL-3 | 可视化规则编辑 | P1 | 新规则默认插在终止规则（`MATCH`）之前；目标从现有组里选 |
| F-RUL-4 | 从连接页一键生成规则 | P1 | 同上 |
| F-RUL-5 | 不可达规则检测 | P1 | `MATCH` 之后的规则标黄提示（原始 YAML 编辑也会检测） |
| F-RUL-6 | rule-provider 手动更新 | P1 | — |

### 2.6 覆写

| ID | 功能 | 优先级 | 说明 |
|---|---|---|---|
| F-OVR-1 | 可视化覆写 | P1（M3） | §3.11 |
| F-OVR-2 | YAML Merge 覆写 | P1（M3） | 与 Clash Verge Rev 的语义一致 |
| F-OVR-3 | **JS 脚本覆写** | **P1（M3）** | Go 内核里嵌入 goja 引擎（§3.11），四平台行为一致 |
| F-OVR-4 | 作用范围（全局 / 单配置）、排序、启停 | P1 | — |
| F-OVR-5 | 查看最终配置（只读，敏感字段默认打码） | P0 | — |
| F-OVR-6 | 原始配置编辑器（仅限本地 YAML 配置） | P1 | — |

### 2.7 监控

| ID | 功能 | 优先级 |
|---|---|---|
| F-MON-1 | 实时速率 + 折线图 | P0 |
| F-MON-2 | 连接列表（域名、应用、命中规则、链路），可关闭单条或全部 | P1 |
| F-MON-3 | 日志（过滤、搜索、导出时脱敏） | P1 |
| F-MON-4 | 内存 | P2 |
| F-MON-5 | 按天统计流量 | P2 |

### 2.8 设置

| ID | 功能 | 优先级 |
|---|---|---|
| F-SET-1 | 端口、允许局域网（必须同时设置认证）、IPv6 | P0 |
| F-SET-2 | DNS（P0 先用默认模板，P1 开放编辑） | P0 / P1 |
| F-SET-3 | 嗅探、TUN 栈、MTU | P1 |
| F-SET-4 | 测速 URL / 超时 / 并发数 | P0 |
| F-SET-5 | 主题、动态取色 | P0 |
| F-SET-6 | 中文 / English | P0 |
| F-SET-7 | 界面模式：简单 / 标准 / 高级（入口始终可见） | P0 |
| F-SET-8 | 备份与恢复 | P1 | 
| F-SET-9 | 内核 / Geo 数据版本与更新 | P1 |
| F-SET-10 | 诊断包：脱敏后的配置、日志、设备信息 | P1 |

**备份与恢复（F-SET-8）：**
- 打包成 zip，内容包括：数据库、订阅原文、provider 缓存、覆写和脚本文件、设置。
- 包内一律用相对路径，恢复时重新映射到新安装的目录，确保能在全新安装上恢复。
- 导出前提示：备份里含有订阅地址、节点密码和私钥。
- 默认提供加密：AES-256-GCM，密钥由口令经 Argon2id 派生。
- P2：WebDAV 同步（只同步加密后的包）。

---

### 2.9 桌面专属：进程代理（Proxifier 式）

**要解决的问题**：有些软件和游戏不读系统代理（自己直连、只走 UDP、或者用自己的网络栈），而开 TUN 又会接管整机流量、改路由，影响面太大。需要「只抓指定程序」的第三条路。

| ID | 功能 | 优先级 | 说明 |
|---|---|---|---|
| F-PXF-1 | 进程规则：按 **exe 文件名**、**完整路径**、或**从运行中的进程里选**添加 | P1（M6b） | 路径支持通配符，例如 `D:\Games\*\Game.exe` |
| F-PXF-2 | 包含子进程（启动器拉起游戏本体时也能抓到） | P1 | §6.5.4 |
| F-PXF-3 | 每条规则的去向：**按 mihomo 规则分流**（默认）或**强制走某个策略组 / 直连 / 拒绝** | P1 | §6.5.3、§6.5.5 |
| F-PXF-4 | 协议：TCP + UDP（游戏大多需要 UDP） | P1 | UDP 需要节点本身支持 UDP，界面上提示 |
| F-PXF-5 | 实时查看被抓的连接（进程名、目标、命中的规则和出口） | P1 | 复用连接页，按来源「进程代理」过滤 |
| F-PXF-6 | 排除项：本机回环、局域网（可选）、MimoX 自身进程永远不抓 | P1 | 防回环 |
| F-PXF-7 | 与其他模式共存：可以和系统代理同时开；开了 TUN 时自动停用（TUN 已经抓全部流量），并提示 | P1 | — |
| F-PXF-8 | 强制目标失效时继续接管并拒绝新流量，不回落直连 | P1 | §6.5.5 |
| F-PXF-9 | （M5 先行）TUN 模式下的「按程序选策略组」 | P1（M5） | §6.5.7 |

只做桌面端。Android 已有分应用代理（F-RUN-4），不需要这个功能。

## 3. 配置模型

### 3.1 设计原则

1. **引用一律用数据库永久 ID**。收藏、补丁、组成员、当前选择都挂在 `nodes.id` 上，名称和顺序只用来显示。
2. **mihomo 字段名作为编辑和生成的规范命名**，但不把它当成唯一真相：同时保留来源原文和其他引擎的专属配置（§3.10）。
3. **无损往返**：不认识的字段放进 `extra`，原样写回 mihomo 配置。注意这只保证 mihomo 侧不丢数据，不代表其他引擎能正确执行。
4. **分层叠加，不修改原始数据**：订阅层、用户层、覆写层、托管层按固定顺序合成（§3.9）。
5. **每次生效都是一次事务**：失败不会破坏正在运行的状态。
6. **输出可复现**：同样的输入得到逐字节相同的 YAML。

### 3.2 存储：Drift 表结构

```sql
profiles (                          -- 配置
  id                INTEGER PK,
  kind              TEXT,           -- 'subscription' | 'local_yaml' | 'library'（节点库自身，全局唯一）
  name              TEXT,
  url               TEXT NULL,
  user_agent        TEXT NULL,
  update_interval_m INTEGER NULL,
  auto_update       BOOL,
  use_proxy_update  BOOL,
  last_updated_at   INTEGER NULL,
  last_error        TEXT NULL,      -- 已脱敏
  source_format     TEXT NULL,      -- 'clash_yaml' | 'base64_links' | 'singbox_json' | ...
  raw_rel_path      TEXT NULL,      -- 原文缓存（相对 App 数据目录的路径）
  base_extra_json   TEXT,           -- 模型不认识的顶层字段
  info_upload / info_download / info_total / info_expire  INTEGER NULL,  -- NULL = 未提供
  web_page_url      TEXT NULL,
  rule_source       TEXT NULL,      -- 订阅固定 'template:map'；完整本地 YAML 为 NULL
                                    -- 节点库：'template:bypass_cn'（默认）| 'template:global' | ...
                                    --        | 'borrow:<profile_id>'（借用完整本地配置的规则，§3.8.2）
  primary_group     TEXT NULL,      -- 首页「默认出口」显示哪个组；NULL = 自动取 MATCH 的目标组
  sort_order        INTEGER,
  is_active         BOOL
)

nodes (                             -- 节点（订阅节点和节点库节点都在这里）
  id              INTEGER PK,       -- 永久 ID，所有引用都用它
  owner_profile   INTEGER FK,       -- 属于哪个订阅，或属于节点库（kind='library' 的那个 profile）
  source          TEXT,             -- 'subscription' | 'user'
  type            TEXT,             -- 协议类型
  upstream_name   TEXT,             -- 订阅里的原始名称
  upstream_id     TEXT NULL,        -- 上游提供的稳定 ID（如果有）
  fp_full         TEXT,             -- 完整指纹（§3.5）
  fp_core         TEXT,             -- 核心指纹
  mihomo_spec     TEXT NULL,        -- mihomo proxy 字典（含 extra）；NULL = mihomo 不能运行
  xray_outbound   TEXT NULL,        -- Xray 出站 JSON；NULL = 没有
  source_raw      TEXT NULL,        -- 来源原文：分享链接、YAML 片段或 JSON 片段
  caps            INTEGER,          -- 能力位：IMPORTED|EDITABLE|RUN_MIHOMO|RUN_XRAY|EXPORT_LINK
  engine          TEXT,             -- 当前使用的引擎：'mihomo' | 'xray'
  user_patch      TEXT NULL,        -- 对 mihomo_spec 的 JSON Merge Patch（RFC 7396）
  remark          TEXT NULL,        -- 用户备注（显示名称，优先于 upstream_name）
  favorite        BOOL,
  hidden          BOOL,
  stale           BOOL,             -- 已从订阅移除但保留着
  needs_review    BOOL,             -- 更新时匹配有歧义，等待用户确认
  sort_order      INTEGER,
  last_delay_ms   INTEGER NULL,
  last_tested_at  INTEGER NULL
)

groups (
  id            INTEGER PK,
  profile_id    INTEGER FK,
  source        TEXT,               -- 'subscription' | 'template' | 'user'
  name          TEXT,
  spec_json     TEXT,               -- 除成员外的 mihomo group 字段（type/url/interval/filter/use/...）
  members_json  TEXT,               -- 有序的 MemberRef 列表（§3.3）
  hidden        BOOL,
  sort_order    INTEGER
)

-- 用户往某个组里追加的成员。单独存放，因为订阅组在更新时会被整体替换
group_additions (
  id            INTEGER PK,
  profile_id    INTEGER FK,
  group_name    TEXT,               -- 以组名为锚点
  member        TEXT,               -- MemberRef JSON（通常是 NodeRef(id)）
  position      TEXT,               -- 'head' | 'tail'
  orphaned      BOOL                -- 目标组在更新后不存在了
)

borrow_group_map (                  -- 借用规则时，完整本地配置的每个组在节点库里怎么填（§3.8.2）
  profile_id        INTEGER,        -- 借用方（节点库）
  source_profile_id INTEGER,        -- 被借用的完整本地配置
  group_name        TEXT,           -- 被借用配置里的组名
  mode              TEXT,           -- 'all_nodes' | 'pick' | 'follow_main' | 'as_is'
  member_ids_json   TEXT NULL,      -- mode='pick' 时选中的节点 ID 列表
  user_set          BOOL,           -- 用户手动设置过（自动推断不会覆盖它）
  PRIMARY KEY (profile_id, group_name)
)

selections (                        -- 各组的当前选择（§3.6）
  profile_id    INTEGER,
  group_name    TEXT,
  member        TEXT,               -- MemberRef JSON
  fixed         BOOL,               -- 对 url-test/fallback 组的固定选择
  PRIMARY KEY (profile_id, group_name)
)

rules (
  id INTEGER PK, profile_id INTEGER NULL, source TEXT, position TEXT,  -- 'prepend'|'base'|'append'
  sort_order INTEGER, raw TEXT, enabled BOOL
)

providers (
  id INTEGER PK, profile_id INTEGER NULL, kind TEXT,  -- 'rule'|'proxy'
  name TEXT, spec_json TEXT, source TEXT,
  cache_rel_path TEXT NULL                            -- App 自己下载的 provider 内容（§3.7）
)

overrides (
  id INTEGER PK, name TEXT, scope TEXT, profile_id INTEGER NULL,
  kind TEXT,          -- 'visual' | 'yaml_merge' | 'script'
  content TEXT, enabled BOOL, priority INTEGER
)

applied_configs (                    -- 生效记录（§3.9）
  id INTEGER PK, profile_id INTEGER, created_at INTEGER,
  content_hash TEXT, rel_path TEXT,
  status TEXT,        -- 'candidate' | 'active' | 'last_good' | 'failed'
  error TEXT NULL
)
```

### 3.3 Dart 领域模型（节选）

```dart
sealed class MemberRef {}
class NodeRef     extends MemberRef { final int nodeId; }      // 永久 ID
class GroupRef    extends MemberRef { final String name; }
class BuiltinRef  extends MemberRef { final String name; }     // DIRECT / REJECT / REJECT-DROP / PASS
class ProviderRef extends MemberRef { final String provider; } // 对应 group 的 use 字段
class ProviderNodeRef extends MemberRef { final String provider; final String name; } // 只用于 selections

class Node {
  final int id;
  final Map<String, Object?>? mihomoSpec;
  final Map<String, Object?>? userPatch;
  final Map<String, Object?>? xrayOutbound;
  final Caps caps;
  Map<String, Object?>? get effectiveMihomo => mihomoSpec == null ? null : mergePatch(mihomoSpec!, userPatch);
  String get displayName => remark ?? upstreamName;
}

sealed class ProxySpec { /* 有类型的视图：VlessSpec / VmessSpec / TrojanSpec / ShadowsocksSpec /
  Hysteria2Spec / TuicSpec / WireGuardSpec / AnyTlsSpec / SocksSpec / HttpSpec / SshSpec / UnknownSpec，
  已知字段有类型，其余放进 extra */ }
```

**生成配置时节点名称的处理**：mihomo 要求名称唯一，所以生成时用 `displayName`，冲突时加后缀 ` ②`。这个后缀只存在于生成出的配置里，内部引用都用 ID，不受影响。App 维护一张「生成名 ↔ 节点 ID」的映射，用来把 REST API 返回的名称翻译回 ID。

### 3.4 节点库与「加入当前策略组」

- **节点库**是一个全局唯一、`kind='library'` 的 profile。所有手动导入、手动新建的节点都放在这里（`source='user'`）。
- 把节点「加入当前策略组」，就是写一条 `group_additions(profile=当前配置, group_name=目标组, member=NodeRef(id))`。
- 生成配置时，把节点库中被引用到的节点写进 `proxies`，再按 `group_additions` 追加到对应组的成员里。
- 导入预览的选项：
  - 目标组：默认是当前配置里第一个手选（select）组，可以改选别的组，也可以多选；
  - 「仅保存到节点库」。
- 订阅更新后目标组不存在了：
  - 这条 addition 标记为 `orphaned`；
  - 为了不让自建节点从界面上消失，临时注入到当前配置的第一个 select 组；
  - 弹出提示，让用户重新选择目标组。
- 同一个节点可以加入多个配置的多个组。删除节点时，级联删除它的所有 addition 和 selection。

### 3.5 订阅更新：身份匹配算法

**两种指纹：**
- `fp_core = sha256(type, server, port, 主凭据)`；
- `fp_full = sha256(fp_core 的字段 + 传输与安全参数)`。

传输与安全参数包括：network，path / host / serviceName / mode，sni，alpn，flow，reality 的 public-key 和 short-id，ss 的插件及参数，hy2 的 obfs 和 ports，wireguard 的 peers 等。

**匹配流程（在同一个订阅内进行，每一步匹配成功的节点从候选池中移除）：**

```
第 1 步：upstream_id 完全相同                         → 匹配
第 2 步：fp_full 完全相同，且两边都只有一个            → 匹配
第 3 步：type 和 upstream_name 都相同，且两边都只有一个 → 匹配（名称不变，参数变了，比如服务器换 IP）
第 4 步：fp_core 相同，且两边都只有一个                → 匹配（名称和传输参数都变了，机器还是那台）
第 5 步：剩下的都视为「无法确定」：
  旧节点没有用户数据        → 删除
  旧节点有用户数据          → 保留，标记 stale=true；
                              如果它在第 2–4 步中是因为「不唯一」才没匹配上，再加 needs_review=true
  新节点                    → 插入为新节点
```

「用户数据」指：user_patch、remark、favorite、被 selections 或 group_additions 引用。

**匹配成功后：**
- 更新 `mihomo_spec`、`upstream_name`、`source_raw` 和两个指纹；
- 保留 `id`、`user_patch`、`remark`、`favorite`、`hidden`；
- user_patch 中如果有字段在新 spec 里已经不存在，就丢弃这个字段并记录到更新报告里。

**stale 节点：**
- 默认不出现在自动组（url-test / fallback / load-balance）和模板的「全部节点」里；
- 用户手动放进 select 组的仍然保留；
- UI 显示「已从订阅移除」，提供「转为本地节点」（移入节点库）和「删除」。

**needs_review 节点**：更新报告页列出这些节点，让用户手动指定对应关系，或者确认它们是不同的节点。

**✅ 验收用例（单元测试）：**
- 两个 VLESS 节点地址、端口、UUID 都相同，只有 WS path 不同：订阅调换顺序后，补丁和备注仍然落在正确的节点上（第 2 步）；
- 机场只改名：第 2 步匹配；
- 服务器换 IP、名称不变：第 3 步匹配；
- 两个同名节点同时改了参数：进入第 5 步，产生 needs_review，不会把用户数据转移到错误的节点上；
- 订阅里同一个节点出现两次（完全重复）：去重后只保留一个，并在更新报告中注明。

**订阅更新本身也是事务**：新数据先写进临时表，生成并通过 §3.9 的检查后才提交；失败就完整保留旧数据。

### 3.6 选择的持久化

- 不依赖 mihomo 的 `store-selected` 来保证正确性。仍然开着它，只是作为兜底。
- App 订阅 `/proxies` 的变化（选择操作都经过 App，App 写完 API 就同步写入 `selections`）。
- 每次启动或重载成功后，App 按 `selections` 逐组调用 `PUT /proxies/{group}`，恢复选择。
  - 节点 ID 先通过 §3.3 的映射翻译成本次生成的名称；
  - 被选中的节点已不存在时，回退到该组的第一个成员，并给出提示。
- 对 url-test / fallback 组的固定选择也存在这里（`fixed=true`）；「恢复自动」就是删除这一行，并调用 mihomo 的取消固定接口（⚠ 待核实接口形式）。

### 3.7 只有 proxy-providers 的订阅（动态订阅）

- 生成配置时，provider 的 `url` 原样保留，由 mihomo 自己拉取。
- App 另外自己下载一份 provider 内容，存到 `providers.cache_rel_path`，并解析成只读的节点快照。这份快照只用于展示详情、导出和「复制为本地节点」。
- 运行中的组成员来自 `/providers/proxies` 和 `/proxies` 接口。UI 支持展示、选择、测速。选择以 `ProviderNodeRef(provider, name)` 记录。
- 首版**不支持**原地编辑 provider 节点。只提供「复制为本地节点」：复制进节点库，再按需加入组。
- 等 provider 节点更新后的身份匹配有了明确定义，再考虑开放原地编辑（另行设计）。

### 3.8 规则模板与地图出口

**2026-12-05 产品决定（覆盖此前的订阅规则保留与借用约定）：** 远程订阅只贡献节点与 `proxy-providers`，所有订阅格式统一使用「地图出口」。机场的规则、策略组、DNS、hosts 和其他全局字段不进入运行配置；信息说明项不作为节点。原始响应仍在应用私有目录保存，供更新核对。

- 唯一出口组为「节点选择」，成员是可用节点；地图手选直接决定所有代理规则的出口。不生成机场组、服务组、自动选择或故障转移组。
- 内置分流按顺序处理私网直连、广告拦截、Google／AI／GitHub／流媒体等海外服务代理、国内服务直连、海外域名代理、国内域名和 IP 直连、最终代理。GeoSite/GeoIP 使用随包资源，不依赖首次下载远程规则集。
- 应用 DNS 区分节点启动解析（直连）、国内域名（国内 DoH）和海外域名（经过地图出口的 DoH）；应用设置里的自定义 DNS 和 IPv6 开关继续生效。
- Android 宿主在连接、热重载和离线测速时，把完整生成配置的全局字段一同应用到 Concord；DNS、hosts、监听端口和 provider 定义不能在空 overlay 中丢失，已保存的出口选择在接收连接前恢复。
- 旧订阅无需重新下载即切换至此行为；稳定节点 ID、补丁、收藏和已保存的叶节点选择保留。过滤后没有节点且没有 provider 时拒绝更新，保留旧资料。
- 仅含 `proxy-providers` 的订阅保留远端节点来源；节点内容需内核加载后才可见，尚无离线节点快照。
- 本地完整 Clash YAML 继续保留自己的规则、DNS、未知字段及 relay 转换；节点库仍可选内置模板，或借用带规则的本地配置。订阅不再作为规则借用来源。

以下「绕过大陆」示例仍用于节点库等可选模板，订阅固定使用上述地图出口：

```yaml
proxy-groups:
  - { name: 节点选择, type: select,   proxies: [自动选择, 故障转移, <可用节点>, DIRECT] }
  - { name: 自动选择, type: url-test, proxies: [<可用节点，排除 stale>], url: <测速URL>, interval: 300, tolerance: 50, lazy: true }
  - { name: 故障转移, type: fallback, proxies: [<可用节点，排除 stale>], url: <测速URL>, interval: 300 }
rule-providers:   # MetaCubeX/meta-rules-dat 的 mrs 格式，interval 86400
  private / cn_domain / geolocation-!cn / cn_ip / private_ip
rules:
  - RULE-SET,private,DIRECT
  - RULE-SET,geolocation-!cn,节点选择
  - RULE-SET,cn_domain,DIRECT
  - RULE-SET,private_ip,DIRECT,no-resolve
  - RULE-SET,cn_ip,DIRECT
  - MATCH,节点选择
```

- 其他模板：全局代理、去广告 + 绕过大陆、仅代理 GFW 列表。
- 规则集要内置一份初始文件，避免第一次启动时还没下载到规则集，导致无法启动。
- ⚠ 待核实：meta-rules-dat 的路径，以及 mrs 格式对 behavior 字段的要求。

### 3.8.2 借用本地配置规则（F-PRO-11）

**场景**：你已有一份带精细分流的完整本地 YAML，希望节点库的自建节点沿用这份规则和策略组结构。

**用法**：在节点库的设置里，把「规则来源」从「内置模板」改为「借用：<某本地配置>」，然后激活节点库。仅带规则的完整本地 YAML 可以提供借用规则；远程订阅不能提供规则，也不能借用其他配置的规则，统一使用 §3.8 的地图出口。

**借用的内容**（取自完整本地配置的导入层和它自己的用户规则；不包括它的覆写）：
- `rules`（完整顺序，含 MATCH）；
- `rule-providers`（URL 原样保留，由 mihomo 下载；App 预取一份，避免首次启动失败）；
- 策略组的**骨架**：组名、类型、url / interval 等参数、组与组之间的嵌套关系、内置成员（DIRECT / REJECT 等）。

**不借用的内容**：提供方自己的节点和 proxy-providers。骨架里原本指向提供方节点的位置，按 `borrow_group_map` 换成你的节点。

**每个组怎么填（mode）**，首次借用时自动推断，用户可以在「组映射」页逐组修改：

| 被借用组的原始成员 | 自动推断的 mode | 生成结果 |
|---|---|---|
| 只有内置成员（如「广告拦截: [REJECT, DIRECT]」「国内: [DIRECT, 节点选择]」） | `as_is` | 原样保留 |
| 含有提供方节点，且是规则里流量最多的入口（MATCH 的目标）或被大量组引用的主组 | `all_nodes` | 你的全部可用节点 + 原有的内置成员和子组 |
| 含有提供方节点的其他组（流媒体、AI、地区组等） | `follow_main` | 成员改为 [主组, 原有的内置成员和子组]；原默认为 DIRECT / REJECT 时保留其优先位置 |
| 用户手动指定 | `pick` | 只放选中的节点 + 原有的内置成员和子组 |

- 组上带 `filter`（如按「港」字过滤）或 `use`（引用 provider）的，借用时去掉这两个字段，因为它们针对的是提供方节点。在映射页里提示这一点。
- 生成后**不允许出现空组**（§3.9 ⑦ 的规则不变）：`follow_main` 本身就保证了不会空；`pick` 选空了会在保存时被拦下。
- 「主组」默认取 MATCH 规则的目标组；如果 MATCH 指向的是一个本身就跟随别的组的组，沿着引用往上找到第一个含节点的组。

**跟随本地编辑**：
- 被借用的本地配置保存后，借用方下次生效时使用新的规则和骨架重新生成；借用方正在运行时，成功保存需触发重新生效。
- 新出现的组按上表自动推断 mode；已存在且 `user_set=true` 的映射保持不变；消失的组删除映射。
- 保存报告里列出「新增 / 删除的组」，方便你检查。

**被借用的本地配置被删除或保存失败**：
- 删除：借用方自动退回「内置模板：绕过大陆」，并提示；
- 保存失败：继续使用上一次成功的规则，不影响借用方运行。
- 旧资料若仍保存「借用远程订阅」：节点库按内置模板回退；订阅自身按地图出口运行，均不再读取遗留机场规则。

**与跨订阅组合（F-PRO-9）的区别**：
- 组合：激活的是订阅，把其他来源节点加入应用的地图出口组；原订阅节点仍在。
- 借用：激活的是节点库，只借完整本地配置的**规则和组结构**，里面只有你自己的节点，提供方节点完全不参与。
- 两者共用同一套组骨架解析代码。

**参考**：Clash Verge Rev 的覆写和 subconverter 的「远程规则配置」（external config）思路类似，都是把规则和节点分开管理；MimoX 的可借用规则来源限定为已有的完整本地 YAML。

### 3.9 配置生效流水线（事务）

```
生成候选配置：
 ① 基础层：完整本地 YAML 的 base_extra；订阅使用应用基础配置和 DNS
 ② 来源层：订阅节点与 proxy-providers + 地图模板；或完整本地配置；或节点库模板 / 借用的本地规则与组骨架 + borrow_group_map
 ③ 用户层：user_patch、user 组、user 规则、group_additions（含节点库节点）、跨订阅组合
 ④ 覆写层：按 priority 依次执行 visual → yaml_merge → script
 ⑤ 兼容转换：本地完整配置的 relay 组转换为 dialer-proxy 链；转换不了的报错。远程订阅不执行 relay 转换
 ⑥ 托管层，最后执行，覆写也改不了：
     - 先剥离以下键（无论来自订阅还是覆写）：
         external-controller*（含 -tls / -unix / -pipe / -cors）、external-ui*、secret、
         port、socks-port、redir-port、tproxy-port、mixed-port、listeners、
         allow-lan、bind-address、authentication、skip-auth-prefixes、tun、
         profile.store-selected
     - 再按 App 设置重新生成：控制端点（§6）、mixed-port、局域网与认证、TUN、store-selected
     - 防回环规则（桌面）
     - Xray 节点替换为本地 socks 代理（M4）
 ⑦ 静态检查（Dart 侧）：
     - 引用都存在；没有循环引用；名称唯一；
     - **空策略组 → 报错，不会补 DIRECT**；
     - MATCH 之后的规则 → 警告；
     - rule-provider 的本地文件存在，或有内置的初始版本。
 ⑧ 内核检查：core.Validate(yaml)，等价于 mihomo -t

应用：
 ⑨ 写入 candidate 文件 → 热重载（PUT /configs?force=true）或冷启动
 ⑩ 健康检查（5 秒内）：控制端点能响应 /version；mixed 端口在监听；TUN 已就绪（Android 由 core 回报）
 ⑪ 成功 → 把 candidate 提交为 active，上一个 active 变成 last_good，恢复 selections（§3.6）
    失败 → 重新加载 last_good，状态设为 failed，UI 显示失败的层和具体项
    首次启动没有 last_good → 不启动，显示具体错误（例如「策略组『流媒体』为空」）
```

### 3.10 多引擎的能力标注

| 能力位 | 含义 |
|---|---|
| IMPORTED | 能导入 |
| EDITABLE | 能用表单编辑（mihomo_spec 存在，且协议有对应的表单 schema） |
| RUN_MIHOMO | mihomo 能运行 |
| RUN_XRAY | Xray 能运行（xray_outbound 存在） |
| EXPORT_LINK | 能导出成标准分享链接，且不丢字段 |

- 来源是分享链接：两种 spec 都尝试生成，各自独立设置能力位。
- 来源是 Xray JSON：
  - xray_outbound 原样保留；
  - 能映射到 mihomo 的才生成 mihomo_spec；
  - 依赖 Xray 路由、DNS、多出站组合的部分不提取，导入预览里逐项列出「已提取 / 已忽略」。
- 表单编辑的是 mihomo_spec。只有 Xray 能运行的节点，用 JSON 编辑器编辑 xray_outbound。
- **不承诺**以后接入 sing-box 时模型和 UI 无需改动。只保证 generator 是独立的接口，接入时需要重新评估能力位和数据模型。

### 3.11 覆写层

- **visual**（JSON）：`prependRules`、`appendRules`、`addGroups`、`patchGroups`、`dns`、`sniffer`、`tun`。
  - `appendRules` 实际插入在终止规则之前；
  - `tun` 只能改 stack 和 mtu 这类参数，开关由托管层控制。
- **yaml_merge**：与 Clash Verge Rev 一致。普通键深度合并；`prepend-` / `append-` 加上 `rules`、`proxies`、`proxy-groups` 的六个特殊键做列表插入。
  - `append-rules` 同样插入到终止规则之前，并在 UI 上说明这一点；
  - 已核实（#32）：Clash Verge Rev 当前版本不再处理这六个键；MimoX 为兼容旧片段继续支持，另支持 `+key` / `key+` / `key!`。
- **script**（JS）：
  - 函数签名：`function main(config, profileName) { return config }`；
  - 在 Go 内核里用 goja（纯 Go 的 JS 引擎）执行，通过 core 的 `RunScript(js, configJson, profileName)` 接口调用，四个平台行为一致，不需要额外的 Flutter 插件；
  - 沙箱：不提供文件、网络、定时器；超时 1 秒，用 `vm.Interrupt` 中断；输出超过 16MB 视为失败；
  - 提供 `console.log`，输出显示在覆写编辑页；
  - 兼容 Clash Verge Rev 的脚本签名，方便复用社区脚本。

---

## 4. 导入 / 导出

### 4.1 识别意图（发起任何网络请求之前）

1. 逐行切分输入。每一行分别归类为：
   - **订阅 URL**：http(s) URL，且没有 userinfo、有 path 或 query，或者是常见的订阅特征；
   - **代理节点**：已知 scheme，或者带 `#备注` 的 `socks5://`、`http://`；
   - **歧义**：http(s) URL 带 userinfo，或者只有 host:port、没有 path。
2. 整体不是逐行格式的，按 YAML（Clash）→ JSON（Xray / sing-box）→ Base64（解码后回到第 1 步）的顺序识别。
3. 进入**预览页**：
   - 歧义项让用户选「HTTP 代理节点」还是「订阅地址」；
   - 订阅地址要用户确认后才发起下载；
   - 批量导入逐行显示成功、重复（与哪个已有节点重复）或失败（原因）；
   - 一条坏行不影响其他行导入。
4. 错误信息和原文片段一律脱敏：uuid、password、token 类的 query 参数、userinfo 都替换为 `***`。

### 4.2 分享链接解析（目标为 mihomo 字段）

| Scheme | 关键映射 |
|---|---|
| `vless://uuid@host:port?…#name` | `security=tls/reality`→`tls: true`；`sni`→`servername`；`fp`→`client-fingerprint`；`pbk`/`sid`→`reality-opts`；`flow`；`type`→`network`（ws/grpc/h2/httpupgrade/xhttp）；`path`/`host`/`serviceName`/`mode`/`extra`→对应的 `*-opts`；`allowInsecure`→`skip-cert-verify` |
| `vmess://` Base64(JSON) | v2rayN 格式的 `add/port/id/aid/scy/net/type/host/path/tls/sni/alpn/fp/ps` |
| `trojan://` | `sni`、`type`、`fp`、`alpn`、`allowInsecure` |
| `ss://` | SIP002 和旧格式；插件参数映射为 `plugin` 和 `plugin-opts`（obfs、v2ray-plugin、shadow-tls） |
| `hysteria2://` / `hy2://` | `obfs`、`obfs-password`、`sni`、`insecure`、`pinSHA256`、端口跳跃→`ports` |
| `tuic://` | `congestion_control`、`udp_relay_mode`、`alpn`、`sni` |
| `wireguard://` / `wg://` | `address`→`ip`/`ipv6`；`reserved` 支持逗号分隔的数字或 Base64 |
| `anytls://` | `sni`、`insecure` |
| `socks5://` / `http(s)://` | 见 §4.1 的歧义处理 |
| `hysteria://`、`ssr://` | P1 / P2 |

- Clash YAML 里的 relay 组：导入时转换为 dialer-proxy 链，并在预览页说明。
- 参考：v2rayNG `fmt/`、subconverter、mihomo `common/convert`（用于交叉验证）。
- **✅ 验收**：每种 scheme 至少 5 条样例，做「解析 → 导出 → 再解析」的往返测试；无效样例要给出明确的错误信息，不能崩溃。

### 4.3 导出

- 分享链接按 v2rayNG 的格式输出。
- 没有 EXPORT_LINK 能力的节点，导出前列出会丢失的字段。
- 二维码只用于单个节点。
- 也可以导出 YAML 片段。

---

## 5. 订阅

- **请求**：超时 30 秒；跟随重定向；可选走代理。失败时保留旧数据，错误脱敏后写入 `last_error`。
- **响应头**：
  - `subscription-userinfo`：某一项缺失就存 NULL，显示「未提供」；
  - `profile-update-interval`；
  - `content-disposition`：用作默认名称；
  - `profile-web-page-url`。
- **内容**：
  - Clash YAML：只提取正常节点和 `proxy-providers`；丢弃机场策略组、规则、rule-providers、DNS、hosts 和其他顶层运行字段，relay 不转换成订阅节点；
  - Base64 / 分享链接：提取正常节点；
  - sing-box / Xray JSON：提取可运行节点，忽略来源路由、DNS 与其他全局配置；
  - 所有远程订阅格式固定使用 `template:map`、唯一「节点选择」出口组和应用 DNS（§3.8），不提供规则借用，也不能借用其他配置的规则；
  - 额度、到期、重置时间、官网等说明项不进入地图；过滤后没有节点且没有 provider 时拒绝更新；
  - 仅含 provider 的订阅保留远端节点来源，节点需连接加载后才可见；
  - 原始响应保留供核对。旧资料无需重新下载即可按上述规则生成；完整本地 YAML 保持自身规则和配置语义。
- **合并**：见 §3.5，整个更新是一次事务，失败时保留旧节点、原文和用户数据。

---

## 6. 平台实现

### 6.1 Android

```
main 进程（Flutter UI）
  ⇅ MethodChannel → Kotlin → bound Service + Messenger（跨进程）
:core 进程：CoreVpnService（前台服务）
  1. 按分应用模式构建 VpnService.Builder（见下表）
  2. establish() 得到 fd → JNI → Go Start(homeDir, configPath, fd)
  3. NetworkCallback：网络变化时 setUnderlyingNetworks，并让 core 关闭旧连接
  4. onRevoke()：停止 core，把状态通知 UI
UI 访问运行时数据：mihomo external-controller-unix，socket 放在 App 私有目录
```

**分应用模式**（`addAllowedApplication` 和 `addDisallowedApplication` 不能在同一个 Builder 上混用）：

| 模式 | Builder 调用 | 自身（core、Xray）的流量 |
|---|---|---|
| 全部应用 | `addDisallowedApplication(self)` | 被排除在 VPN 之外 |
| 黑名单 | `addDisallowedApplication(self)` + 名单内每个应用 | 被排除 |
| 白名单 | 只对名单内每个应用调用 `addAllowedApplication(app)`；UI 不允许把自己加进名单 | 不在白名单里，所以自然不走 VPN |

- 三种模式下，core 和 Xray（与 App 同一个 uid）的出站流量都不进 TUN，不需要逐个 `protect()` 套接字。
- 名单或模式变化时：重建 Builder、得到新的 fd、重启 core 的 TUN（首版直接整体重启 core，几百毫秒的中断可以接受）。
- **控制端点安全**：Unix socket 不校验 secret（来源：审查意见所引用的 mihomo 文档，⚠ 实现前核实），所以安全性依赖 App 私有目录的权限（只有本 uid 能访问）。依然会设置 secret，但不依赖它。
- **✅ 真机验收清单**：
  - TCP、UDP（QUIC）、DNS 都能用；
  - 全部、黑名单、白名单三种模式各测一次；
  - 修改名单后立即生效；
  - 在系统设置里撤销 VPN 授权；
  - 被其他 VPN 应用抢占；
  - Wi-Fi 与蜂窝互相切换；
  - 杀掉 UI 进程后网络不断；
  - 停止 VPN 后网络完全恢复；
  - 重启手机后自动连接（开启自启时）。
- **TUN fd 的接入方式**：⚠ 待核实，先读 CMFA 的 `core/src/main/golang` 和 mihomo 的 `listener/sing_tun`。

### 6.2 桌面

- core 作为独立进程，以**普通用户权限**运行。需要提权的操作（TUN 网卡、WinDivert）交给功能受限的 Windows 服务 `mimox-svc`，见 §6.5.6。
- **控制端点默认用回环 TCP + secret**：`127.0.0.1:<随机端口>`，secret 随机生成、每次启动更换。这种方式会校验 secret。
- 只有在验证过可以为命名管道或 Unix socket 设置访问控制，限制为当前用户之后，才改用管道或 socket（⚠ 待核实 mihomo 是否支持设置管道的 DACL）。
- 系统代理：
  - Windows：WinINet 设置；
  - macOS：networksetup；
  - Linux：gsettings 或 KDE 的对应设置。
- **系统代理必须可靠恢复**：退出时恢复；崩溃后下次启动检测并恢复。
- 防回环：生成 `PROCESS-NAME,<core 和 xray 进程名>,DIRECT`，放在规则最前面。

### 6.3 节点表单编辑器

- schema 驱动：每个字段描述 key、类型、是否必填、默认值、所属分组、可见条件。
- 分组：
  - 基础（名称、地址、端口、凭据）始终展开；
  - 传输、TLS / Reality、多路复用、高级默认折叠；
  - 链式代理在「高级」里，选择「前置代理」后生成 `dialer-proxy`。
- 切换「YAML」可以直接编辑这个节点的字典。
- 保存：
  - 订阅节点：与 spec 求差异，存为 user_patch，提供「还原为订阅原始值」；
  - 节点库节点：直接写入 spec。

### 6.4 Xray 插件（M4）

- 多个 Xray 节点共用一个 Xray 子进程，每个节点一个 socks 入站（127.0.0.1、随机端口、随机账号）。mihomo 里生成同名的 socks5 代理指向它。
- Android：Xray 可执行文件打包为 `jniLibs/<abi>/libxray.so`，从 `nativeLibraryDir` 启动。
- **发行方式**：只有一个版本（完整版）。按 ABI 拆分出 APK，另外提供一个通用 APK。M4 验收通过之前，发布的构建里不包含 Xray。
- **✅ 验收**：
  - 固定 Xray 和 mihomo 的版本；
  - 准备一组固定的服务端配置样本；
  - 每个样本分别验证 TCP、UDP、DNS，以及 Xray 进程被杀后的恢复（core 自动拉起或 UI 报错）；
  - 结果要能重复对照。「某个节点切过去能用」不算验收。

### 6.5 桌面进程代理（M6，Windows 先做）

> v0.3.3 按审查意见重写：WinDivert 从「已采用」改为「**优先验证**」，正式选型放在 M6a 可行性验证之后。

#### 6.5.1 候选方案与当前判断

| 方案 | 原理 | 优点 | 缺点 | 当前判断 |
|---|---|---|---|---|
| ~~WinDivert 包重定向~~（0.6.8 移除：实测被 Defender 报毒且无法使用） | 用已签名的 WinDivert 驱动拦截目标进程的包，改写后转给 MimoX 的本地重定向监听，再交给 mihomo | 对目标程序零侵入；TCP / UDP 都能抓；驱动有官方签名；LGPLv3 / GPLv2 双授权，与 GPL-3.0 兼容 | 需要管理员权限；**首包归属、UDP 多目标、对未选中程序的性能影响都未验证**（§6.5.2）；少数反作弊可能对驱动敏感 | **优先验证（M6a）**，通过后才正式采用 |
| Windows Packet Filter（ProxiFyre 的做法） | NDIS 过滤驱动（ndisapi-go，MIT）；所有网卡的发出包送到服务判断，选中程序的新连接反射给本地监听 | 驱动由厂商签名；不建虚拟网卡；没有 Defender 报毒记录 | 驱动只能按地址/端口过滤，**其他程序的发出包也要过一遍用户态**；没有 SOCKET 层，进程靠系统连接表查；免费授权不含再分发，**用户需自行安装驱动** | **进程代理唯一的引擎（SPEC #45）**；用户实测可用 |
| NetFilter SDK（Netch 进程模式用过） | 商业驱动 | 成熟 | 商业授权，不能开源分发 | 排除 |
| 自写 WFP callout 驱动 | 内核驱动 | 最灵活 | 需要 EV 证书 + 微软签名 | 排除 |
| DLL 注入（proxinject 的做法） | hook 目标进程的 Winsock | 不需要管理员 | 游戏反作弊风险高；UDP 支持差 | **移出本轮路线图** |

结论仍是「自己写，不集成现成的 Proxifier」，但底层驱动要等 M6a 的数据说话。

#### 6.5.2 数据流，以及哪些地方**没有**顺序保证

WinDivert 的 SOCKET 层和 NETWORK 层是两个**互相独立**的句柄：
- SOCKET 层（只监听）：给出 connect / bind / listen / close 事件，带 ProcessId、地址族、本地和远端地址端口；**不经过数据包**。
- NETWORK 层（拦截）：处理数据包，**包本身不带进程号**；过滤表达式在打开句柄时就固定了，**不能查询 Go 程序里动态变化的 NAT 表**。
- 官方文档**不保证**用户态一定先处理完 SOCKET 事件、再收到对应连接的第一个包。

所以「只拦 NAT 表里的端口」这一步在现稿里不成立，需要改成下面的流程，并由 M6a 实测决定细节：

```
① NETWORK 层过滤器（打开时固定）：
     拦截「出站 TCP SYN」和「出站 UDP（非回环、非 MimoX 自身）」—— 范围要尽量小
     ⚠ 这意味着未选中程序的首包和 UDP 也会经过 MimoX 用户态一次，性能影响是 M6a 的必测项
② 收到一个包 → 用五元组查「流归属表」：
     - 已知且属于目标进程 → 改写并转给重定向监听
     - 已知且不属于目标进程 → 原样放行（并记入表，后续包在用户态快速放行）
     - 未知 → 等待 SOCKET 事件，最多 W 毫秒（初值 50ms，M6a 调参）：
         到了 → 按 ② 处理
         超时 → 查系统连接表兜底（GetExtendedTcpTable / GetExtendedUdpTable，按本地端点找 PID）
         仍然未知 → 放行，并计入「漏判」统计
③ SOCKET 层事件持续更新流归属表；close 事件或超时清理
```

**流的标识**：不再用 `(协议, 本地端口)`，改为
`(地址族, 协议, 本地地址, 本地端口, 远端地址, 远端端口)`。
- 同时记录进程实例：`(PID, 进程创建时间)`，防止 PID 复用。
- UDP 一个 socket 对多个目标（例如游戏同时连登录服、对局服、语音服）时，每个远端是一条独立的流，回包按五元组反查，送回对应的应用 socket。
- WinDivert 官方 `streamdump` 示例演示的是 TCP 流的反射重定向；UDP 的多目标双向回包需要我们自己设计并在 M6a 验证。

⚠ 待验证（M6a）：首包漏判率、误判率；服务启动前已建立的连接如何处理（不接管，单独统计）；IPv4 / IPv6 都要测。

#### 6.5.3 交给 mihomo（已核对锁定版 v1.19.34 源码）

- 接口：`tunnel.HandleTCPConn(conn, metadata)`、`tunnel.HandleUDPPacket(packet, metadata)`，均已存在。
- **强制策略组**：设置 `metadata.SpecialProxy = <组名>`。目标在当前配置中不存在时，mihomo 返回错误 `proxy X not found`，**不会回落到直连**。接入层保留这个行为。
- **按规则分流**：mihomo 在规则需要进程信息时，会用元数据里的**源 IP 和源端口**查询进程，查询成功时**覆盖** `Process` 和 `ProcessPath`（`tunnel.go` 中的 `FindProcess`）。因此：
  - 交接时 `SrcIP / SrcPort` 必须填**应用原始的本地端点**，而不是重定向监听看到的地址；否则进程名可能被覆盖成错误的值；
  - 预填 `Process` / `ProcessPath` 为匹配器得到的值；
  - M6a 验收：连接页显示的进程、命中的 `PROCESS-NAME` 规则、服务端实际看到的出口，三者必须一致。
- 域名还原：开启 mihomo 嗅探，从 TLS SNI / HTTP Host 还原；还原不出时按 IP 规则或 MATCH。Windows 上进程的 DNS 多由系统 DNS Client 服务代发，按进程劫持 DNS 做不到。游戏场景推荐用「强制策略组」。

#### 6.5.4 进程匹配与子进程（M6b）

- 进程实例 = `(PID, 创建时间)`，路径用 `QueryFullProcessImageNameW` 查询。
- 子进程：ETW 进程启动事件记录父子关系（定时扫描兜底）。规则勾选「包含子进程」时，父进程实例命中则子孙实例都命中。
- 必测：启动器拉起游戏后立刻退出；PID 复用；同名 exe 在不同路径。
- 永远不抓：MimoX 自身（UI、core、服务、Xray）；回环；可选不抓局域网和组播。

#### 6.5.5 规则模型与目标失效时的行为

```sql
proxifier_rules (
  id          INTEGER PK,
  name        TEXT,
  match_kind  TEXT,     -- 'exe_name' | 'exe_path' | 'path_glob'
  pattern     TEXT,
  children    BOOL,
  protocols   TEXT,     -- 'tcp' | 'udp' | 'tcp,udp'
  action      TEXT,     -- 'follow_rules' | 'force_group' | 'direct' | 'reject'
  target_profile_id INTEGER NULL,  -- 强制组属于哪个配置（区分不同配置里的同名组）
  target_group      TEXT NULL,
  enabled     BOOL,
  sort_order  INTEGER
)
```

**约定（✅ 验收）**：功能开启期间，强制规则的目标不可用时，**继续接管并拒绝该程序的新流量**，界面标红并提示重选策略组。「目标不可用」包括：
- 订阅更新后该组消失；
- 当前激活的配置不是 `target_profile_id`（切换了配置），且新配置里没有同名组——**同名组也不自动沿用**，需要用户确认一次；
- mihomo 返回 `proxy X not found`。

不同情况下的后果要在界面和文档里写清楚：

| 情况 | 被抓程序的网络 |
|---|---|
| 强制目标失效（功能仍开着） | 新连接被拒绝；**不会**直连 |
| 用户主动关闭进程代理 | 新连接恢复直连（用户的明确操作） |
| 服务崩溃或被停止 | WinDivert 句柄随进程关闭，驱动停止拦截，新连接走系统默认网络（**等于直连**）。界面在下次启动时提示「进程代理异常停止过」 |
| 已建立的 TCP 连接 | 上述任何切换都**不承诺**无缝转移：被接管的连接会断开，程序需要重连 |

服务崩溃时直连这一点无法在用户态完全避免（驱动拦截依赖活着的句柄），所以如实告知。若用户要求「崩溃也绝不直连」，需要另配系统防火墙规则，列为以后的可选项。

#### 6.5.6 权限与进程结构

不把整个 core 以 SYSTEM 运行。改为拆出一个**功能受限的特权服务**：
- `mimox-svc`（Windows 服务，SYSTEM）只做三件事：加载 WinDivert、执行重定向、在需要时为 TUN 创建网卡。
- mihomo、配置解析、订阅下载、脚本覆写仍在**普通用户权限**的 core 里。
- 服务和 core 之间用命名管道通信，管道 DACL 只允许**安装服务的那个用户**（以及管理员）连接；服务接受的命令是白名单（启动 / 停止 / 更新进程规则），不接受任意配置或路径。
- 重定向后的连接如何从服务交给用户态的 mihomo（本地回环 + 一次性令牌，或句柄传递），在 M6a 一并验证并评估性能。
- 随包分发官方签名的 `WinDivert.dll` / `WinDivert64.sys`，不修改，附许可证文本。

这也会影响 M5 的 TUN 服务模式设计：两者共用同一个受限服务。

#### 6.5.7 M5 先交付的部分：基于 TUN 的「按程序选策略组」

对愿意开 TUN 的用户，mihomo 已有 `PROCESS-NAME`、`PROCESS-PATH` 及通配符类规则，可以在 **M5** 就先交付：
- 进程选择器（从运行中的进程选 / 浏览 exe）→ 指定策略组；
- 实现上就是在覆写层前置生成 `PROCESS-NAME` / `PROCESS-PATH` 规则；其余流量沿用当前配置；
- 规则界面和进程选择器与 M6 共用，界面上明确标出当前是「TUN 模式下的进程规则」还是「不开 TUN 的进程代理」。

M6 再解决你明确提出的场景：**关闭 TUN、保留系统路由时，仍能接管选中的程序**。

#### 6.5.8 macOS / Linux（之后）

- Linux：cgroup v2 + nftables 按 cgroup TPROXY 到 mihomo 的 tproxy 入站。
- macOS：NetworkExtension `NETransparentProxyProvider`，需要 Apple 开发者账号和签名授权，单独评估。

#### 6.5.9 ✅ 验收

**M6a 可行性验证**（用可控的测试程序，两端都记录实际出口）：
- 同时运行两组流量：A 组命中进程规则，B 组保持原有出口；A 走节点，B 不变。
- TCP 快速短连接（大量）：统计首包漏判、误判。
- **同一个 UDP socket 对两个不同目标的双向通信**，回包不串。
- IPv4 / IPv6。
- 服务运行之前就已建立的连接：不接管，单独记录。
- 强制目标的策略组被删除：新连接被拒绝而不是直连。
- 服务退出：行为与 §6.5.5 表格一致。
- 未选中程序的吞吐和 CPU 开销（与不开进程代理对比）。
- 漏抓、误抓、功能启用前的旧连接分开统计。
- 连接页显示的进程 / 命中的进程规则 / 服务端看到的出口三者一致（§6.5.3）。

M6a 不达标 → 评估 §6.5.1 的第二候选，或调整需求，不进入 M6b。

**M6b 用户功能**：
- 进程选择器、路径通配符、包含子进程、连接页过滤；
- 子进程：启动器快速退出、PID 复用；
- 实际游戏：登录、匹配、对局、语音、断线重连。兼容结论只限定到**实测过的游戏及其版本**。

#### 6.5.10 参考项目

| 项目 | 参考什么 |
|---|---|
| basil00/WinDivert | 驱动；`streamdump` 示例（TCP 反射重定向）；SOCKET / FLOW 层事件；官方文档中关于权限和层语义的说明 |
| wiredler/ProxiFyre | 按进程匹配 + SOCKS5 转发、UDP 处理的设计（只参考设计） |
| Netch | 游戏加速「进程模式」的交互设计 |
| mihomo v1.19.34 `tunnel` / `sniffer` | `HandleTCPConn` / `HandleUDPPacket`、`SpecialProxy`、进程查找逻辑（已核对） |
| Clash Verge Rev 的 service | 受限特权服务的结构参考 |
| Go 的 WinDivert 绑定（如 imgk/divert-go） | 实现时评估许可证和维护状态，不合适就自己写 cgo 绑定（⚠ 待核实） |

---

## 7. UI

当前主导航为地球／配置／设置；保留的标准／高级模式页面不是当前主导航入口。以下首页、代理与工具条目保留为历史设计，当前实际可达状态以 [UI.md](UI.md) 为准。

- **首页**：
  - 连接开关；
  - 当前配置；
  - **默认出口**：`primary_group` 的当前选择，例如「节点选择 → 香港 01」。旁边注明「规则模式下不同网站可能走不同出口」，点击后跳到连接页；
  - 速率曲线；
  - 订阅额度和到期；
  - 运行模式切换。
- **代理**：
  - 组卡片带类型徽标；
  - 手选组：点击节点即选中；
  - 自动组（url-test / fallback）：点击节点会弹出确认「固定到此节点？」；固定后显示「已固定 · 恢复自动」；
  - 负载均衡组：只展示，不能选；
  - provider 节点带「动态」标签；stale 节点显示为灰色，带「已移除」标签。
- **配置**：
  - 当前配置摘要与切换；「订阅」只展示远程来源；
  - 节点库统一管理自建节点、订阅挑选和本地文件的节点引用；
  - 库的「查看节点」直接搜索、编辑、排序，不提供重复的「全部自建节点」跳转或自我投放区；加入库的投放与菜单在来源节点列表中；
  - 完整本地 YAML 在库内「本地来源」中保留原文、规则、DNS 和身份，可编辑原文与整份激活；已有本地资料不会因界面归类自动修改成员或激活状态；
  - 「+」导入；独立节点确认后直接加入库。
- **工具**：连接、日志、规则、覆写、分应用代理、诊断。
- **视觉**：Material 与 Prism 共用空间主题；普通配置、设置及可达子页使用局部顶部模糊和玻璃返回，表单与开关沿用玻璃材质。宽屏改为侧边导航与双栏布局。当前导航的实际可达入口见 [UI.md](UI.md)，保留的旧模式和工具页面不代表已在主导航开放。

---

## 8. 技术选型

| 用途 | 选择 |
|---|---|
| 状态管理 | Riverpod 3 |
| 路由 | go_router |
| 数据库 | Drift |
| 不可变模型 | freezed + json_serializable |
| YAML | `yaml` 包读取 + 自写的稳定排序输出器 |
| 二维码 | mobile_scanner / qr_flutter |
| 动态取色 | dynamic_color |
| 国际化 | gen-l10n |
| 后台任务 | workmanager |
| JS 脚本覆写 | goja（嵌在 Go core 里） |
| 备份加密 | `cryptography` 包（AES-GCM + Argon2id） |

**Go core 对外接口**：`Start`、`Stop`、`Reload`、`Validate`、`RunScript`、`TrafficNow`、`Version`。
- Android：编译为 `c-shared`，通过 JNI 调用；必须带 `cmfa` 编译 tag（mihomo 嵌入 Android App 的模式，与 Clash Meta for Android 相同）；
- 桌面：同一套接口，做成 CLI 子命令和 IPC 两种形式。

---

## 9. 测试

- **单元测试**：
  - importer 往返测试；
  - 身份匹配算法（§3.5 的全部验收用例）；
  - group_additions 遇到组被删除的情况；
  - 生成器快照测试；
  - Merge 语义（含 append 插到终止规则之前）；
  - 托管键剥离（构造一份带 external-controller 和 listeners 的恶意订阅，确认生成结果里没有这些键）；
  - 借用本地配置规则：mode 自动推断；带 filter / use 的组；本地配置保存后新增和删除组；`user_set` 的映射不被覆盖；本地配置删除后退回模板；保存失败保留旧规则；生成结果中没有提供方节点；
  - 订阅规则边界：Clash 和纯节点订阅均不能作为规则提供方或借用其他规则；拒绝操作后及后续更新后仍使用唯一地图出口组和应用规则 / DNS；

  - 脱敏函数。
- **集成测试**：
  - CI 编译桌面 core，用 `Validate` 校验所有快照配置；
  - 事务回滚测试：故意制造端口冲突，确认回到 last_good。
- **真机测试**：§6.1 的清单。

---

## 10. 里程碑

| 阶段 | 交付 | ✅ 验收 |
|---|---|---|
| **M0 跑通平台** | Flutter 工程、Go core（Android .so + Windows exe）、CoreVpnService；一个很薄的 Windows 验证程序 | Android：用手写配置连接，§6.1 清单中的 TCP / UDP / DNS、三种分应用模式、重建 TUN、停止后恢复都通过。Windows：能启动 core、连上控制端点、系统代理相关项由你本人测试 |
| **M1 跑通核心体验** | Drift 模型、importer（P0 scheme）、订阅与身份匹配、节点库与加入组、选择持久化、生效事务、模板 | §1 的核心体验验收全部通过（四类样本） |
| **M2 日常可用** | 首页、代理页、配置页、节点表单、扫码与导出、测速、错误诊断、Windows 基础界面、**借用本地配置规则与组映射页** | 只用 UI 完成全部日常操作；没提供额度或到期的订阅显示「未提供」；远程订阅在地图选择一个出口，按应用规则和 DNS 连接；节点库可借用完整本地 YAML 的规则，用自建节点分流，连接页显示命中的借用规则 |
| **M3 深度定制** | 覆写（visual / merge / **script**）、规则编辑、DNS / TUN 设置、连接与日志、原始配置编辑、跨订阅组合、加密备份 | Clash Verge Rev 常见的 Merge 和 Script 覆写可以直接用；备份能在全新安装上恢复 |
| **M4 Xray** | 插件、能力位、Xray JSON 导入 | §6.4 的可重复对照验收 |
| **M5 桌面完整版** | Windows 受限特权服务（§6.5.6）+ TUN、托盘、开机启动；**TUN 模式下的按程序选策略组**（§6.5.7）；之后 macOS / Linux | 系统代理相关项由你本人测试 |
| **M6a 进程代理可行性验证** | WinDivert 重定向原型 + 可控测试程序 | §6.5.9 M6a 全部项；不达标不进入 M6b |
| **M6b 进程代理用户功能** | 进程选择器、通配符、子进程、连接页；实际游戏实测；之后 Linux（cgroup + TPROXY） | §6.5.9 M6b |

---

## 11. 决策记录

| 问题 | 决定 |
|---|---|
| 应用名称 | **MimoX** |
| 包名 | **`io.github.seweratian.mimox`**（发布后不能再改） |
| 节点库借用本地配置规则 | **保留**（F-PRO-11，§3.8.2）；仅完整本地 YAML 可提供规则；订阅不能提供或借用规则 |
| 脚本覆写 | **需要**，在 M3 实现，使用 goja |
| Xray 分发 | **单一完整版**，按 ABI 拆分 + 通用 APK；M4 通过之前不打包 Xray |
| 最低 Android | **Android 8.0（API 26）**，依赖版本锁定后以真机结果为准 |
| 默认规则模板 | 远程订阅固定**地图出口**，使用应用分流和 DNS；节点库默认**绕过大陆**；完整本地 Clash YAML 沿用自己的规则与 DNS |
| 机场只改名时保留用户修改 | **确认** |
| 已移除但有用户数据的节点 | **保留并标记 stale**，默认退出自动组 |
| 桌面进程代理 | **需要**：自己写；WinDivert **优先验证**（M6a），通过后正式采用 |
| 进程代理的注入式方案 | **移出本轮路线图** |
| 强制策略组失效 | 继续接管并拒绝新流量，不回落直连 |
| 特权边界 | 只有功能受限的 Windows 服务以 SYSTEM 运行，mihomo 仍以普通用户运行 |
| 系统代理测试 | **只由你本人测试**，开发过程中不改动本机系统代理 |
