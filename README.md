<div align="center">

<img src="docs/images/icon.png" width="96" alt="MimoX">

# MimoX

**Flutter 代理客户端 · Android 使用 Rust Concord · Windows 保留 Go mihomo / Xray 路径**

地球主页 · 配置与节点库 · Android 独立核心进程

[当前界面](docs/UI.md) · [架构与开发](docs/ARCHITECTURE.md) · [上游项目](https://github.com/seweratian/mimox)

</div>

## 当前分支状态

本页按 **2026-12-08、实施基线提交 `ddefd9e`（含本轮节点库与玻璃界面调整）、应用 1.0.25+125** 的源码与构建配置核对。这里记录实现与构建入口，测试、视觉与平台验收以各自实际结果为准。应用版本以 [pubspec.yaml](pubspec.yaml) 和 [version.dart](lib/app/version.dart) 为准。

| 范围 | 当前实现与边界 |
| --- | --- |
| Android 核心 | Flutter UI → MethodChannel / Messenger → 独立 `:core` VpnService → JNI → Concord。当前 APK 工作流仅打包 Concord，不构建或附带 Go mihomo / Xray 核心。 |
| Android 核心制品 | [jniLibs](android/app/src/main/jniLibs) 提供 `arm64-v8a`、`x86_64` 的预编译 `libconcord.so`；JNI 桥由 CMake 编译。Concord 核心源码不在本仓库中，修改桥接与重编核心是两件事。 |
| Windows | [DesktopCore](lib/core_bridge/desktop_core.dart) 仍调用 Go `mimox-core.exe`，保留 Xray、系统代理、TUN、进程代理与托盘路径。Android 的 Concord 接入不代表 Windows 已迁移。 |
| 界面 | 当前固定地球模式，主导航为「地球／配置／设置」。旧仪表盘、代理页等代码仍有保留，不代表主导航提供这些入口。 |
| 内置融合分流 | 已接入应用侧的 [Dart 规则模板](lib/domain/rule_template.dart)，规则顺序参考 MyClash / myProxyRules，并生成配套 DNS 与地图出口配置。这条路径不需要执行 JS，也不需要给 Concord 内置脚本引擎。 |
| 规则来源 | 远程订阅与节点库默认使用应用内置「地图出口」分流，普通节点库卡片不再提供旧模板选择。旧库的模板值在生成时兼容为内置分流，原始资料保留；完整本地 YAML 可保留自身规则，借用规则仅限带规则的完整本地 YAML，并在「设置 → 高级设置 → 自定义规则 → 节点库分流」中管理。 |
| JS 覆写 | 独立 Rust QuickJS 沙箱与 Dart FFI 桥已由提交 `26418c6` 添加；但当前 Android 的配置生效入口在调用桥之前按 `isEmbedded()` 拒绝 JS 覆写，APK 工作流也不构建该库。这是产品入口与打包的现有缺口，不代表内置分流尚未实现。详见 [ConfigApplier](lib/app/config_applier.dart) 和 [脚本库说明](rust/mimox_script/README.md)。 |
| 架构文档 | [架构设计书](docs/ARCHITECTURE.md) 及契约包含上游基线和待实施设计。目标接口、共享 Go 状态机、迁移阶段与发布门槛，均不能据文档存在就视为已完成。 |

Android 服务源码还保留了缺少 Concord 时尝试旧 Go 核心的兼容分支；当前 [APK 工作流](.github/workflows/android-release.yml) 不提供旧核心，不能把该分支当成可用的自动回退。

## 主要体验

### 地球主页

- 地球可拖动、缩放，按地区展示主出口组中的节点，并在地区弹层选点。
- 主渲染使用 fragment shader 与昼／夜／云纹理；资源加载时显示基础球体，加载失败后回退到点阵地球。
- 地区识别结合节点名称、服务器地址 GeoIP 与主机解析结果；未知地区单列，不生成虚构位置。
- 连线起点使用系统地区与时区推测，只是示意位置，并非 GPS 或当前公网 IP 的实测定位。
- 当前地球模式使用深色空间主题；旧「标准／高级」模式不再作为用户可切换的界面模式。

渲染、交互与材质的源码入口见 [当前界面说明](docs/UI.md)。

### 配置与节点库

- 配置页集中管理当前配置、远程订阅和节点库，宽屏使用双列布局。节点库的「查看节点」统一浏览管理，订阅节点可拖入或通过菜单加入库。
- 分享链接与手动填写的节点确认后直接归库；完整本地 YAML 的原文、规则与 DNS 保留在库内「本地来源」，支持原文编辑和整份使用。已有资料不因入口调整而改变节点身份与当前配置。
- 配置生成、覆写、校验、启停、健康检查与失败恢复由 [ConfigApplier](lib/app/config_applier.dart) 和 [AppState](lib/app/app_state.dart) 编排。
- 节点能否运行以实际后端能力及核心校验结果为准。Android 不通过 Xray 插件自动补齐 Concord 不支持的组合。

### Android 运行与后台

- 最低 Android 8.0，使用 VpnService，支持分应用、绕过局域网与附加 HTTP 代理等设置。
- 核心在 `:core` 进程运行；UI 暂停时停止消费实时流量、日志与统计，轻量模式可退出 UI 并保留核心服务。
- 通知提供原生控制卡片、媒体卡片、普通网速通知三种方式；通知选点、快捷磁贴与开机入口由原生服务处理。系统权限与厂商后台限制仍影响实际行为。
- 已有连接／停止计时与空闲预准备路径；预准备构建配置和路由资料，不主动开启代理监听或 TUN。离线延迟测试会另行启动引擎，不能与预准备混为一谈。

## 从源码构建

### Android：当前 Concord 路径

构建环境以 [APK 工作流](.github/workflows/android-release.yml)、[Gradle 配置](android/app/build.gradle.kts) 和 [CMake 配置](android/app/src/main/cpp/CMakeLists.txt) 为准：APK 工作流固定 Flutter **3.50.1**、JDK **17**、NDK **27.0.12077973**，CMake **3.22.1**；Dart SDK 要求见 [pubspec.yaml](pubspec.yaml)。

在仓库根目录执行，ARM64 示例：

```sh
# 必须先具备目标 ABI 的预编译核心；Gradle 不会从 Rust 源码构建它。
test -f android/app/src/main/jniLibs/arm64-v8a/libconcord.so
flutter pub get
flutter build apk --release --target-platform android-arm64
```

x86_64 模拟器包将检查路径改为 `x86_64/libconcord.so`，构建参数改为 `--target-platform android-x64`。当前未提供 `armeabi-v7a` 的 Concord 制品；工作流输入项中有该选项不代表对应核心已就绪。不要用旧的全 ABI 命令推断每个 APK 都可运行。

本地 Gradle／CMake 即使缺少 Concord 库也可能完成编译，因此仅有 APK 构建成功不足以证明包含可运行核心。APK 工作流会先检查目标 ABI 的库；交付时还应核对 APK 中的 ABI、核心、共享 C++ 运行库及签名。

Android 这条构建路径不需要运行旧的 Go / Xray Android 构建脚本。构建不会自动生成独立脚本库；它的开发说明见 [mimox_script](rust/mimox_script/README.md)，当前 Android 产品路径仍不启用 JS 覆写。

签名配置读取本机、不入库的 `android/key.properties`。存在时使用指定密钥，否则 release 构建回退到 debug 签名；因此 `--release` 不等于正式分发签名。APK 工作流从仓库 Secrets 注入签名材料，升级兼容性仍须核对实际签名。

### Windows：保留的 Go 路径

需要 Windows、Visual Studio C++ 桌面工具链、Flutter，以及满足 [Go 模块](core/go.mod) 要求的 Go 工具链。现有构建入口为：

```powershell
pwsh -File core/build_desktop.ps1
pwsh -File plugins/xray/build.ps1 -Windows
flutter build windows --release
pwsh -File tools/build_installer.ps1
```

Windows 的系统代理、受限服务、TUN、Windows Packet Filter 进程代理和安装器仍属于桌面路径，须在 Windows 分别验收。Android APK 工作流不证明桌面制品可用。

## 验证入口

[普通 CI](.github/workflows/ci.yml) 与 [Android APK 工作流](.github/workflows/android-release.yml) 是两套入口：前者包含 Go 检查、Flutter 分析／测试、Android Kotlin 编译；后者负责选定 ABI 的 Concord APK 打包。本文不把「CI 中配置了命令」写成「命令已经通过」。

常用命令：

```sh
flutter pub get
flutter analyze
flutter test
```

仅需准备 Android wrapper 与本机配置时，普通 CI 使用 `flutter build apk --debug --config-only`，再在 Android 目录运行 Gradle 编译任务。更多分平台命令、真实核心与设备验证条件见 [工程与代码规范](docs/architecture/coding-standards.md)。

## 制品、截图与应用内更新

当前 Android APK 从本分支的「Android Release APK」工作流 artifact 获取，或按上文在本地构建。上游 [seweratian/mimox Releases](https://github.com/seweratian/mimox/releases) 的包、截图和功能介绍不能作为本分支 Concord 制品的验收证据。

[version.dart](lib/app/version.dart) 中的 `updateRepo` 目前仍指向 `seweratian/mimox`。应用内更新读取的是这个上游仓库，尚不能把它视为本分支定制 APK 的发布／升级渠道。准备分发时须同步核对版本号、仓库、标签、资产名和签名；修改文档不会改变该更新地址。

[文档图片](docs/images) 包含上游演示界面的历史素材，不作为当前导航、主题或核心能力的截图。`--demo` / `--tour` 是演示入口，不能用示例节点、示例延迟替代真实网络验证。

## 开发文档与源码入口

| 要了解什么 | 入口 |
| --- | --- |
| 当前界面、地球渲染、动效与材质 | [当前界面说明](docs/UI.md) |
| 启动、前后台、连接、配置切换 | [main](lib/main.dart)、[AppState](lib/app/app_state.dart)、[ConfigApplier](lib/app/config_applier.dart) |
| Android 桥接、VPN 与 Concord RPC | [AndroidCore](lib/core_bridge/android_core.dart)、[CoreVpnService](android/app/src/main/kotlin/io/github/seweratian/mimox/core/CoreVpnService.kt)、[ConcordHost](android/app/src/main/kotlin/io/github/seweratian/mimox/core/ConcordHost.kt)、[JNI 桥](android/app/src/main/cpp/concord_host.c) |
| 数据、节点身份与配置生成 | [ProfileRepo](lib/data/profile_repo.dart)、[数据库](lib/data/db.dart)、[生成器](lib/domain/generator.dart) |
| 目标架构与迁移约束 | [架构设计书](docs/ARCHITECTURE.md)、[运行时契约](docs/architecture/runtime-contract.md)、[资料契约](docs/architecture/data-contract.md)、[实施路线](docs/architecture/implementation.md) |
| 产品规格与历史决定 | [产品规格](docs/SPEC.md)；其中旧版本条目须结合开头的现状说明阅读 |
| 工程检查、构建、发布 | [工程与代码规范](docs/architecture/coding-standards.md) |

[第一版架构](docs/ARCHITECTURE-v1.md) 与 M0—M6 产品里程碑用于追溯上游实现历史；架构实施路线中的 M0—M6 则是另一套迁移编号，均不代表当前工作已全部完成。

## 许可

GPL-3.0，见 [LICENSE](LICENSE)。本分支基于 [seweratian/mimox](https://github.com/seweratian/mimox) 修改。

地球贴图与署名见 [贴图说明](assets/earth/README.md)。Windows Packet Filter 驱动由用户自行安装；其用户态库 [ndisapi-go](https://github.com/wiresock/ndisapi-go) 为 MIT 许可。
