import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../data/db.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'mimo_dropdown.dart';
import 'takeover.dart';
import 'theme.dart';
import 'widgets.dart';
import 'adaptive.dart';
import 'prism_tiles.dart';

/// 设置 → TUN 与按程序分流 (M5, SPEC §6.5.6 / §6.5.7): the desktop TUN through
/// the restricted service, and the per-program policy groups it applies.
class TunPage extends ConsumerStatefulWidget {
  const TunPage({super.key});
  @override
  ConsumerState<TunPage> createState() => _TunPageState();
}

String _kindLabel(String k) => switch (k) {
      'exe_path' => tr('完整路径'),
      'name_glob' => tr('程序名通配'),
      'path_glob' => tr('路径通配'),
      _ => tr('程序名'),
    };

class _TunPageState extends ConsumerState<TunPage> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    ref.read(appStateProvider).refreshTunStatus();
  }

  Future<void> _run(Future<String?> Function() f, String ok, {bool reapplyOnSuccess = false}) async {
    setState(() => _busy = true);
    final s = ref.read(appStateProvider);
    final err = await f();
    if (!mounted) return;
    await s.refreshTunStatus();
    if (err == null && reapplyOnSuccess && s.running) {
      await s.reapply();
    }
    if (!mounted) return;
    setState(() => _busy = false);
    snack(context, err ?? ok);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final m = Mimo.of(context);
    final st = s.tunStatus;
    final capture = takeoverCapture(s);
    final statusText = !st.installed
        ? tr('服务没有安装')
        : st.running && st.only
            ? tr('进程代理运行中 · {0} 条程序规则', [st.rules])
        : st.running
            ? tr('TUN 运行中 · {0} 条程序规则', [st.rules])
            : st.proxify
                ? tr('进程代理运行中 · {0} 条程序规则', [st.rules])
                : tr('服务已安装，没有在接管');
    Text note(String t) => Text(t, style: TextStyle(color: m.muted, fontSize: 12.5));
    return MimoPageScaffold(
      appBar: mimoBar(context, tr('进程代理与 TUN')),
      body: AdaptiveListView(padding: const EdgeInsets.only(top: 8, bottom: 24), children: [
        SettingsGroup(title: tr('系统代理'), children: [
          PrismSwitchTile(
            leading: const IconBadge(Icons.settings_ethernet_rounded),
            title: Text(tr('系统代理')),
            subtitle: Text(tr('浏览器等遵循 Windows 代理设置的程序走 MimoX；断开或退出时恢复')),
            value: s.settings.systemProxy,
            onChanged: s.busy ? null : (_) => toggleTakeover(context, s, 'sys'),
          ),
        ]),
        SettingsGroup(title: tr('进程代理或 TUN（二选一）'), children: [
          for (final (value, title, subtitle) in [
            ('off', tr('都不用'), tr('只有系统代理和本地端口')),
            ('proc', tr('进程代理'),
                tr('只有下面选中的程序走 MimoX（游戏等不认系统代理的也行），其余程序直连')),
            ('tun', 'TUN', tr('所有程序都经过 MimoX（虚拟网卡）；下面的程序按指定的方式走')),
          ])
            PrismTile(
              selected: capture == value,
              leading: Icon(
                capture == value
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
              ),
              title: Text(title),
              subtitle: Text(subtitle),
              onTap: s.busy || capture == value
                  ? null
                  : () => value == 'off'
                      ? s.setDesktopCapture('off')
                      : toggleTakeover(context, s, value),
            ),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 14),
          child: note(tr('两者都在网络层抓包，同时只能运行一个。系统代理可以和任意一个一起用。')),
        ),
        SettingsGroup(title: tr('程序'), children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: note(programRulesHint(s)),
          ),
          ProgramRulesPanel(s: s),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 14),
          child: note(tr('MimoX 自己的内核和 Xray 总是直连，不会绕回 TUN。指定的策略组属于当前配置，切换配置后如果没有同名组，规则会标红。')),
        ),
        SettingsGroup(title: tr('服务'), children: [
          PrismTile(
            leading: IconBadge(Icons.shield_outlined, color: st.running || st.proxify ? m.good : (st.installed ? null : m.muted)),
            title: Text(statusText),
            subtitle: Text(
              st.stopped != null
                  ? tr('TUN 曾自动停止：{0}', [st.stopped])
                  : tr('一个只做 TUN 的 Windows 服务，只接受你这个账户的固定几条命令；订阅、脚本和规则都留在普通权限的内核里'),
            ),
          ),
          if (st.outdated)
            PrismTile(
              leading: const SizedBox(width: 36, child: Icon(Icons.system_update_alt_rounded)),
              title: Text(tr('更新服务')),
              subtitle: Text(tr('已安装的服务是旧版本；需要一次管理员授权')),
              onTap: _busy ? null : () => _run(s.tunService.install, tr('服务已更新'), reapplyOnSuccess: true),
            ),
          if (!st.installed)
            PrismTile(
              leading: const SizedBox(width: 36, child: Icon(Icons.download_rounded)),
              title: Text(tr('安装服务')),
              subtitle: Text(tr('需要一次管理员授权：Windows 会弹出确认窗口')),
              onTap: _busy ? null : () => _run(s.tunService.install, tr('服务已安装'), reapplyOnSuccess: true),
            )
          else ...[
            PrismTile(
              leading: const SizedBox(width: 36, child: Icon(Icons.memory_rounded)),
              title: Text(tr('进程代理驱动（Windows Packet Filter）')),
              subtitle: Text(st.ndis ? tr('已安装，进程代理可以使用') : tr('没有安装或没有运行：点这里下载并安装')),
              trailing: st.ndis ? null : const Icon(Icons.download_rounded),
              onTap: s.busy || st.ndis ? null : () async {
                final ok = await ensureNdis(context, s);
                if (ok && s.running) await s.reapply();
                if (ok && mounted) setState(() {});
              },
            ),
            if (st.ndis)
              PrismTile(
                leading: const SizedBox(width: 36, child: Icon(Icons.delete_outline_rounded)),
                title: Text(tr('卸载 Windows Packet Filter')),
                subtitle: Text(tr('进程代理会停用；需要管理员授权，网络会断开一两秒')),
                onTap: _busy ? null : () async {
                  if (!await confirm(
                    context,
                    tr('卸载 Windows Packet Filter？'),
                    tr('进程代理会停用，卸载时网卡会重新连接一两秒。以后再开进程代理时可以重新安装。'),
                    danger: true,
                  )) {
                    return;
                  }
                  if (takeoverCapture(s) == 'proc') await s.setDesktopCapture('off');
                  await _run(s.tunService.uninstallNdis, tr('Windows Packet Filter 已卸载'));
                },
              ),
            PrismTile(
              leading: const SizedBox(width: 36, child: Icon(Icons.delete_outline_rounded)),
              title: Text(tr('卸载服务')),
              onTap: _busy ? null : () async {
                if (!await confirm(context, tr('卸载 TUN 服务？'), tr('TUN 会停止，需要管理员授权。'), danger: true)) return;
                await s.setDesktopCapture('off');
                await _run(s.tunService.uninstall, tr('服务已卸载'));
              },
            ),
          ],
          if (st.proxify)
            PrismTile(
              leading: const SizedBox(width: 36, child: Icon(Icons.query_stats_rounded)),
              title: Text(tr('进程代理计数')),
              subtitle: Text([for (final e in st.stats.entries) '${e.key} ${e.value}'].join(' · ')),
              trailing: prism.IconButton(icon: const Icon(Icons.refresh_rounded), onPressed: s.refreshTunStatus),
            ),
          PrismTile(
            leading: const SizedBox(width: 36, child: Icon(Icons.layers_outlined)),
            title: Text(tr('TUN 协议栈')),
            trailing: SizedBox(
              width: 150,
              child: MimoDropdownField<String>(
                key: ValueKey(s.settings.desktopTunStack),
                initialValue: s.settings.desktopTunStack,
                items: [for (final v in const ['mixed', 'gvisor', 'system']) DropdownMenuItem(value: v, child: Text(v))],
                onChanged: (v) async {
                  if (v == null) return;
                  s.settings.desktopTunStack = v;
                  await s.reapply();
                },
              ),
            ),
          ),
        ]),
      ]),
    );
  }
}

/// Adds or edits one program rule.
class ProgramRuleEditor extends ConsumerStatefulWidget {
  const ProgramRuleEditor({super.key, this.rule});
  final ProxifierRule? rule;
  @override
  ConsumerState<ProgramRuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends ConsumerState<ProgramRuleEditor> {
  late String _kind = widget.rule?.matchKind ?? 'exe_name';
  late final _pattern = TextEditingController(text: widget.rule?.pattern ?? '');
  late String _action = widget.rule?.action ?? 'force_group';
  late String? _group = widget.rule?.targetGroup;

  @override
  void dispose() {
    _pattern.dispose();
    super.dispose();
  }

  Future<void> _pickRunning() async {
    final s = ref.read(appStateProvider);
    final list = await s.tunService.processes();
    if (!mounted) return;
    final pick = await showModalBottomSheet<({String name, String? path})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => _ProcessPicker(list),
    );
    if (pick == null) return;
    setState(() {
      if (_kind == 'exe_path' && pick.path != null) {
        _pattern.text = pick.path!;
      } else {
        _kind = 'exe_name';
        _pattern.text = pick.name;
      }
    });
  }

  Future<void> _browse() async {
    final f = await FilePicker.pickFile(dialogTitle: tr('选择程序'), type: FileType.custom, allowedExtensions: const ['exe']);
    final path = f?.path;
    if (path == null) return;
    setState(() {
      _kind = 'exe_path';
      _pattern.text = path;
    });
  }

  Future<void> _save() async {
    final s = ref.read(appStateProvider);
    final p = _pattern.text.trim();
    if (p.isEmpty || RegExp('[,"\'\\x00-\\x1f]').hasMatch(p)) {
      snack(context, tr('程序名或路径不能为空，也不能含逗号和引号'));
      return;
    }
    if (_action == 'force_group' && _group == null) {
      snack(context, tr('请选择策略组'));
      return;
    }
    final force = _action == 'force_group';
    final r = widget.rule;
    if (r == null) {
      await s.processRules.add(
        name: p,
        matchKind: _kind,
        pattern: p,
        action: _action,
        targetProfileId: force ? s.active?.id : null,
        targetGroup: force ? _group : null,
      );
    } else {
      await s.processRules.update(r.id,
          matchKind: _kind, pattern: p, action: _action, targetProfileId: force ? s.active?.id : null, targetGroup: force ? _group : null);
    }
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final groups = [for (final g in s.groups) g.name];
    final m = Mimo.of(context);
    return MimoPageScaffold(
      appBar: mimoBar(context, widget.rule == null ? tr('添加程序规则') : tr('编辑程序规则'),
        actions: [
          if (widget.rule != null)
            prism.IconButton(
              tooltip: tr('删除'),
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                await s.processRules.delete(widget.rule!.id);
                if (context.mounted) Navigator.pop(context, true);
              },
            ),
        ],
      ),
      body: AdaptiveListView(padding: const EdgeInsets.only(top: 8, bottom: 16), children: [
        SettingsGroup(title: tr('程序'), children: [
          PrismTile(
            leading: const SizedBox(width: 36, child: Icon(Icons.list_alt_rounded)),
            title: Text(tr('从运行中的程序选择')),
            onTap: _pickRunning,
          ),
          PrismTile(
            leading: const SizedBox(width: 36, child: Icon(Icons.folder_open_rounded)),
            title: Text(tr('浏览 exe 文件')),
            onTap: _browse,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            child: MimoDropdownField<String>(
              key: ValueKey(_kind),
              initialValue: _kind,
              decoration: InputDecoration(labelText: tr('匹配方式')),
              items: [for (final k in const ['exe_name', 'exe_path', 'name_glob', 'path_glob']) DropdownMenuItem(value: k, child: Text(_kindLabel(k)))],
              onChanged: (v) => setState(() => _kind = v ?? _kind),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _kind == 'exe_name' || _kind == 'name_glob' ? tr('程序名') : tr('完整路径'),
                  style: TextStyle(color: m.muted, fontSize: 12.5),
                ),
                const SizedBox(height: 4),
                prism.TextField(
                  controller: _pattern,
                  decoration: prism.InputDecoration(
                    hintText: switch (_kind) {
                      'exe_path' => r'C:\Games\Game\Game.exe',
                      'name_glob' => 'Game*.exe',
                      'path_glob' => r'C:\Games\*\*.exe',
                      _ => 'Game.exe',
                    },
                  ),
                ),
              ],
            ),
          ),
        ]),
        SettingsGroup(title: tr('这个程序的流量'), children: [
            for (final (value, title, subtitle) in [
              ('force_group', tr('走指定的策略组'), null),
              ('follow_rules', tr('按配置规则'), tr('和没有程序规则时一样')),
              ('direct', tr('直连'), null),
              ('reject', tr('拒绝'), tr('这个程序不能联网')),
            ])
              PrismTile(
                selected: _action == value,
                leading: Icon(
                  _action == value
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                ),
                title: Text(title),
                subtitle: subtitle == null ? null : Text(subtitle),
                onTap: () => setState(() => _action = value),
              ),
            if (_action == 'force_group')
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: groups.isEmpty
                    ? Text(tr('当前配置还没有策略组'), style: TextStyle(color: m.muted))
                    : MimoDropdownField<String>(
                        key: ValueKey(_group),
                        initialValue: groups.contains(_group) ? _group : null,
                        decoration: InputDecoration(labelText: tr('策略组（属于当前配置「{0}」）', [s.active?.name ?? ''])),
                        items: [for (final g in groups) DropdownMenuItem(value: g, child: Text(g))],
                        onChanged: (v) => setState(() => _group = v),
                      ),
              ),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
          child: Text(
            tr('指定的策略组属于当前配置。切换到别的配置后，如果那里没有这个组（同名组也不会自动沿用），这个程序的新连接会被拒绝而不是直连，规则标红，重新选择即可。'),
            style: TextStyle(color: m.muted, fontSize: 12.5),
          ),
        ),
      ]),
      bottomBlur: true,
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: prism.FilledButton(onPressed: _save, child: Text(tr('保存'))),
        ),
      ),
    );
  }
}

class _ProcessPicker extends StatefulWidget {
  const _ProcessPicker(this.list);
  final List<({String name, String? path})> list;
  @override
  State<_ProcessPicker> createState() => _ProcessPickerState();
}

class _ProcessPickerState extends State<_ProcessPicker> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final q = _q.toLowerCase();
    final items = [
      for (final p in widget.list)
        if (q.isEmpty || p.name.toLowerCase().contains(q) || (p.path?.toLowerCase().contains(q) ?? false)) p,
    ];
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.75,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: prism.SearchField(
            autofocus: true,
            hintText: tr('搜索程序'),
            onChanged: (v) => setState(() => _q = v),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: items.length,
            itemBuilder: (c, i) => PrismTile(
              title: Text(items[i].name),
              subtitle: Text(items[i].path ?? tr('（没有权限读取路径）'),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: m.muted, fontSize: 12)),
              onTap: () => Navigator.pop(context, items[i]),
            ),
          ),
        ),
      ]),
    );
  }
}
