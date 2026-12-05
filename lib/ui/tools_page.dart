import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/diagnostics.dart';
import '../app/providers.dart';
import '../app/settings.dart';
import '../core_bridge/core_controller.dart';
import '../data/db.dart';
import '../m0/m0_page.dart';
import 'common.dart';
import 'connections_page.dart';
import 'logs_page.dart';
import 'overrides_page.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'rules_page.dart';
import 'theme.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'android_vpn.dart';
import 'prism_bar.dart';

/// SPEC §7 工具 (standard mode and up).
class ToolsPage extends ConsumerWidget {
  const ToolsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    final advanced = s.settings.uiMode == UiMode.advanced;
    Widget icon(IconData i, [Color? c]) => IconBadge(i, size: 32, color: c);
    Widget tile(IconData i, Color? c, String title, String sub, Widget page) =>
        PrismTile(
          leading: icon(i, c),
          title: Text(title),
          subtitle: Text(sub),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => push(context, page),
        );
    return PrismBridge(
      child: AdaptiveListView(
      // The dock floats over the page: keep the last row above it.
      padding: EdgeInsets.only(top: 8, bottom: 24 + MediaQuery.paddingOf(context).bottom),
      children: [
        SettingsGroup(
          title: tr('监控'),
          children: [
            tile(
              Icons.swap_vert_rounded,
              Mimo.cyan,
              tr('连接列表'),
              tr('每个连接命中的规则和实际出口'),
              const ConnectionsPage(),
            ),
            tile(
              Icons.article_rounded,
              Mimo.cyan,
              tr('日志'),
              tr('内核日志；复制时自动脱敏'),
              const LogsPage(),
            ),
          ],
        ),
        SettingsGroup(
          title: tr('定制'),
          children: [
            tile(
              Icons.rule_rounded,
              null,
              tr('规则'),
              tr('自己的规则、生效规则、规则集更新'),
              const RulesPage(),
            ),
            tile(
              Icons.layers_rounded,
              null,
              tr('覆写'),
              tr('YAML 合并 / JS 脚本 / 可视化，兼容 Clash Verge Rev'),
              const OverridesPage(),
            ),
            if (s.core.supportsPerApp)
              tile(Icons.apps_rounded, null, tr('分应用代理'), switch (s
                  .settings
                  .appMode) {
                AppMode.all => tr('全部应用走代理'),
                AppMode.deny => tr('黑名单：{0} 个应用不走代理', [s.settings.apps.length]),
                AppMode.allow => tr('白名单：只有 {0} 个应用走代理', [
                  s.settings.apps.length,
                ]),
              }, const PerAppPage()),
          ],
        ),
        SettingsGroup(
          title: tr('排查'),
          children: [
            tile(
              Icons.description_rounded,
              Mimo.indigo,
              tr('查看生效配置'),
              tr('只读；密码、UUID、密钥默认打码'),
              const RunningConfigPage(),
            ),
            tile(
              Icons.medical_information_rounded,
              Mimo.indigo,
              tr('诊断'),
              tr('导出脱敏诊断包、配置生效记录和错误'),
              const DiagnosticsPage(),
            ),
            if (advanced)
              tile(
                Icons.science_rounded,
                Mimo.pink,
                tr('M0 平台验证页'),
                tr('用手写配置直接启动内核（开发用）'),
                const M0Page(),
              ),
          ],
        ),
      ],
      ),
    );
  }
}

// ================================================================ running config (F-OVR-5)

String maskSecrets(String yaml) => redactYamlSecrets(yaml);

class RunningConfigPage extends ConsumerStatefulWidget {
  const RunningConfigPage({super.key});
  @override
  ConsumerState<RunningConfigPage> createState() => _RunningConfigPageState();
}

class _RunningConfigPageState extends ConsumerState<RunningConfigPage> {
  bool _reveal = false;
  Future<String?>? _future;
  (int?, int, bool)? _key;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final key = (s.active?.id, s.dataRevision, s.running);
    if (_future == null || _key != key) {
      _key = key;
      _future = s.runningConfig();
    }
    return PrismBridge(
      child: Scaffold(
      appBar: mimoBar(context, tr('生效配置'),
        actions: [
          prism.IconButton(
            tooltip: _reveal ? tr('打码') : tr('显示敏感字段'),
            icon: Icon(_reveal ? Icons.visibility_off : Icons.visibility),
            onPressed: () => setState(() => _reveal = !_reveal),
          ),
        ],
      ),
      body: FutureBuilder<String?>(
        future: _future,
        builder: (context, snap) {
          final y = snap.data;
          if (snap.connectionState != ConnectionState.done && y == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (y == null) {
            return Empty(Icons.description_outlined, tr('还没有成功生效过的配置'));
          }
          final text = _reveal ? y : maskSecrets(y);
          return Column(
            children: [
              PrismTile(
                title: Text(tr('控制端口、监听地址等由 App 管理，不来自订阅')),
                trailing: prism.IconButton(
                  icon: const Icon(Icons.copy),
                  onPressed: () => copyText(context, text, what: tr('配置文本')),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    text,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
      ),
    );
  }
}

// ================================================================ diagnostics

class DiagnosticsPage extends ConsumerStatefulWidget {
  const DiagnosticsPage({super.key});
  @override
  ConsumerState<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends ConsumerState<DiagnosticsPage> {
  Future<List<AppliedConfig>>? _future;
  (int?, int, bool, String?)? _key;
  bool _exporting = false;

  Future<void> _exportBundle() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final s = ref.read(appStateProvider);
      final bytes = await s.exportDiagnosticsBundle();
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final saved = await s.suspendLightweight(
        () => FilePicker.saveFile(
          dialogTitle: tr('保存诊断包'),
          fileName: 'MimoX-diagnostics-$stamp.zip',
          bytes: Uint8List.fromList(bytes),
        ),
      );
      if (mounted) snack(context, saved == null ? tr('已取消') : tr('诊断包已保存'));
    } catch (e) {
      if (mounted) snack(context, tr('导出诊断包失败：{0}', [e]));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final key = (s.active?.id, s.dataRevision, s.running, s.lastError);
    if (_future == null || _key != key) {
      _key = key;
      _future = s.recentApplies();
    }
    return PrismBridge(
      child: Scaffold(
      appBar: mimoBar(context, tr('诊断'),
        actions: [
          prism.IconButton(
            tooltip: tr('导出诊断包'),
            icon: const Icon(Icons.archive_outlined),
            onPressed: _exporting ? null : _exportBundle,
          ),
          prism.IconButton(
            tooltip: tr('复制摘要'),
            icon: const Icon(Icons.copy),
            onPressed: () =>
                copyText(context, s.diagnosticsSummary(), what: tr('诊断摘要')),
          ),
        ],
      ),
      body: FutureBuilder<List<AppliedConfig>>(
        future: _future,
        builder: (context, snap) => ListView(
          children: [
            PrismTile(
              leading: const Icon(Icons.archive_outlined),
              title: Text(tr('导出诊断包（.zip）')),
              subtitle: Text(tr('包含脱敏后的生效配置、日志、生效记录和设备信息')),
              trailing: _exporting
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.download_rounded),
              onTap: _exporting ? null : _exportBundle,
            ),
            PrismTile(
              title: Text(tr('状态')),
              subtitle: Text(
                tr('{0} · {1} · 模式 {2}', [
                  s.status.state.name,
                  Platform.operatingSystem,
                  s.settings.runMode,
                ]),
              ),
            ),
            if (s.lastError != null)
              PrismTile(title: Text(tr('最近错误')), subtitle: Text(s.lastError!)),
            SectionTitle(tr('配置生效记录')),
            for (final a in snap.data ?? const <AppliedConfig>[])
              PrismTile(
                leading: Icon(
                  switch (a.status) {
                    'last_good' => Icons.check_circle,
                    'failed' => Icons.error,
                    'superseded' => Icons.history,
                    _ => Icons.radio_button_unchecked,
                  },
                  color: a.status == 'failed'
                      ? Theme.of(context).colorScheme.error
                      : null,
                ),
                title: Text(
                  '${fmtTime(a.createdAt)} · ${switch (a.status) {
                    'last_good' => tr('正在使用'),
                    'failed' => tr('失败，已回滚'),
                    'superseded' => tr('曾经使用'),
                    'validated' => tr('已校验（未运行）'),
                    _ => a.status,
                  }}',
                ),
                subtitle: a.error == null ? null : Text(a.error!),
              ),
          ],
        ),
      ),
      ),
    );
  }
}
