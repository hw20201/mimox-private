/// M2-ENG-01 round 10: the user-facing text of an [EngineIssue]. The issue
/// itself is structured data (engine_capability.dart); what it says and what
/// it suggests are worded here. In the domain layer because the generator
/// turns an issue into a localized GenIssue, as it does for its other errors,
/// and the domain does not import the app layer.
library;

import '../l10n/l10n.dart';
import 'engine_capability.dart';

extension EngineStageText on EngineStage {
  String get label => switch (this) {
    EngineStage.static => tr('检查节点'),
    EngineStage.preflight => tr('启动前检查'),
    EngineStage.start => tr('启动'),
  };
}

extension EngineIssueText on EngineIssue {
  /// What went wrong, for [node] (its display name; null: not about one node).
  String describe([String? node]) {
    final n = node ?? (nodeId == null ? null : '#$nodeId');
    return switch (code) {
      EngineIssueCode.engineUnsupported when backend == Backend.xray =>
        field == null
            ? tr('节点「{0}」锁定由 Xray 运行，但它没有可用的 Xray 出站', [n])
            : tr('节点「{0}」锁定由 Xray 运行，但 Xray 不能运行它当前的参数（{1}）', [n, field]),
      EngineIssueCode.engineUnsupported => tr('节点「{0}」锁定由 {1} 运行，但 {1} 不能运行它', [n, backend.label]),
      EngineIssueCode.pluginMissing => n == null ? tr('配置需要 Xray 插件，但本机没有安装') : tr('节点「{0}」需要 Xray 插件运行，但本机没有安装', [n]),
      EngineIssueCode.pluginIncompatible => n == null
          ? tr('本机 Xray 插件版本（{0}）不兼容，无法运行 Xray 配置', [resource ?? '?'])
          : tr('节点「{0}」需要兼容版本的 Xray 插件，但本机版本（{1}）不兼容', [n, resource ?? '?']),
      EngineIssueCode.pluginVersionUnknown => tr('无法识别 Xray 插件版本，已按兼容模式运行；如遇节点异常请更新 Xray 插件'),
      EngineIssueCode.localPortUnavailable when backend == Backend.mihomo =>
        tr('本机代理端口 {0} 无法监听（可能被其他程序占用）', [resource]),
      EngineIssueCode.localPortUnavailable =>
        n == null
            ? tr('Xray 插件的本机端口 {0} 无法监听（可能被其他程序占用）', [resource])
            : tr('节点「{0}」的 Xray 本机端口 {1} 无法监听（可能被其他程序占用）', [n, resource]),
      EngineIssueCode.outboundInvalid =>
        n == null ? tr('Xray 插件检查整个 Xray 配置没有通过（Xray 没有指出是哪个节点）') : tr('节点「{0}」的 Xray 出站没有通过 Xray 插件的检查', [n]),
      EngineIssueCode.noRunnableBackend => tr('节点「{0}」既没有 mihomo 配置也没有 Xray 出站，没有后端能运行它', [n]),
    };
  }

  /// What the user can do about it: only a backend in [EngineIssue.usable]
  /// is offered.
  String get action => switch (code) {
    EngineIssueCode.engineUnsupported when backend == Backend.xray =>
      usable.contains(Backend.mihomo) ? tr('把节点改为 mihomo 或自动运行，或改回 Xray 支持的参数') : tr('改回 Xray 支持的参数：现在没有其他后端能运行这个节点'),
    // Locked to mihomo: Xray can run it, or could once the plugin is there.
    EngineIssueCode.engineUnsupported =>
      usable.contains(Backend.xray) ? tr('把节点改为 Xray 或自动运行') : tr('现在没有后端能运行这个节点：安装带 Xray 插件的版本，再把节点改为 Xray 或自动运行'),
    EngineIssueCode.pluginMissing when usable.contains(Backend.mihomo) => tr('安装带 Xray 插件的版本，或把节点改为 mihomo 运行'),
    EngineIssueCode.pluginMissing when nodeId != null => tr('安装带 Xray 插件的版本：只有 Xray 能运行这个节点'),
    EngineIssueCode.pluginMissing => tr('安装带 Xray 插件的版本'),
    EngineIssueCode.pluginIncompatible when usable.contains(Backend.mihomo) => tr('更新带兼容 Xray 插件的版本，或把节点改为 mihomo 运行'),
    EngineIssueCode.pluginIncompatible when nodeId != null => tr('更新带兼容 Xray 插件的版本：只有 Xray 能运行这个节点'),
    EngineIssueCode.pluginIncompatible => tr('更新带兼容 Xray 插件的版本'),
    EngineIssueCode.pluginVersionUnknown => tr('更新带兼容 Xray 插件的版本以确保完全支持'),
    EngineIssueCode.localPortUnavailable when backend == Backend.mihomo => tr('在设置里更换代理端口，或关闭占用该端口的程序后重试'),
    EngineIssueCode.localPortUnavailable => tr('再试一次，MimoX 会换一个端口'),
    EngineIssueCode.outboundInvalid when nodeId != null => tr('检查这个节点的 Xray 参数'),
    EngineIssueCode.outboundInvalid => tr('检查 Xray 节点的参数'),
    EngineIssueCode.noRunnableBackend => tr('删除这个节点后重新导入'),
  };

  /// Everything the user needs, one line each: what failed (on which node or
  /// resource), on which backend and where, and what to do. With no
  /// runnable backend no backend is named: none was chosen to run it.
  String explain([String? node]) => [
    describe(node),
    code == EngineIssueCode.noRunnableBackend
        ? tr('后端：无　阶段：{0}', [stage.label])
        : tr('后端：{0}　阶段：{1}', [backend.label, stage.label]),
    if (resource != null) tr('资源：{0}', [resource]),
    tr('建议：{0}', [action]),
  ].join('\n');
}
