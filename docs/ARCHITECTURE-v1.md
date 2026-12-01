# MimoX 项目架构方案（概览）

> 定位：一款现代 UI、开箱即用，但能深度定制的代理客户端。
> 覆盖 v2rayNG（单节点导入/编辑/分享）与 Clash 系（订阅、策略组、规则、覆写）的功能。
> 首发 Android，同一套代码后续扩展 Windows / macOS / Linux。
> 许可证：GPL-3.0。

## 1. 已确定的关键决策

| 决策 | 结论 | 理由 |
|---|---|---|
| 主内核 | **mihomo** | Clash YAML 是订阅事实标准；策略组（select / url-test / fallback / load-balance）、规则集、fake-ip DNS 最完善；external-controller API 可直接驱动 UI；已支持 VLESS + Reality / Vision / **XHTTP**、Hysteria2、TUIC、AnyTLS、WireGuard 等 |
| 插件内核 | **Xray（可选，独立进程）** | mihomo 已支持 XHTTP，Xray 只用来兜底 Xray 独有或尚未跟进的新特性（如 finalmask、XHTTP 的特殊模式等），以及与最新 Xray 服务端的兼容问题 |
| UI 框架 | **Flutter + Material 3** | 要做桌面端；参考 FlClash 已经验证过「Flutter UI + Go 内核」在四个平台都可行 |
| 许可证 | GPL-3.0 | 与 mihomo、FlClash、CMFA、v2rayNG 一致，可以合法参考和复用它们的代码 |

## 2. 总体分层

```
┌──────────────────────── Flutter UI（Dart）────────────────────────┐
│ features/  仪表盘 · 订阅 · 策略组/节点 · 节点编辑 · 规则 · 覆写 ·     │
│            连接 · 日志 · 设置                                       │
│ state/     Riverpod                                                │
├──────────────────────── 领域层（纯 Dart，可单测）────────────────────┤
│ model/     统一节点 / 分组 / 规则 / 覆写模型（IR）                    │
│ importer/  链接 · Base64 · Clash YAML · sing-box JSON · Xray JSON    │
│ exporter/  链接 · 二维码 · Clash YAML                                │
│ generator/ IR → mihomo 配置（+ Xray 插件配置 + 链式出站）             │
├──────────────────────── 数据层 ─────────────────────────────────────┤
│ Drift（SQLite）存 IR；订阅原文缓存；设置存 SharedPreferences          │
├──────────────────────── 内核桥接层 ─────────────────────────────────┤
│ CoreController（Dart 接口）                                         │
│   ├─ 生命周期：start / stop / reload     → 平台适配（见 §4）          │
│   └─ 运行时：策略组/测速/连接/流量/日志   → mihomo REST + WebSocket   │
│                                          （所有平台共用同一份客户端） │
└────────────────────────────────────────────────────────────────────┘
          │                                   │
   ┌──────┴───────┐                    ┌──────┴──────┐
   │ mihomo（Go） │ ── socks 链式 ───→ │ Xray（可选）│
   └──────────────┘                    └─────────────┘
```

核心原则：**内核配置是生成出来的，不是保存下来的**。用户数据全在 IR 里，所以：
- 订阅更新只替换「订阅来源」的节点，用户的覆写、自定义规则、手动节点都不会丢；
- 任意节点都能表单编辑，也能导出为链接或二维码；
- generator 是独立的接口，但不承诺以后接 sing-box 时模型和 UI 不用改（见 SPEC §3.10）。

> 本文只是总体概览，细节以 [SPEC.md](SPEC.md) 为准（v0.3 起：节点库、永久 ID 引用、生效事务、控制端点托管等）。

## 3. 统一配置模型（IR）

```
Profile        订阅或本地配置：url, ua, 更新间隔, subscription-userinfo（流量/到期）
  └─ Node      协议节点：type + 通用字段（server/port/name）+ 传输层 + TLS/Reality + 协议特有字段
               source = subscription | manual | imported；engine = mihomo | xray
  └─ Group     策略组：select / url-test / fallback / load-balance / relay
  └─ RuleSet   规则与 rule-provider
Override       覆写层（全局或按 Profile）：
               - 可视化：追加/前置规则、增改分组、DNS、嗅探、TUN 参数
               - 高级：YAML 深度合并（参考 Clash Verge Rev 的 Merge）
               - 专家：原始配置编辑器
```

生成顺序：`基础模板 → Profile（节点/分组/规则）→ Override → 平台注入（TUN、controller、secret、绑定地址）→ 校验`。

## 4. 各平台的内核运行方式

| 平台 | mihomo | Xray 插件 | UI ↔ 内核 |
|---|---|---|---|
| Android | Go 编译为 `c-shared` .so，跑在 VpnService 所在的 `:core` 独立进程；TUN fd 由 Kotlin 交给 Go | 打包为 `jniLibs/<abi>/libxray.so`（可执行文件），从 `nativeLibraryDir` 启动子进程 | 生命周期走 MethodChannel → Kotlin Service；运行时走 mihomo controller（本地 socket + secret） |
| Windows | 独立 core 可执行文件；TUN 需要管理员权限，提供「安装为服务」的选项 | 同目录下的独立 exe | 命名管道 / 回环地址 + secret |
| macOS / Linux | 独立 core 可执行文件 + 特权 helper | 独立二进制 | Unix socket |

防回环：
- Android：`addDisallowedApplication(自身包名)`，内核和 Xray 自己的流量都不走 TUN；
- 桌面：mihomo 规则 `PROCESS-NAME,xray → DIRECT`，或者 Xray 用 sockopt 绑定物理网卡。

Xray 链式：节点 `engine = xray` 时，generator 为它生成一份 Xray 配置（socks 入站 127.0.0.1:随机端口，带认证），并在 mihomo 里生成同名的 `socks5` 代理指向该端口。对 UI 来说它就是一个普通节点，可以参与策略组和测速。

## 5. 易用性分层

1. **简单模式（默认）**：一个开关 + 当前节点 + 实时速率 + 订阅流量/到期进度条；粘贴或扫码自动识别格式。
2. **标准模式**：订阅卡片、策略组卡片网格 + 一键测速、规则/连接/日志页、分应用代理。
3. **高级模式**：完整协议表单（高级字段默认折叠）、覆写层、链式代理、DNS/fake-ip/嗅探/TUN 参数、原始配置编辑器。

## 6. 目录结构（计划）

```
/                    Flutter 工程根
├─ lib/
│  ├─ features/      各页面
│  ├─ domain/        model · importer · exporter · generator（纯 Dart）
│  ├─ data/          Drift 数据库、仓库
│  ├─ core_bridge/   CoreController 接口 + 各平台实现 + mihomo REST 客户端
│  └─ common/        主题、组件、i18n（中/英）
├─ android/          Kotlin：VpnService、快捷设置开关、小部件、JNI 加载
├─ windows/ macos/ linux/
├─ core/             Go：mihomo 封装（启动、配置热重载、TUN fd 接入、控制 API）
├─ plugins/xray/     Xray 构建脚本与配置模板
├─ test/             importer / generator 的单测与样例（大量真实链接/YAML 用例）
└─ docs/
```

## 7. 里程碑

| 版本 | 内容 |
|---|---|
| M0 骨架 | Flutter 工程、Go core 能在 Android 启动 mihomo 并接管 TUN；能看到流量 |
| M1 导入 | 全格式 importer（vless/vmess/ss/trojan/hy2/tuic/wireguard/anytls 链接、Base64、Clash YAML）+ 单测；订阅管理 + 流量/到期解析 |
| M2 核心 UI | 仪表盘、策略组/节点页、测速、节点表单编辑、导出链接/二维码、分应用代理 |
| M3 深度 | 覆写层、规则编辑、DNS/嗅探设置、连接/日志页、原始配置编辑器 |
| M4 插件 | Xray 插件与链式出站 |
| M5 桌面 | Windows 优先，然后 macOS/Linux；托盘、系统代理、TUN 服务模式 |
| 持续 | 快捷设置开关、桌面小部件、WebDAV 备份、i18n |

## 8. 参考项目

| 项目 | 参考点 |
|---|---|
| chen08209/FlClash | Flutter + mihomo 的整体架构、Go core 封装、跨平台构建流程、UI 交互 |
| MetaCubeX/ClashMetaForAndroid | Android 上 mihomo 的 TUN fd、多进程、VpnService |
| MetaCubeX/mihomo + 官方 wiki | 配置字段（尤其 VLESS/XHTTP/Reality）、REST API |
| 2dust/v2rayNG | 分享链接解析/生成、二维码、Xray 子进程调用 |
| xchacha20-poly1305/husi、NekoBox | 节点编辑表单的字段组织、链式代理 |
| clash-verge-rev | 覆写（Merge/Script）与订阅管理 |
| hiddify-app | 新手引导、导入格式自动识别 |
| tindy2013/subconverter | 各订阅格式的字段映射，用作 importer 的对照 |
