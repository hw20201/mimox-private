# Acra（MimoX fork）实施入口

先读 [README 的当前分支状态](README.md#当前分支状态) 与 [当前界面说明](docs/UI.md)，确认 Android Concord、Windows Go 路径和当前导航。历史里程碑、保留的旧页面代码及目标架构均不代表当前能力已启用。

架构与重构先读 [架构设计书](docs/ARCHITECTURE.md)，从[实施路线](docs/architecture/implementation.md)选择当前授权的切片。功能工作按 [产品规格](docs/SPEC.md) 与已有回归样例核对用户行为。

- 编写、审查、构建或发布代码时，执行[工程与代码规范](docs/architecture/coding-standards.md)中对应语言与平台的检查。
- 涉及连接、切换、接管、系统资源、跨进程协议或异常退出时，按[运行时契约](docs/architecture/runtime-contract.md)确认写入者、回执和恢复规则。
- 涉及导入、订阅、节点身份、策略、覆写、引擎扩展、数据库或备份时，按[资料与配置契约](docs/architecture/data-contract.md)确认版本与兼容样例。
- 将新增行为从真实产品入口接通，列出实际运行的测试及跳过项。目标架构的未实施能力按待办跟踪。
