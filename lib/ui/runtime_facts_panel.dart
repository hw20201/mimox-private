import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/runtime_facts.dart';
import '../core_bridge/core_controller.dart' show SysProxyOwner;
import '../l10n/l10n.dart';
import 'theme.dart';
import 'widgets.dart';

/// What is really in effect when not everything the user asked for is
/// (runtime contract §3 "Degraded" / "Recovering"): the core, the system
/// proxy and the device capture each with their observed state. Hidden
/// while connected normally or disconnected.
class RuntimeFactsPanel extends StatelessWidget {
  const RuntimeFactsPanel({super.key, required this.s});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    final f = s.runtimeFacts;
    final outcome = f.outcome;
    if (outcome != SessionOutcome.degraded &&
        outcome != SessionOutcome.recovering) {
      return const SizedBox.shrink();
    }
    final m = Mimo.of(context);
    final issues = f.recovery?.selectionIssues ?? const <String>[];
    final recordError = f.recovery?.recordError;
    final legacy = s.sysProxyConflict?.unknownOwner ?? false;
    final core = switch (f.core) {
      ResourceState.on when f.serving != null && recordError != null => (tr('运行中'), m.fair, recordError),
      ResourceState.on when f.serving != null && issues.isNotEmpty =>
        (tr('运行中'), m.fair, tr('策略组选择没有全部恢复：{0}', [issues.join('；')])),
      ResourceState.on when f.serving != null => (tr('运行中'), m.good, null),
      ResourceState.on => (tr('运行中，但无法确认是哪份配置'), m.fair, null),
      ResourceState.unknown => (tr('无法确认'), m.bad, f.recovery?.error),
      ResourceState.starting => (tr('正在启动'), m.fair, null),
      ResourceState.stopping => (tr('正在停止'), m.fair, null),
      _ => (tr('未运行'), m.muted, null),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        child: Semantics(
          container: true,
          label: outcome == SessionOutcome.recovering
              ? tr('正在恢复原来的配置')
              : tr('部分生效'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                outcome == SessionOutcome.recovering
                    ? tr('正在恢复原来的配置')
                    : tr('部分生效'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 8),
              _Row(tr('内核'), core.$1, core.$2, core.$3),
              if (recordError != null && f.serving != null)
                TextButton(
                  onPressed: s.busy ? null : s.retryRecoveryRecord,
                  child: Text(tr('重新记录')),
                ),
              if (f.systemProxy.requested ||
                  f.systemProxy.observed != ResourceState.off)
                _resource(m, tr('系统代理'), f.systemProxy),
              // What the OS has when it is not (only) MimoX's.
              if (f.osSystemProxy case final o?
                  when o.on == null || (o.owner != SysProxyOwner.mimox && o.owner != SysProxyOwner.none))
                _Row(
                  tr('Windows 系统代理'),
                  o.on == null ? tr('无法读取') : tr('由其他程序设置'),
                  o.on == null ? m.bad : m.fair,
                  o.on == null ? o.error : o.target,
                ),
              if (s.sysProxyConflict?.unresolved ?? false)
                Text(
                  tr('恢复原来的设置会覆盖现在的系统代理，包括其他程序可能做的修改'),
                  style: TextStyle(color: m.fair, fontSize: 12),
                ),
              if (s.sysProxyConflict != null)
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: s.busy ? null : () => s.repairSystemProxy(restoreOriginal: true),
                      child: Text(legacy ? tr('恢复备份里的设置') : tr('恢复原来的设置')),
                    ),
                    TextButton(
                      onPressed: s.busy ? null : () => s.repairSystemProxy(restoreOriginal: false),
                      child: Text(tr('保留现在的设置')),
                    ),
                  ],
                ),
              if (f.capture.requested ||
                  f.capture.observed != ResourceState.off)
                _resource(m, tr('TUN / 进程代理'), f.capture),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resource(Mimo m, String name, ResourceFact r) {
    final (text, color) = switch (r.observed) {
      ResourceState.on =>
        r.requested ? (tr('已生效'), m.good) : (tr('仍在生效，等待关闭'), m.fair),
      ResourceState.unavailable => (tr('未就绪'), m.bad),
      ResourceState.unknown => (tr('无法确认'), m.bad),
      ResourceState.starting => (tr('正在启动'), m.fair),
      ResourceState.stopping => (tr('正在停止'), m.fair),
      ResourceState.off =>
        r.requested ? (tr('没有生效'), m.bad) : (tr('未开启'), m.muted),
    };
    return _Row(name, text, color, r.reason);
  }
}

class _Row extends StatelessWidget {
  const _Row(this.name, this.state, this.color, this.reason);
  final String name, state;
  final Color color;
  final String? reason;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(name)),
            Text(
              state,
              style: TextStyle(color: color, fontWeight: FontWeight.w600),
            ),
          ],
        ),
        if (reason != null)
          Text(
            reason!,
            style: TextStyle(color: Mimo.of(context).muted, fontSize: 12),
          ),
      ],
    ),
  );
}
