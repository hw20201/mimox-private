import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart';
import '../app/settings.dart';
import '../core_bridge/core_controller.dart';
import '../data/db.dart';
import '../m0/m0_page.dart';
import 'common.dart';
import 'connections_page.dart';
import 'logs_page.dart';
import 'overrides_page.dart';
import 'rules_page.dart';
import 'theme.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';

/// SPEC §7 工具 (standard mode and up).
class ToolsPage extends ConsumerWidget {
  const ToolsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    final advanced = s.settings.uiMode == UiMode.advanced;
    Widget icon(IconData i, [Color? c]) => IconBadge(i, size: 32, color: c);
    Widget tile(IconData i, Color? c, String title, String sub, Widget page) =>
        ListTile(
          leading: icon(i, c),
          title: Text(title),
          subtitle: Text(sub),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => push(context, page),
        );
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 24),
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
              tr('最近的配置生效记录和错误'),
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
    );
  }
}

// ================================================================ per-app (F-RUN-4)

class PerAppPage extends ConsumerStatefulWidget {
  const PerAppPage({super.key});
  @override
  ConsumerState<PerAppPage> createState() => _PerAppPageState();
}

class _PerAppPageState extends ConsumerState<PerAppPage> {
  late AppMode _mode;
  late Set<String> _sel;
  List<InstalledApp>? _apps;
  String _q = '';
  bool _system = false;

  @override
  void initState() {
    super.initState();
    final st = ref.read(settingsProvider);
    _mode = st.appMode;
    _sel = {...st.apps};
    ref.read(appStateProvider).core.listApps().then((a) {
      if (mounted) {
        setState(() => _apps = a..sort((x, y) => x.label.compareTo(y.label)));
      }
    });
  }

  Future<void> _save() async {
    if (_mode == AppMode.allow && _sel.isEmpty) {
      snack(context, tr('白名单至少要选一个应用'));
      return;
    }
    final s = ref.read(appStateProvider);
    s.settings
      ..appMode = _mode
      ..apps = _sel.toList();
    if (s.running &&
        await confirm(
          context,
          tr('重新连接？'),
          tr('分应用设置要重建 VPN 才生效，会断开几秒。'),
          ok: tr('重新连接'),
        )) {
      await s.disconnect();
      await s.connect();
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.toLowerCase();
    final apps =
        [
          for (final a in _apps ?? const <InstalledApp>[])
            if ((_system || !a.system || _sel.contains(a.package)) &&
                (q.isEmpty ||
                    a.label.toLowerCase().contains(q) ||
                    a.package.contains(q)))
              a,
        ]..sort(
          (a, b) =>
              (_sel.contains(b.package) ? 1 : 0) -
              (_sel.contains(a.package) ? 1 : 0),
        );
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('分应用代理')),
        actions: [TextButton(onPressed: _save, child: Text(tr('保存')))],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: SegmentedButton<AppMode>(
              segments: [
                ButtonSegment(value: AppMode.all, label: Text(tr('全部'))),
                ButtonSegment(value: AppMode.deny, label: Text(tr('黑名单'))),
                ButtonSegment(value: AppMode.allow, label: Text(tr('白名单'))),
              ],
              selected: {_mode},
              onSelectionChanged: (v) => setState(() => _mode = v.single),
            ),
          ),
          if (_mode != AppMode.all) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      decoration: InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: tr('搜索应用'),
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _q = v.trim()),
                    ),
                  ),
                  FilterChip(
                    label: Text(tr('系统应用')),
                    selected: _system,
                    onSelected: (v) => setState(() => _system = v),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _apps == null
                  ? const Center(child: CircularProgressIndicator())
                  : ListView.builder(
                      itemCount: apps.length,
                      itemBuilder: (context, i) => CheckboxListTile(
                        value: _sel.contains(apps[i].package),
                        title: Text(apps[i].label),
                        subtitle: Text(
                          apps[i].package,
                          style: const TextStyle(fontSize: 11),
                        ),
                        onChanged: (v) => setState(
                          () => v!
                              ? _sel.add(apps[i].package)
                              : _sel.remove(apps[i].package),
                        ),
                      ),
                    ),
            ),
          ] else
            Expanded(child: Empty(Icons.apps, tr('所有应用都走代理（MimoX 自身除外）'))),
        ],
      ),
    );
  }
}

// ================================================================ running config (F-OVR-5)

final _secretLine = RegExp(
  r'^(\s*(?:-\s*)?(?:password|uuid|private-key|pre-shared-key|obfs-password|auth-str|auth|psk|token|secret|authentication|public-key|short-id|id|pass|user|username|publicKey|shortId|mldsa65Verify|secretKey)\s*:\s*)(.+)$',
  multiLine: true,
);

String maskSecrets(String yaml) =>
    yaml.replaceAllMapped(_secretLine, (m) => '${m[1]}******');

class RunningConfigPage extends ConsumerStatefulWidget {
  const RunningConfigPage({super.key});
  @override
  ConsumerState<RunningConfigPage> createState() => _RunningConfigPageState();
}

class _RunningConfigPageState extends ConsumerState<RunningConfigPage> {
  bool _reveal = false;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('生效配置')),
        actions: [
          IconButton(
            tooltip: _reveal ? tr('打码') : tr('显示敏感字段'),
            icon: Icon(_reveal ? Icons.visibility_off : Icons.visibility),
            onPressed: () => setState(() => _reveal = !_reveal),
          ),
        ],
      ),
      body: FutureBuilder<String?>(
        future: s.runningConfig(),
        builder: (context, snap) {
          final y = snap.data;
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (y == null) {
            return Empty(Icons.description_outlined, tr('还没有成功生效过的配置'));
          }
          final text = _reveal ? y : maskSecrets(y);
          return Column(
            children: [
              ListTile(
                dense: true,
                title: Text(tr('控制端口、监听地址等由 App 管理，不来自订阅')),
                trailing: IconButton(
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
    );
  }
}

// ================================================================ diagnostics

class DiagnosticsPage extends ConsumerWidget {
  const DiagnosticsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('诊断')),
        actions: [
          IconButton(
            tooltip: tr('复制摘要'),
            icon: const Icon(Icons.copy),
            onPressed: () =>
                copyText(context, s.diagnosticsSummary(), what: tr('诊断摘要')),
          ),
        ],
      ),
      body: FutureBuilder<List<AppliedConfig>>(
        future: s.recentApplies(),
        builder: (context, snap) => ListView(
          children: [
            ListTile(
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
              ListTile(title: Text(tr('最近错误')), subtitle: Text(s.lastError!)),
            SectionTitle(tr('配置生效记录')),
            for (final a in snap.data ?? const <AppliedConfig>[])
              ListTile(
                dense: true,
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
    );
  }
}
