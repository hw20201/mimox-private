<div align="center">

<img src="docs/images/icon.png" width="96" alt="MimoX">

# MimoX

**基于 [mihomo](https://github.com/MetaCubeX/mihomo) 内核的 Windows / Android 代理客户端**

地球主页 · 节点库 · 进程代理 · TUN · 双内核（mihomo + Xray）

[下载](https://github.com/seweratian/mimox/releases/latest) · [功能](#功能) · [截图](#截图) · [从源码构建](#从源码构建)

<img src="docs/images/resize.gif" width="840" alt="窗口一步步缩小：地球跟着滑到新位置，最后变成简洁卡片，拉大后弹回完整界面">

</div>

## 功能

### 🌍 地球主页
节点按地区落在一颗可以拖动的地球上，延迟用颜色标出。点地标就能在这个地区里选节点，当前出口和你所在位置之间连着一条弧线。窗口变窄、变矮时界面会自动重新排版；缩到很小，会变成一张只有开关、节点、模式和网速的**简洁卡片**，拉大一点又弹回完整界面。

另有「标准」和「高级」两种界面，分别是常见的仪表盘布局和带连接、规则、日志页的完整布局。

### 📚 节点库
- **自建节点**：粘贴分享链接，或者用表单填写。支持 VLESS、VMess、Trojan、Shadowsocks、Hysteria2、TUIC、AnyTLS、WireGuard、SOCKS5、HTTP，每一种组合都会用两种内核检验能否运行。
- **从订阅挑选**：把订阅里的节点拖进节点库，订阅更新后它们也跟着更新。
- **借用规则**：节点库可以用内置的规则模板（如绕过大陆），也可以直接借用某个机场订阅的整套规则和策略组。借用时，订阅里原本默认直连的组（如「国内网站」）仍然直连。
- 每个节点都能收藏、隐藏、单独使用，也能看它是用哪个内核运行的。

### 🧩 双内核：mihomo + Xray
mihomo 不支持的节点（例如部分 XHTTP、REALITY 组合）会自动交给内置的 Xray 插件运行。用哪个内核按节点自动选择，也可以手动指定。

### 🎯 进程代理（Windows）
只让你选中的程序走代理，其他程序照常直连，**不建虚拟网卡**。
- 基于 [Windows Packet Filter](https://github.com/wiresock/ndisapi) 驱动（ProxiFyre 也用它）。第一次打开进程代理时，MimoX 会从官方发布页下载驱动安装包并校验签名，你按安装程序的提示装完即可。
- 每个程序可以走「按配置规则」、指定的策略组、直连或拒绝。
- 可以「包含子进程」：启动器拉起的游戏本体会跟着同一条规则走。
- 连接页可以「按程序」查看每个程序的连接和去向。

### 🛡️ TUN 与系统代理（Windows）
- **TUN**：由一个受限的 Windows 服务运行，只接受你这个账户的几条固定命令，接管所有程序，也能按程序指定去向。
- **系统代理**：浏览器等遵循 Windows 代理设置的程序走 MimoX，断开或退出时恢复原来的设置。
- 三种方式在首页、侧栏和设置里用同一套按钮：**描边**表示已选择、连接后生效，**高亮**表示正在生效。

### 📱 Android
- 基于 VpnService，支持分应用代理（全部应用 / 黑名单 / 白名单）、绕过局域网、附加 HTTP 代理。
- 通知栏可以显示**媒体卡片**：固定在通知栏第一页，⏮ ⏭ 切换节点，中间的按钮连接或断开；也可以换成只显示网速的普通通知。
- 快捷设置开关（下拉通知栏一键连接），并针对小米、OPPO / 一加 / 真我、vivo / iQOO、华为 / 荣耀给出添加步骤和自启动设置入口。
- 开机自动连接。

### 🧰 更多
- 导入订阅链接、分享链接、整篇 Clash YAML、Xray JSON；订阅可以按间隔自动更新。
- 代理页支持搜索、按延迟或名称排序、隐藏超时节点。
- 覆写：在订阅配置之上追加规则、修改策略组。
- 加密备份与恢复，包含全部配置、节点、覆写和设置。
- 应用内更新：从本仓库的 Releases 下载新版本。
- Windows 安装器：默认安装在 C 盘，可以自选位置，不需要管理员权限。
- 中文 / English 界面，深浅色主题与多种配色。

## 截图

| 地球主页 | 简洁模式 |
|:---:|:---:|
| <img src="docs/images/earth.png" width="520"> | <img src="docs/images/compact.png" width="300"> |

| 代理 | 节点库 |
|:---:|:---:|
| <img src="docs/images/proxies.png" width="420"> | <img src="docs/images/profiles.png" width="420"> |

| 进程代理：选择程序 | 设置 |
|:---:|:---:|
| <img src="docs/images/programs.png" width="420"> | <img src="docs/images/settings.png" width="420"> |

> 截图来自 `mimox.exe --demo`：示例节点、示例延迟，不连接任何真实服务器。

## 下载

到 [Releases](https://github.com/seweratian/mimox/releases/latest) 下载：

| 平台 | 文件 |
|---|---|
| Windows（推荐） | `MimoX-<版本>-setup.exe`：安装器 |
| Windows（免安装） | `MimoX-<版本>-windows-x64.zip`：解压后运行 `mimox.exe` |
| Android（大多数手机） | `MimoX-<版本>-android-arm64-v8a.apk` |
| Android（老机型） | `MimoX-<版本>-android-armeabi-v7a.apk` |
| Android 模拟器 | `MimoX-<版本>-android-x86_64.apk` |

系统要求：Windows 10 / 11（x64），Android 8.0 及以上。

进程代理需要另外安装 Windows Packet Filter 驱动。它的授权不允许随软件打包，MimoX 会在你第一次使用时引导你下载安装。

## 从源码构建

需要：Flutter（stable）、Go 1.27+、Android SDK + NDK，Windows 上还需要 Visual Studio（C++ 桌面开发）。

```powershell
# 内核
pwsh core/build_android.ps1        # android/app/src/main/jniLibs/<abi>/libmimox_core.so
pwsh core/build_desktop.ps1        # build/core/mimox-core.exe、mimox-svc.exe
pwsh plugins/xray/build.ps1 -Android -Windows   # libxray.so、build/core/xray.exe

# 应用
flutter build apk --release --split-per-abi
flutter build windows --release    # build/windows/x64/runner/Release

# Windows 安装器（先构建 Windows 版）
powershell -ExecutionPolicy Bypass -File tools/build_installer.ps1   # dist/MimoX-<版本>-setup.exe
```

Windows 上请在不含中文等非 ASCII 字符的路径里构建（Android Gradle 插件不接受这样的路径）。

测试：`flutter test`，以及在 `core/` 里运行 `go test ./...`（Xray 的验收测试需要 `build/core/xray.exe`）。

README 里的截图和动图可以这样重新生成（演示模式使用临时数据和示例节点，不改系统代理，也不动你的 MimoX 服务）：

```powershell
build\windows\x64\runner\Release\mimox.exe --demo --tour <输出目录>
python tools/make_demo_gif.py <输出目录> docs/images/resize.gif
```

架构与开发入口：[架构设计书](docs/ARCHITECTURE.md) · [工程与代码规范](docs/architecture/coding-standards.md) · [实施路线与验收用例](docs/architecture/implementation.md)。产品行为见[功能规格](docs/SPEC.md)，历史进度见[里程碑文档](docs/)。

## 发布（应用内更新读取的内容）

1. 在 `pubspec.yaml`（`version: X.Y.Z+N`）和 `lib/app/version.dart`（`appVersion`）里写同一个版本号，有测试保证两者一致。
2. 按上面的步骤构建，文件命名为：
   - `MimoX-X.Y.Z-android-arm64-v8a.apk`、`…-android-armeabi-v7a.apk`、`…-android-x86_64.apk`；
   - `MimoX-X.Y.Z-windows-x64.zip`（Release 文件夹的内容）和 `MimoX-X.Y.Z-setup.exe`。
3. 在 GitHub 上创建标签为 `vX.Y.Z` 的 Release，正文写更新说明（会显示在应用的更新对话框里），附上以上文件。仓库需要是公开的：应用不登录读取 `releases/latest`。

应用会在连接后检查更新（通过自己的代理端口，最多每 6 小时一次，可以关闭），也可以在「设置 → 关于 → 检查更新」手动检查。Android 交给系统安装器安装；Windows 在退出后替换程序文件夹并启动新版本。可以跳过某个版本。

## 许可

GPL-3.0，见 [LICENSE](LICENSE)。

地球贴图：NASA Blue Marble / Black Marble（公有领域）；云层：Solar System Scope（CC BY 4.0）。进程代理使用的 Windows Packet Filter 驱动由 NT Kernel Resources 提供，用户自行安装，其用户态库 [ndisapi-go](https://github.com/wiresock/ndisapi-go) 为 MIT 许可。
