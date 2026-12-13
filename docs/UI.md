# 当前界面与源码入口

**核对版本：1.0.26+127。** 本页描述源码现状；测试与设备验收分别记录，不能仅据源码认定视觉和性能已验收。旧里程碑中的界面方案保留作历史背景，不能直接当作当前产品入口。

## 启动、模式与导航

[main](../lib/main.dart) 打开 AppState，通过 Riverpod 注入界面，然后进入 [HomeShell](../lib/ui/shell.dart)。当前 [AppSettings.uiMode](../lib/app/settings.dart) 固定返回 `UiMode.earth`，主导航只有「地球／配置／设置」。旧「标准／高级」枚举和相关页面代码仍保留，但当前没有用户切换这些模式的入口；代理页也未列入主导航。

导航形态由 [shell](../lib/ui/shell.dart) 决定：

| 窗口条件 | 导航形态 |
| --- | --- |
| 宽度 ≥900 | 宽侧栏 |
| 宽度 <900，且横屏或宽度 ≥560 | 窄导航轨 |
| 其他 | 浮动底栏 |

当前地球模式让应用使用深色空间主题，见 [MaterialApp 主题配置](../lib/main.dart) 与 [主题定义](../lib/ui/theme.dart)。不能从保留的浅色主题代码推断当前用户可以切到浅色界面。

## 地球主页

页面编排在 [EarthPage](../lib/ui/earth/earth_page.dart)，渲染与手势在 [Globe](../lib/ui/earth/globe.dart)。

- 页面将主出口组可达的叶子节点按地区汇总，展示地区地标和节点列表；选点后聚焦对应地区。
- 节点地区优先按名称识别，再结合服务器地址的 GeoIP 与主机解析结果兜底。不能识别时归入「未识别地区」，不会伪造实测坐标。
- 连线起点由系统地区／语言与时区推测，属于示意位置，不是 GPS 或当前公网 IP 的实测定位。
- 主渲染通过 CustomPaint 调用 [fragment shader](../shaders/earth.frag)，使用 [地球纹理](../assets/earth/README.md)。资源加载期间绘制基础球体，失败后回退到点阵绘制；[手工陆地轮廓](../lib/ui/earth/world_land.dart) 仍服务于回退路径。
- 拖动、缩放、惯性、空闲旋转与出口弧线由地球组件管理。[main](../lib/main.dart) 会预加载 shader 与纹理。
- 右上角的短玻璃胶囊显示当前配置，长名称省略；按下时从胶囊原地展开 [配置选择面板](../lib/ui/profile_picker.dart)。它和启动球绘制在地球上方，缩放不会遮挡。顶部 [渐进模糊](../lib/ui/earth/earth_top_blur.dart) 使用 FlowCat 的安全区渐隐曲线。
- 手机竖屏的启动球左侧显示实时上传／下载，右侧是独立的本次流量卡片与 [IP 测试按钮](../lib/ui/earth/ip_test_button.dart)。启动球与读数面板可轻拖，松手回位，拖动不启停连接。启动中的反馈在按钮内显示，顶部不另设进度条。
- IP 面板从按钮原地展开，仅打开或手动刷新时向 `ipwho.is` 查询。结果只代表该请求，不代表所有应用的出口。已连接时通过本地混合代理查询；失败时不自动改走直连。查询结果不写入本地存储。

地球页面还负责连接控件、出口信息和地区弹层。有关地图、地球及弹层的视觉调整，应同时核对页面布局、渲染回退、手势和实际订阅状态。

## 配置与设置

[配置页](../lib/ui/profiles_page.dart) 展示当前配置、远程「订阅」与节点库；宽屏使用双列。节点库的「查看节点」面板统一提供搜索、详情、编辑与排序，不再跳转到重复的「全部自建节点」页面，也不显示向自己投放节点的区域。订阅节点面板保留拖入节点库和菜单加入操作，同一来源的节点只追加一次。配置页按 AppState 的 `dataRevision` 刷新数据缓存，避免每次流量通知都重新查询资料。

独立节点导入和手动填写成功后直接加入节点库。完整本地 YAML 从节点库导入，其原文、规则、DNS、组与来源身份保留在「本地来源」中，可编辑原文或整份使用；节点通过引用加入库。已有本地来源保留原节点 ID、成员关系和当前激活，不因展示归类而自动改变运行中的节点库。配置选择器把本地来源归到节点库分区。

[设置页](../lib/ui/settings_page.dart) 是分组索引，进入网络与接管、Android VPN、订阅、外观、高级设置、备份与关于等子页。具体入口仍受平台条件限制。

节点库默认显示「应用内置分流」，卡片提供添加、挑选、查看节点与已有资料的「本地来源」入口，不再给出旧规则模板菜单。旧库的模板记录在生成时按应用分流解释，不改节点、成员及用户规则；完整本地 YAML 的规则借用保留在「设置 → 高级设置 → 自定义规则 → 节点库分流」。单条自定义规则从该高级规则页管理，整份使用本地来源时继续使用自己的规则。

高级设置中的布尔项也使用普通两态开关，颜色只区分开与关；未手动设置时从当前生成配置解析继承值，读取失败显示明确状态。点击只写布尔值，长按或「全部恢复默认」单独恢复继承，不再按默认／开／关循环。

[代理页](../lib/ui/proxies_page.dart)、旧仪表盘、连接、规则、日志和工具页面仍有实现。是否对用户可达，应沿真实导航与调用入口确认，不能仅凭文件存在就写成当前主功能。

## 材质、组件与动效

| 职责 | 当前入口 |
| --- | --- |
| Material 主题、空间配色与配色方案 | [theme](../lib/ui/theme.dart)、[palettes](../lib/ui/palettes.dart) |
| Prism 主题适配、全局液态玻璃宿主 | [PrismBridge](../lib/ui/prism_bridge.dart)、[应用 builder](../lib/main.dart) |
| 浮动导航与共用分段选择 | [导航 dock](../lib/ui/dock/navigation_dock.dart)、[glass](../lib/ui/glass.dart) |
| 卡片、列表项与页面共用控件 | [prism_tiles](../lib/ui/prism_tiles.dart)、[widgets](../lib/ui/widgets.dart)、各页面中的 Prism 组件 |
| 页面顶端模糊、首项留白和键盘焦点避让 | [page_chrome](../lib/ui/page_chrome.dart)、[玻璃返回顶栏](../lib/ui/prism_bar.dart) |
| 节点表单与按钮展开的玻璃面板 | [node_builder_page](../lib/ui/node_builder_page.dart)、[profile_panels](../lib/ui/profile_panels.dart)、[capsule popup](../lib/ui/capsule/popup.dart) |
| Tab 过渡与页面保留 | [shell 中的 TabStack](../lib/ui/shell.dart) |

Material 与 Prism 组件并存，不再是「所有卡片都基于 Panel」。Tab 切换包含 300 ms 的淡出淡入、位移与轻微缩放；已访问页面保留，离开当前页时暂停该页自身的动画，外层过渡继续。配置页另有卡片依次淡入上移。

[GlassSurface](../lib/ui/glass.dart) 的局部模糊与 Prism 的全局液态玻璃宿主是不同实现。设置开关由玻璃轨道和原生 Switch 交互组合，保持开／关、拖动、键盘、禁用与单一语义焦点；高级设置恢复默认的长按入口不变。配置、设置及可达的普通子页让内容在顶部局部渐变模糊下滚动，标题与玻璃返回按钮保持清晰；首项留白位于滚动视图内部。长列表面板按滚动余量显示轻量边缘过渡，固定底部操作附近仅加窄范围模糊。相机和地球不使用普通页面顶栏覆盖层。

[填写节点参数](../lib/ui/node_builder_page.dart) 采用同一套玻璃选择器、开关与提交按钮；写入失败保留输入和错误，持久化成功才返回。修改材质时应确认实际控件使用哪一路径，再做对应设备验证。

## Windows 窗口

Windows 已有 [自绘标题区域](../lib/ui/desktop_frame.dart)、[托盘与窗口生命周期](../lib/app/desktop_shell.dart) 和 [小窗口简洁面板](../lib/ui/compact_home.dart)。原文「仍使用系统标题栏、没有托盘」已不符合当前源码；这些桌面功能也不能作为 Android 行为说明。

## 状态与验证边界

页面通过 [providers](../lib/app/providers.dart) 订阅 AppState 与设置；[AppState](../lib/app/app_state.dart) 在 UI 进入后台时暂停实时流量、日志和统计，Android 轻量模式可退出 UI 并保留独立核心进程。

UI 测试入口见 [界面测试](../test/ui)，但测试文件存在不代表已经运行。视觉或动效变更应从真实页面入口核对布局、手势、首帧、主题与资源回退，并记录设备、构建版本和实际验证结果；演示图片不能替代本分支的运行证据。
