# 实施路线与验收矩阵

本路线从仓库提交 `f6e2cd9` 出发。M0—M6 是本轮架构迁移编号，和旧版产品里程碑文档分开编号。初始状态均为待实施。代码规范中的未来发布门槛在相应切片中补齐，文档提交本身不构成验收。

## 第一张任务卡　M1-WIN-01

**用户故事**　Windows 用户已运行配置 A，从页面切到 B。若 B 失败，他要知道现在到底使用哪份配置和哪些接管方式。

- **先读**　[现有应用编排](../../lib/app/app_state.dart)、[配置生效与回滚](../../lib/app/config_applier.dart)、[运行时契约](runtime-contract.md)。追踪 `_switchTo → _apply → ConfigApplier.apply` 的正常、异常与冷启动三条路径。
- **先建用例**　创建 A、B、C 三份可辨认配置。A 正在服务，C 在数据库有时间更新的历史成功记录。让 B 热载失败，记录实际发出的重载目标。再让恢复 A 失败，断言 UI 与实际资源事实一致。样本使用临时数据库、私有目录与可控制内核结果。
- **实现范围**　在旧通路内记录切换前的活跃部署证据、检查恢复结果、提供可区分核心／接管状态的只读投影。无证据时返回未知并对账。保留旧数据兼容读取。避免在这个工单中搬移整个 AppState 或引入新守护进程。
- **入口验收**　让现有配置选择入口驱动上述用例。验证正常切换、失败恢复、恢复也失败、无前态首次启动，以及驱动未就绪但本机代理可用。测试覆盖提交动作与界面投影，数据库状态只是旁证。
- **完成证据**　提交失败样例、修改后实跑测试结果、跨文件变更清单、一个可复现的失败回执及兼容说明。未具备真实驱动条件时，记录模拟验证范围，将真机／VM 项保留为待验证。

## M2 第一张任务卡　M2-PLAN-01

M2 的范围（D1—D3）拆成三个切片：**M2-PLAN-01** 冻结编译输入与语义计划（D2：DATA-03、DATA-04），**M2-CAT-01** 资料修订与刷新序号（D1：DATA-01、DATA-02），**M2-ENG-01** 后端能力与不可用原因（D3：DATA-05）。本卡只做第一片。

**用户故事**　用户切换或编辑配置时，部署到内核的配置正是对一份冻结输入编译出的结果；同一输入反复编译（端口、凭证变化，覆写里写了受管字段）得到同一个语义计划；有脚本覆写时，预览与部署用的是脚本运行一次的同一份输出。

- **先读**　[配置生效](../../lib/app/config_applier.dart) 的 `build`、[生成器](../../lib/domain/generator.dart) 的 `generateConfig`／`managedLayer`／`finalizeConfig`、[覆写](../../lib/domain/overrides.dart)、[资料契约 §3](data-contract.md)。
- **实现范围**　旧路径照常生成并部署。在 `build` 中冻结旧路径实际使用的输入（深拷贝与摘要），把每一次真实脚本调用按次序录成一条记录（序号、输入指纹、输出；同一脚本同一输入的两次调用是两条记录）；影子编译用冻结输入重跑一遍，每次重放都是从第一条开始、有独立游标的会话，调用的次序或输入与记录不符即 `TapeMiss`，不运行脚本；两边各自抽取语义计划：对象键规范化、列表保持次序，运行绑定（本机端口、局域网认证、Xray 本地端点与账号）按白名单路径换成类型化槽位，得到 `planId`（摘要含计划格式、生成器版本、后端兼容版本与计划体）与单独校验的绑定。后端兼容版本是编译期标识 `mihomo/v1.19.34+xray-core/v1.260327.0`，取自 `core/go.mod` 与 `plugins/xray/go.mod` 的锁定版本，测试保证三者一致；它不是 D3 的能力注册表，也不是运行中内核报告的版本（后者属于物化）。比较两边的 `planId`、绑定与「计划＋绑定→配置」的还原；再用另一组绑定编译一次（冻结输入里受管设置只有一份，有无覆写都用它），计划不变且每个受检绑定确实变了才算证明不依赖绑定，没变的绑定列为 `unperturbed`，不报通过；脚本能看到运行绑定时整份配置标为兼容路径，不做重绑定。差异只报告路径，不含值。配置自身名为 `x-mimox-slot` 的键在计划中转义，不会被当成槽位。报告分开计划一致（`planConsistent`）与绑定有效（`bindingsValid`：局域网认证须为 `用户:密码` 列表且两段非空；未定位的绑定列入 `unbound`），两者都成立且独立性已证明或有兼容理由才算通过（`agrees`）。计划一致要求两边都编译成功（两个空 `planId` 不算同一计划）且重放了全部录下的调用；两边都失败时按失败层与错误指纹（错误文本的摘要，不进报告）比较，相同记为 `failedAlike`，仍不算通过。冻结、录制、启动比较任一环节出错都只成为报告的错误。影子编译与比较在另一个 isolate 上运行，部署不等它。新 isolate 不继承 `L10n.english`，界面语言作为数据随任务传递：与 `generateConfig` 同一同步步骤冻结的生成语言，以及旧路径结果落定（最后一次脚本调用之后）时的语言；影子在前者中生成、在后者中写覆写与终检错误，比较结束后恢复调用方的语言；主 isolate 只做冻结（2000 节点、5001 条规则约 8 ms）。比较失败或出错都不影响部署；开关可关闭影子比较。连接时 attach／离线分组的重建不做比较（`compare: false`）。
- **不做**　不改数据库 schema、不改部署写入者、不替换旧生成器、不改变预览／部署的用户可见结果。唯一的旧路径改动：同类型同优先级的覆写按存储次序排序（原先 `List.sort` 超过 32 项时不稳定，次序无定义）。
- **入口验收**　从真实的 `ConfigApplier.build`／`apply` 入口驱动：普通配置、含 Xray 节点、含 visual／merge／script 覆写（脚本只运行一次）、脚本＋Xray 兼容路径、attach／离线分组不比较、关闭影子比较、影子各环节故障注入不影响部署。DATA-03、DATA-04 的固定样本在纯函数层断言。
- **完成证据**　影子比较结果（`ShadowReport`）完成后异步写入该次部署尝试的 `planId`；测试列表、实跑结果、跳过项、回退动作（关闭影子比较）。

## M2 第二张任务卡　M2-CAT-01

本卡做 M2 的第二片（D1：DATA-01、DATA-02），与 M2-PLAN-01 相同的迁移方式：旧刷新事务照常写入，新规则以影子判定并比较，不改写入者。M2-ENG-01 不在本卡。

**用户故事**　用户手动刷新与后台自动刷新同一订阅、刷新途中编辑节点或修改订阅地址、恢复备份时，只有最新受理且仍然有效的刷新可以提交，失效的下载结果不能覆盖较新的资料；订阅重命名、相似节点、被借用节点下架、跨来源同名时，节点 ID、用户补丁、顺序、固定选择与手选引擎保持，有歧义的留待复核。

- **先读**　[资料仓库](../../lib/data/profile_repo.dart) 的 `refreshSubscription`／`applySubscriptionContent`、[节点匹配](../../lib/domain/node_identity.dart)、[应用状态](../../lib/app/app_state.dart) 的 `updateSubscription`／`runAutoUpdate`、[资料契约 §2 并发刷新](data-contract.md)。
- **实现范围**　纯函数层 `CatalogLedger`：每来源刷新序号在受理时（任何异步操作之前）预留，读到快照后才生效，快照失败的预留不取代任何刷新；一次刷新只读一次资料：HTTP 请求与票据都取自同一个读事务里的同一行，票据记录受理时的世代、请求的带键摘要（进程内随机密钥的 HMAC，覆盖类型、URL、User-Agent、经代理更新与实际代理目标，不存 URL 本身；实际代理目标与传给 HTTP 客户端的值同源：经代理更新时为调用方只读回调给出的当前代理地址，否则为空；直接 apply 不下载，代理目标为空）与同一快照的资料修订；提交时按「世代 → 来源（删除，或按提交时的资料与当前代理目标重算的请求摘要变化）→ 序号 → 资料修订」给出判定：可提交、世代失效、来源已变、已被较新刷新取代、修订已变需从新快照重验。资料修订首期由业务数据的内容摘要给出，包括节点匹配读取的全部数据（节点、固定选择 `selections`、分组追加、节点库选取、节点内的 `dialer-proxy` 引用），在调用方的事务快照内计算（不含 `last_updated_at`、`last_error`、流量信息、启用标记、排序、测速结果等遥测与展示字段），不改 schema。刷新提交前在写事务外从同一读快照预演身份匹配与新节点 ID（按 `sqlite_sequence` 推算），与旧事务内的实际匹配和实际 ID 比较。每次刷新留下影子记录（来源、序号、判定、旧路径结果、身份比较），状态分为一致、不一致、未进入判定、影子出错四种；记录与错误文本（只记阶段与异常类型）不含节点凭证、订阅地址或 User-Agent。任何影子专属阶段（快照前、取票、预演、判定）出错都不影响刷新，快照或取票失败时仍读取资料并照常请求，只计入 `unobservedRefreshes`；`ProfileRepo.shadowCatalog` 可关闭。
- **不做**　不改数据库 schema 与迁移、不改旧刷新事务的写入与校验、不改节点匹配规则、不持久化世代与序号（M5 条件写入时再定）、不开始 M2-ENG-01。
- **入口验收**　从真实入口驱动：本机 HTTP 服务器提供订阅，`refreshSubscription` 并发 A、B（B 先提交、A 最后返回）、期间修改 URL 或请求选项、恢复备份（`invalidateInFlight`）、刷新途中编辑节点补丁；`AppState.updateSubscription` 与 `runAutoUpdate` 同时刷新同一订阅。DATA-02 样本：订阅重命名、相似节点冲突（待复核）、被借用／被选中节点下架、跨来源同名，断言旧 ID、补丁、顺序、固定选择与手选引擎。
- **完成证据**　影子记录与判定、旧路径与新规则不一致之处的清单（作为替换刷新事务前要处理的问题）、测试列表、实跑结果、跳过项、回退动作（关闭影子判定）。

## M2 第三张任务卡　M2-ENG-01

本卡做 M2 的第三片（D3：DATA-05）。与前两片不同，这里修的是生产路径上的错误（手选引擎被静默替换、插件缺失预检通过、端口冲突无法定位），所以直接改旧路径，不做影子；schema、迁移、M2-PLAN-01 与 M2-CAT-01 的代码不动。

**用户故事**　用户把节点锁定在 mihomo 或 Xray 上，之后改了参数、刷新了订阅、换了一台没有 Xray 插件的机器，或者本机端口被别的程序占了：MimoX 不偷偷换引擎、不把 Xray 节点当直连或交给 mihomo 跑，而是在部署前说清哪个后端、哪个节点或端口、哪个字段不行，以及用户该怎么做；正在运行的旧配置继续服务，资料（引擎选择、mihomo 规格、Xray 出站、用户补丁、固定选择）不变。自动引擎只在静态能力与运行时证据都允许时才选 Xray。

- **先读**　[资料仓库](../../lib/data/profile_repo.dart) 的 `runsOnXray`／`xrayToRun`／`_xrayForEdits`／`_genNode`／`buildGenInput`、[生成器](../../lib/domain/generator.dart) 的 `generateConfig`、[配置生效](../../lib/app/config_applier.dart) 的 `apply`、[自动引擎](../../lib/app/auto_engine.dart)、[Xray 端口](../../lib/app/xray_ports.dart)、[节点草稿](../../lib/domain/node_builder.dart) 的 `mihomoBlocker`／`xrayBlocker`／`recommended` 与[新建节点页](../../lib/ui/node_builder_page.dart) 的 `_engineNow`、[engine](../../core/engine/engine.go) 的 `ValidateWithXray`／`Start`／`Reload`、[Xray 监督](../../core/xrayplug/xrayplug.go) 的 `ValidateWithBinary`／`Apply`／`spawnProcess`、[WireGuard 双栈](../../core/engine/wg_dualstack.go) 与 [wgbridge](../../core/wgbridge/bridge.go)、[资料契约 §3 引擎扩展](data-contract.md)、SPEC §3.10、§6.4。
- **现有实现与根因**　①链路 `ProfileRepo._genNode → GenNode.xray → generateConfig → ConfigApplier.apply → core` 中，节点是否交给 Xray 只看 `runsOnXray`：手选 `xray` 而 `_xrayForEdits` 为空（补丁加了链式代理、改成 Xray 无法表达的组合）时返回 false，`GenNode.xray` 为空，生成器把它当 mihomo 原生节点输出；手选 `mihomo` 的 Xray-only 节点（没有 mihomo 规格）`runsOnXray` 直接返回 true，交给 Xray。两种都静默违背手选。②新建节点页 `_engineNow` 在手选引擎失去兼容后退回 `recommended`，单选项消失，保存时写成 `auto`。③`xrayplug.ValidateWithBinary` 在二进制不存在时返回 nil，而 `Supervisor.Apply` 返回 `ErrNoBinary`：部署前的内核检查通过，启动时才失败。④`XrayPorts.forNodes` 绑定随机端口、读出、关闭，端点在整个进程生命周期内复用；`spawnProcess` 用「能连上端口」判断就绪，别的程序占着该端口时会被当成 Xray 已就绪。新进程启动失败而恢复旧进程也失败时，`Apply` 只返回第一个错误。⑤自动引擎回退 `tryOnXray` 的异常分支用空 catch 吞掉回滚与重新部署失败。⑥单 peer WireGuard 原型（`core/wgcore` + `core/wgbridge`）只被自己的测试引用，没有进入 `mimox-core` 或 Android 核心的依赖图；生产中的 `wg_dualstack.go` 是包装 mihomo 原生 WireGuard 的双栈端点故障转移，属于现有生产行为，不是原型，本卡不改。⑦mihomo 自己的本机监听（mixed-port 等）绑定失败不会让 `hub.ApplyConfig` 返回错误，健康检查也用「能连上 mixed-port」判断，被别的程序占用时同样会误判；这需要改 mihomo 监听的证据来源，记为后续任务，本卡只在诊断模型里区分资源类型。
- **模块边界**　静态能力：`NodeDraft.mihomoBlocker`／`xrayBlocker`（新建草稿）与 `canRunOnXray`／`_xrayForEdits`（已存节点）是仅有的协议兼容事实来源，不另建矩阵；新增的 `engineRun` 只把「静态能力 × 运行时可用性 × 用户引擎选择」合成一个决定。运行时可用性：只来自内核的真实检查（插件是否存在、`xray -test`、端口能否监听、进程是否起来），经稳定错误码回到 Dart，不在 Dart 里复制插件定位或端口规则。用户选择：`nodes.engine` 原样保存，诊断与运行时状态从不写回资料。后端声明 `Backend`（mihomo、Xray 插件、单 peer WireGuard 原型）只写有实现与测试为证的能力。
- **接口设计**　Dart：`lib/domain/engine_capability.dart` 定义 `Backend`（可路由、可出站、可校验、可热载、实验性）、`EngineIssue`（后端、阶段 static／preflight／start、稳定代码 `engine_unsupported`／`plugin_missing`／`local_port_unavailable`／`outbound_invalid`、节点 ID、资源、字段路径、可否重试，文案与用户动作经 `tr`）与内核错误前缀解析 `coreFailureCode`；`ProfileRepo.engineRun(node, xrayPlugin:)` 返回 mihomo、Xray（出站）或不可用（`EngineIssue`）；`GenNode.unavailable`、`GenResult.engineIssues`；`ApplyOutcome.issues`；`NodeDraft.blockerFor`／`problemFor`。Go：`xrayplug.ErrOutboundInvalid`、`xrayplug.PortUnavailableError{Addr}`、`xrayplug.RestoreError`；`engine.CodedError{Code}`，错误文本以 `[code] ` 开头，桌面 CLI 与 Android JNI 原样传回，无需改 Kotlin 协议；`ValidateWithXray` 先做全部静态检查，最后才确认插件存在并运行 `xray -test`，因此 `plugin_missing` 只在静态检查都通过后出现。
- **迁移方式**　直接替换旧判断：`runsOnXray` 改为 `engineRun` 的投影（界面标签、自动引擎沿用）；手选不可用的节点在生成阶段报错，部署失败，旧配置继续服务。`ConfigApplier.apply` 在内核检查返回 `plugin_missing` 时以「插件不可用」重建一次：自动引擎的节点改由 mihomo 运行，手选 Xray 与 Xray-only 节点给出逐节点诊断；该事实记为 `xrayPluginMissing`，自动回退不再把节点挪到 Xray。订阅刷新的内容检查只问静态问题：按节点能静态运行的引擎生成（不因手选不可用拒绝刷新），内核检查的 `plugin_missing` 不算内容错误。Xray 启动前在 Go 里对新端口（不含当前进程已持有的）做一次监听检查，失败给出 `PortUnavailableError` 且不停止旧进程；就绪后再确认进程仍在运行。
- **兼容策略**　`nodes.engine` 的四种值与含义不变（`auto`、`auto:xray`、`mihomo`、`xray`）；数据库、备份、订阅导入格式不变；有插件的机器上，原本能运行的配置生成结果不变（`node_builder_test` 全组合矩阵保留）。内核错误多一个 `[code] ` 前缀，旧 Dart 只把它当文本显示。新建节点页在两引擎都可用时保存结果不变（选中推荐项仍存为 `auto`）。
- **不做**　不改 schema 与迁移、不改 M2-PLAN-01 与 M2-CAT-01、不改 mihomo 源码与依赖版本、不改 go.mod、不重写 Xray 监督器、不改 WireGuard 核心、不建通用插件框架或引擎管理器、不做版本不匹配检测（当前插件没有可核对的版本握手，作为未实现能力登记）、不改 mihomo 本机监听的健康证据（根因⑦，后续任务）、不开始 M3。
- **入口验收**　生成器与 `ConfigApplier` 入口：mihomo 原生节点、Xray-only 节点、插件缺失时 Xray-only 预检失败而纯 mihomo 配置正常、手选 Xray 改成不支持的组合明确失败且不走 mihomo、手选 mihomo 的 Xray-only 节点明确失败、自动引擎两者皆可时按 `xrayPreferred`、插件缺失时自动引擎改用 mihomo、Xray-only 节点不变成直连或 mihomo 节点；新建节点页保留失效的手选并拒绝保存；失败后数据库中的引擎、mihomo 规格、Xray 出站、补丁与固定选择逐项不变。Go：插件缺失（`errors.Is ErrNoBinary`）、不需要 Xray 的配置不受影响、端口被占用（`errors.As PortUnavailableError`，旧进程未停）、启动与恢复同时失败（两个错误都在）、单 peer 原型不在生产依赖图中。真实 Xray 二进制验收（`TestXrayAcceptance`）与无插件测试分开记录。
- **故障注入**　内核检查返回 `plugin_missing`、热载返回 `local_port_unavailable` 后旧部署恢复、热载与恢复都失败；自动回退中途设置引擎或重新部署抛错时，主错误与回滚错误都保留。
- **回退**　回退本切片的提交即可，数据不需迁移（没有写入新字段）。

## 顺序、门槛与回退

| 阶段 | 交付面及前置 | 合入／放量证据 | 回退动作 |
| --- | --- | --- | --- |
| M0 建立基线 | 从干净检出锁定行为样本、制品准备、日志与设备矩阵。可与首个回归测试并行 | CI 区分 passed、skipped、unavailable；可独立重放 A/B/C 与原代理样例 | 观测与夹具不改变运行行为 |
| M1 显式运行事实 | 执行 M1-WIN-01，再补 Windows 代理所有权与外部修改对账 | R1—R3。新老读模型影子比对只读；每次操作只有旧执行路径写系统资源 | 切回旧展示；保留对外部改动的保护。未清理操作交由原执行者完成 |
| M2 资料和计划快照 | 冻结编译输入与依赖版本，做新旧语义对比。可与 M1 独立开发 | D1—D3。只跑一次有副作用或非确定性脚本；对同一冻结结果比较 | 关闭影子比较，仍由既有路径部署 |
| M3 单一用户态宿主 | M1/M2 通过后先切 Windows 普通代理。命令幂等、快照、真实系统回读都由同一执行者对账 | R1—R4。切换点记录实际所有者、部署版本及回退兼容性；证明不会双写 | 停止接收新写，排空或补偿，核对资源后交还旧实现 |
| M4 平台接管 | 分别迁移 Windows 特权模式与 Android 前台、后台入口。旧服务能力使链路可预测 | R4—R7。每个平台独立放量；驱动缺失、授权拒绝与撤销均有可观察结果 | 按平台和模式撤回；归还捕获资源，保留原生授权语义 |
| M5 数据提交与恢复 | 引入修订条件写、归档导出快照、跨进程恢复栅栏，逐片切换读写 | D1—D4。恢复中断、备份导出与刷新并行、历史库／历史包往返通过 | 保留原数据和回退工具至验证完成；schema 超出旧程序能力时恢复迁移前副本 |
| M6 删除旧路径与发布验证 | 完成迁移的模块移除旧写入口、替换 UI 的表／控制器直连，建立分平台制品与发布门槛 | Q1—Q3；源码证据、测试矩阵、回退演练与制品版本匹配 | 兼容窗口内按切片切回；删旧字段前须具备可验证的离线恢复方案 |

阶段可以拆小 PR。文档编排顺序不意味着一个模型要在一次提交中完成整表。阶段的测试随第一项受影响改动加入，放量门槛不推迟到最后才检查。

## 验收索引

| ID | 注入或触发 | 观测点 |
| --- | --- | --- |
| R1 | A 活跃、C 更新、B 失败；再注入 A 恢复失败 | 实际执行目标为 A；双重失败可见；冷连无前态时不加载 C |
| R2 | 核心健康、指定驱动缺失；指定组被删 | 现行兼容路径保留局部可用性；接管范围真实，组缺失按既有 REJECT |
| R3 | 原代理包含 PAC；接管后其他程序修改了设置；中间终止进程 | 重启依据持久回执确认所有权，保留外部修改，无法确认时不给出已恢复结论 |
| R4 | 同一命令重试、响应丢失、旧实例 ACK、事件游标断档、旧服务握手 | 不重复施加副作用，过期消息不起作用，重读快照，按能力降级 |
| R5 | Xray 候选改变同时发生需重建 VPN 的拓扑改变 | 无副作用预检先报告需重建；插件、内核与接管分项可核实 |
| R6 | Android UI 退出后卡片选点，页面重新附着；系统撤权后迟到的启动响应 | 保留合法选择、不多一次 reload、撤权优先且 FD 只交接／释放一次 |
| R7 | Windows 旧服务、服务重启、两登录会话竞争、机器资源仍在使用 | 确认执行者和冲突，普通模式保持可用；不跨用户静默夺取捕获权 |
| D1 | 订阅重命名、歧义、已下架节点仍被引用、刷新时用户编辑 | ID 与补丁正确；歧义待复核；失效输入无法覆盖新编辑 |
| D2 | 同一计划反复编译，端口和凭证变化；原始覆写含受管字段 | 有效语义可比较，规则顺序固定，运行绑定单独验证 |
| D3 | mihomo 原生、Xray-only、手动锁定、单 peer 原型和不支持的组合 | 手动选择保留，后端能解释不可用原因，原型不悄悄接替生产路径 |
| D4 | schema 1—6 夹具、旧加密包、缺原文、导出中刷新、恢复中杀进程、卡片冷启动 | 升级／拒绝行为明确，引用和文件同世代，旧任务与旧后台计划均失效 |
| Q1 | 真实内核与 Xray 制品齐备 | 必跑集合零跳过；Go 新包、Flutter 平台条件和本机二进制均有记录 |
| Q2 | 发布包安装、同签名覆盖升级、普通／提权部分版本错配、回退 | 制品可追溯，旧资料能恢复，调试签名包与分发包可区分 |
| Q3 | 页面后台、节点列表与日志容量增长，多语言及紧凑视图 | 状态投影一致、缓冲有界；采集首屏／切换／内存基线；键盘与屏幕阅读器可识别实际模式 |

资料验收 D1 对应数据契约的 DATA-01、DATA-02；D2 对应 DATA-03、DATA-04；D3 对应 DATA-05 及引擎扩展夹具；D4 对应 DATA-06 至 DATA-08。

## 每个实现 PR 的交接字段

写明切片 ID、用户入口、基线版本、变更的写入者、失败样例、兼容的最旧数据／协议、实际命令及结果、跳过原因、回退动作。功能开关须能只影响其切片；代码合入、功能启用和旧路径删除是三项独立状态。出现流量去向错误、资料丢失、回滚错目标或异常退出残留接管时暂停扩大范围，用资源回执定位后处理。

## 实施记录

| 切片 | 状态 | 证据与未覆盖项 |
| --- | --- | --- |
| M1-WIN-01 | 已实现，待真机/VM 验证 | 切换前记录正在服务的部署（内核实际接受的配置原文），失败时只恢复它并做健康检查；无前态证据时不猜测回滚。新增只读 `runtimeFacts`（内核／系统代理／TUN 或进程代理分项，Active／Degraded／Recovering／Idle），首页显示「部分生效」面板。回归样例 `test/app/switch_rollback_test.dart`（R1 五条、R2 驱动缺失、断开回 Idle）；改动前 R1 实测重载了更新的 C。用可编排的假内核和假服务验证，真实驱动缺失、服务模式和 Windows 系统代理仍须用户在本机／VM 验证。执行写入者未变：仍是 AppState／ConfigApplier。 |
| M1-R3 | 已实现，待用户本机验证 | `core/sysproxy` 在首次写注册表前持久化回执（四个值的原始存在性、类型与字节，MimoX 写入值，阶段 pending/applied/restoring）；跨端口重设保留最早原值，期间被外部改过的值作为新的原值。恢复只写回仍是 MimoX 值的字段，每个字段写前再读一次，写后整组回读；只有 MimoX 改过的值全部被其他程序替换（不再有任何 MimoX 值）才视为外部接管，保留并删除回执（二次审计 P1-01 起；此前 `ProxyServer` 被改走即删除回执，会丢失原 PAC）；MimoX 值与外部值混合时不写任何值、保留回执，首页「部分生效」面板提供「恢复原来的设置／保留现在的设置」。读取被拒绝时不写入、保留回执；旧版备份与非法回执的处理见下行 M1 审计整改。Go 用例 `core/sysproxy/sysproxy_test.go` 15 条（假注册表），Dart 用例 `test/app/sysproxy_ownership_test.dart` 4 条。已加入 CI 包清单。真实 Internet Settings 未在本机改动，按约定由用户验证。 |
| M1 审计整改 | 已实现，待独立审计 | 针对 046fb74 的审计（P1-01—P1-06、P2-01—P2-03）。**P1-01** 每次部署记录阶段证据（`DeployAttempt`：prepared→coreChanging→loaded→healthy→committed，或 rollingBack→rolledBack/rollbackFailed），内核一旦被触碰就按证据补偿，不再依赖对象身份；`serving` 只在数据库提交后更新。**P1-02** 切换前从 mihomo 读回实际选择（含 url-test 固定），回滚后按它重新选择并对照内核与数据库核实，差异记为 `selectionIssues`，不算完整恢复。**P1-03** 旧版备份不能证明 MimoX 写过哪些值：凡与原值不同的字段一律 `unknown_owner`，不写入、保留备份，Set 也拒绝，直到用户选择「恢复备份里的设置／保留现在的设置」（原代码仅在外部值恰与旧 MimoX 写入值相同时误判，见用例两个子测试）。**P1-04** Set 每个字段写前重读，发现外部修改即停止、把外部值记为原值并撤回已写字段。**P1-05** 请求关闭但仍开启或无法确认的资源（系统代理、TUN 停止未确认）保持 Degraded，Idle 要求全部证实关闭。**P1-06** 断开、退出、恢复备份、内核退出都按回执释放系统代理，不依赖内存端口；部分 Set 失败立即释放，释放失败报告为未知而非关闭；系统代理写入串行化。**P2-01** 注册表按原始类型与字节读写（含终止符、多 NUL、零长度）；读写改用 `NtQueryValueKey`／`NtSetValueKey`，因为实测 `RegSetValueExW` 会在无终止符字符串后恰好为零字节时把终止符一并写入（`TestRegistryStoreWritesNoHiddenTerminator`）。**P2-02** 平台范围：RuntimeFacts 只建模桌面的内核、系统代理和 TUN／进程代理；Android 的 VpnService 状态不在 M1 模型内，属于 M4/R6，Android 上 capture 恒为未请求。**P2-03** 回执严格校验（未知字段、阶段、四个值齐全、类型与长度），非法或未来版本一律 `ErrInvalidReceipt`，不写入、不删除。用例：`core/sysproxy/sysproxy_m1_test.go`、`sysproxy_windows_test.go`（真实注册表，仅在 HKCU\Software 下的临时键）、`test/app/m1_exception_after_core_reload_test.dart`、`m1_rollback_live_selection_test.dart`、`m1_runtime_facts_integrity_test.dart`、`m1_sysproxy_partial_apply_cleanup_test.dart`。CI 补齐 Linux 原生依赖与 Android Gradle wrapper 生成。 |
| M1 二次审计整改 | 已实现，待独立审计 | 针对 bdba3f2 的审计。**P1-01** 只要还有 MimoX 值就判为冲突（不写、保留回执），只有 MimoX 改过的值全部被替换才视为外部接管；原先 `ProxyServer` 被改即删回执会丢失原 PAC。**P1-02** 回滚的数据库记录（失败行的 failed／rolled_back 与恢复行的 last_good、同配置其他服务行 superseded）在一个事务内完成；失败时 `RecoveryResult` 如实区分「内核已恢复」与 `recordError`，不完整、Degraded，可在面板「重新记录」重试且不动内核。**P1-03** 实时选择捕获明确为不适用／已捕获（含空）／不可用；有正在服务的部署却读不到时，在改动内核前取消切换（fail closed）；若被迫在无捕获下恢复，记为恢复问题，不算完整。**P2-01** 每个已捕获的策略组都核实，缺失、类型变化、成员缺失、被拒绝、回读不一致、固定节点未恢复都以「组：原因」记入 `selectionIssues`；不适用于目标配置的历史选择不算问题。**P2-02** 语义：`RuntimeFacts.systemProxy` 表示 MimoX 自己的接管（契约 §3：Idle 针对本应用持有的资源），另增只读的 `osSystemProxy`（`mimox-core sysproxy observe`：系统当前设置与按回执的归属 none／mimox／external／mixed／unknown）；没有回执不等于系统没有代理；读取失败为未知而非关闭；MimoX 已设置但系统显示的不是它的值或无法读取时，其接管为未知、Degraded。观察只在启动、每次设置／释放／修复后及显式刷新时读取，不持续监视。 |
| M1 | 审计通过（2026-12-02，第五轮，`2cc4fe2`） | 五轮独立审计的问题均已整改（PR #2）。真实 Windows 系统代理、TUN、服务模式仍由用户在本机／VM 验证。 |
| M2-PLAN-01 | 待复审（2026-12-02，第三轮整改：isolate 语言一致） | `lib/domain/compile_plan.dart`、`lib/domain/overrides.dart`（稳定排序）、`lib/app/config_applier.dart`（影子隔离与测试接口）；`test/domain/compile_plan_test.dart`（44；上一轮报告的 40 有误，实为 38）、`test/app/m2_shadow_plan_test.dart`（14，含 5 项故障注入）、`test/domain/m2_shadow_cost_test.dart`（3）；`flutter analyze` 无问题；全量 flutter test 与 CI 结果见提交与 PR #3；Go、数据库 schema 与迁移、部署写入者均未改动。主 isolate 开销（2000 节点、5001 条规则，冻结＋脚本记录＋启动比较）：0 个脚本约 12 ms、1 个约 19 ms、10 个约 94 ms（每次记录约 8 ms）；比较本身在另一个 isolate 上约 0.3–0.45 s。跳过：真机；`dart format` 只用于本片新增的四个文件（仓库现有代码大多未按 `dart format` 排版，`config_applier.dart` 格式化会改写约 230 行既有部署代码，未做）；Android 上的 Dart isolate 未运行（本机无设备、模拟器与 adb；在 CI 运行需新增模拟器作业与 `integration_test` 依赖，超出本片允许的文件；Android Kotlin Compile 通过不代表 isolate 已验证）；Go race 只在 Linux 运行（需要 cgo），Windows 跳过；`ech_test` 依赖真实 mihomo 下载 GeoSite.dat，本机网络超时时失败，与本片无关。限制：脚本覆写＋Xray 节点只校验受管绑定；旧路径每次连接仍构建 3 次。回退：`ConfigApplier.shadowPlans = false`。 |
| M2-CAT-01 | 审计通过（2026-12-02，第四轮；HEAD `370b834`，代码 `18cfd82`，CI 运行 46887533971 通过） | 改动：`lib/domain/catalog_ledger.dart`（预留与生效分离、HMAC 请求摘要，第三轮加入实际代理目标、`ShadowStatus`；第四轮 `IdentityPlan` 构造时把输入复制成不可修改的 Map 与 List，影子记录深层只读）、`lib/data/catalog_revision.dart`（加入 `selections`，事务由调用方持有）、`lib/data/profile_repo.dart`（`_snapshot` 一次读事务同时给出请求所用的资料行、实际代理目标与票据；第三轮：代理目标由 `_viaProxyOf` 一条规则给出，请求、取票与判定共用；快照前阶段单独隔离；账本与影子记录私有，`refreshShadows` 只读视图、`unobservedRefreshes` 只读，测试接口 `debugShadowStage`、`latestRefresh`、`requestKey` 标 `@visibleForTesting`；刷新事务只把节点匹配的读取抽成与预检共用的 `_planRefresh`，写入不变）、`lib/app/app_state.dart`（第三轮：四处 `refreshSubscription` 改传只读回调 `() => _viaProxy`，代理地址规则仍只在 `_viaProxy`）、`test/data/m2_catalog_test.dart`。测试（第四轮）：`m2_catalog_test.dart` 40 项（第三轮 38 项，净增 2：输入引用隔离、历史记录不可修改），本机全部通过；本机 Windows 全量 `flutter test` 415 项跑两次：第一次 415 通过、0 跳过、0 失败，第二次 1 项失败（第三轮也出现过），失败的是 `test/domain/ech_test.dart` 的真实 mihomo 校验，mihomo 下载 GeoSite.dat 时连接 GitHub 超时（本机网络），与本切片无关；`flutter analyze` 无问题；`go vet`（CI 同一包列表）通过；本机 `go test` 只跑 engine、tools、xrayplug、procmatch 并通过，svc 与 sysproxy 的测试会碰系统服务与系统代理，本机不跑，以 CI 为准。代理目标测试用本地订阅服务器充当代理（不用 7890 等真实端口）。第四轮代码提交 18cfd82 的 CI（运行 46886748232）：4 个 Job 全部通过，Flutter 为 401 通过、14 跳过（合计 415）。CI 跳过的 14 项均因 Linux 运行环境缺少条件，本机 Windows 上全部运行：3 项只在 Windows 运行（更新脚本），9 项需要已构建的 `build/core/mimox-core.exe`（真实 mihomo 校验），2 项需要 Xray 插件二进制。第三轮代码提交 b484172 的 CI（运行 46880596814）：4 个 Job 全部通过，Flutter 为 399 通过、14 跳过（合计 413）；文档提交 f2a08f2 的 CI（运行 46881329102）通过。第二轮代码提交 6ff9718 的 CI（运行 46866371933）：4 个 Job 全部通过，Flutter 为 392 通过、14 跳过（合计 406）；文档提交 3d30703 的 CI（运行 46867025861）通过。第一轮提交 5269e2c 的 CI（运行 46860475165）：4 个 Job 全部通过，Flutter 为 381 通过、14 跳过（合计 395，不是 395 全部通过）。schema、迁移、刷新写入者与匹配规则、Go 均未改动。快照或取票失败的刷新不被观测，只计入 `unobservedRefreshes`，刷新照常进行。影子发现旧路径与新规则不一致三处，留待正式迁移刷新写入者时处理：①同一来源并发刷新时，较早发起、最后返回的刷新仍会提交并覆盖较新的结果（`runAutoUpdate` 不经 `_guard`，可与手动刷新并发）；②下载期间修改 User-Agent 或经代理更新选项后，旧请求仍提交；③下载期间代理端口变化或代理停止后，经旧代理取得的结果仍提交。开销：2000 节点、5001 条规则的订阅一次应用多约 60–90 ms（第一轮测得，之后未重测），其中修订摘要约 44 ms 在写事务内。未验证：真机；世代与刷新序号只在内存（进程重启后从 0 开始），持久化待 M5；托管设置（偏好）不在资料修订内；代理目标按应用的代理地址字符串比较，同一地址背后核心重启或换配置不在判定内。回退：`ProfileRepo.shadowCatalog = false`。 |
| M2-ENG-01 | 已实现，待审计（2026-12-02，PR #5，基线 `refactor/m2-cat-01`） | 代码提交 `5d786f4`、测试修正 `dd70709`。改动：`lib/domain/engine_capability.dart`（新增：`Backend` 静态能力，Xray `routes=false`，单 peer WireGuard 原型 `experimental`；`EngineStage`、`EngineIssueCode`、`EngineIssue` 诊断含后端、阶段、稳定代码、节点、资源、字段路径、可重试与处理建议，文字经 `tr`，不含密钥与参数值；`CoreFailure.parse` 只认行首 `[code resource] ` 前缀）、`lib/data/profile_repo.dart`（`engineRun` 合并静态能力、插件运行时可用性与用户选择：`mihomo`/`xray` 锁定只在该引擎运行或拒绝，只有 auto 选择；`GenNode.unavailable`；订阅刷新的内容检查不受引擎锁定与插件缺失影响）、`lib/domain/generator.dart`（不可运行的节点按名报错，不落到直连或另一引擎）、`lib/app/config_applier.dart`（核心报 `plugin_missing` 时记 `xrayPluginMissing` 并不带插件重建；`ApplyOutcome.issues`；端口诊断指出节点）、`lib/app/auto_engine.dart`（插件缺失时不再把节点移到 Xray；回滚失败以 `AutoEngineRollbackError` 报出）、`lib/domain/node_builder.dart` 与 `lib/ui/node_builder_page.dart`（保留用户所选引擎，显示原因，拒绝保存，不存成 auto）、`core/xrayplug/xrayplug.go`（`ValidateWithBinary` 先静态检查，再找插件，再 `xray -test`；`Apply` 停旧进程前检查新端口（自己已占的除外），就绪后确认进程仍在，失败恢复旧配置，恢复也失败时 `errors.Join` 两个错误）、`core/engine/engine.go`（`CodedError`，以 `errors.Is`/`errors.As` 分类）。测试：`test/app/m2_engine_test.dart` 16 项（DATA-05 场景与失败前后数据库快照比较）、`core/engine/availability_test.go`、`core/engine/prototype_isolation_test.go`（`go list -deps` 证明 `wgbridge`/`wgcore` 不在 `cmd/mimox-core` 与 Android 库）、`core/xrayplug/availability_test.go`（假 xray 进程，端口冲突确定性复现）。`TestXrayAcceptance` 原先调用 `Validate` 而不给二进制，靠“缺插件也通过”的缺陷才通过，改为 `ValidateWithXray` 用它找到的真实二进制。本机：`flutter analyze` 无问题；Windows 全量 `flutter test` 431 通过、0 跳过；`go vet`、`go test`（engine、tools、xrayplug、procmatch）通过，真实 Xray 二进制的 `TestXrayAcceptance` 本机运行通过；svc 与 sysproxy 本机不跑，以 CI 为准。CI：提交 `5d786f4` 的运行 46896332220 中 Flutter 6 项失败——测试直接调用 `apply` 用了默认 `ManagedSettings`（混合端口 7890），本机恰有程序监听 7890 才通过；`dd70709` 改用夹具设置后运行 46897706184 四个 Job 全部通过，Flutter 417 通过、14 跳过（合计 431），跳过项与 M2-CAT-01 相同（3 项只在 Windows、9 项需 `build/core/mimox-core.exe`、2 项需 Xray 插件），本机均运行；Go race 在 CI 只跑 sysproxy，本切片未加。已知限制：①M2-PLAN-01 影子编译的 GenNode JSON 不含 `unavailable`，有节点被拒时影子计划会报差异（不改 compile_plan，后续处理）；②mihomo 自身混合端口绑定失败不能定位到资源（根因⑦，后续任务）；③插件版本不匹配检测未实现（插件无版本握手）；④`xrayPluginMissing` 只在进程内，重启后由下一次预检重新得出。未验证：真机、Android 实际缺插件场景。回退：还原本切片提交；schema、迁移、M2-PLAN-01、M2-CAT-01 代码未改。 |
