import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart';
import '../data/db.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'mimo_dropdown.dart';
import 'theme.dart';
import 'widgets.dart';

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

String _actionLabel(ProxifierRule r) => switch (r.action) {
      'force_group' => tr('策略组「{0}」', [r.targetGroup ?? '?']),
      'direct' => tr('直连'),
      'reject' => tr('拒绝'),
      _ => tr('按配置规则'),
    };

class _TunPageState extends ConsumerState<TunPage> {
  List<ProxifierRule> _rules = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
    ref.read(appStateProvider).refreshTunStatus();
  }

  Future<void> _load() async {
    final r = await ref.read(appStateProvider).processRules.all();
    if (mounted) setState(() => _rules = r);
  }

  Future<void> _run(Future<String?> Function() f, String ok) async {
    setState(() => _busy = true);
    final err = await f();
    if (!mounted) return;
    await ref.read(appStateProvider).refreshTunStatus();
    setState(() => _busy = false);
    if (mounted) snack(context, err ?? ok);
  }

  Future<void> _edit([ProxifierRule? r]) async {
    final changed = await push<bool>(context, _RuleEditor(rule: r));
    if (changed == true) {
      await ref.read(appStateProvider).processRulesChanged();
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final m = Mimo.of(context);
    final t = Theme.of(context);
    final st = s.tunStatus;
    final statusText = !st.installed
        ? tr('服务没有安装')
        : st.running
            ? tr('TUN 运行中 · {0} 条程序规则', [st.rules])
            : st.proxify
                ? tr('进程代理运行中（不开 TUN）· {0} 条程序规则', [st.rules])
                : tr('服务已安装，TUN 没有运行');
    return Scaffold(
      appBar: AppBar(title: Text(tr('TUN 与按程序分流'))),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(Icons.add_rounded),
        label: Text(tr('添加程序规则')),
      ),
      body: ListView(padding: const EdgeInsets.only(top: 8, bottom: 96), children: [
        SettingsGroup(title: tr('TUN 服务'), children: [
          ListTile(
            leading: IconBadge(Icons.shield_outlined, color: st.running ? m.good : (st.installed ? null : m.muted)),
            title: Text(statusText),
            subtitle: Text(
              st.stopped != null
                  ? tr('TUN 曾自动停止：{0}', [st.stopped])
                  : tr('一个只做 TUN 的 Windows 服务，只接受你这个账户的固定几条命令；订阅、脚本和规则都留在普通权限的内核里'),
            ),
          ),
          if (!st.installed)
            ListTile(
              leading: const SizedBox(width: 36, child: Icon(Icons.download_rounded)),
              title: Text(tr('安装服务')),
              subtitle: Text(tr('需要一次管理员授权：Windows 会弹出确认窗口')),
              enabled: !_busy,
              onTap: () => _run(s.tunService.install, tr('服务已安装')),
            )
          else
            ListTile(
              leading: const SizedBox(width: 36, child: Icon(Icons.delete_outline_rounded)),
              title: Text(tr('卸载服务')),
              enabled: !_busy,
              onTap: () async {
                if (!await confirm(context, tr('卸载 TUN 服务？'), tr('TUN 会停止，需要管理员授权。'), danger: true)) return;
                await s.setDesktopTun(false);
                await _run(s.tunService.uninstall, tr('服务已卸载'));
              },
            ),
          SwitchListTile(
            value: s.settings.desktopTun,
            title: Text(tr('使用 TUN')),
            subtitle: Text(s.settings.desktopTun
                ? tr('连接时所有程序都经过 TUN，下面的程序规则生效')
                : tr('关闭时只用系统代理 / 本地端口，程序规则不生效')),
            onChanged: !st.installed || _busy
                ? null
                : (v) async {
                    setState(() => _busy = true);
                    await s.setDesktopTun(v);
                    if (mounted) setState(() => _busy = false);
                  },
          ),
          SwitchListTile(
            value: s.settings.desktopProxify,
            title: Text(tr('进程代理（不开 TUN，M6a 预览）')),
            subtitle: Text(tr('只接管下面规则里的程序，系统路由不变；需要服务目录里有 WinDivert（见 docs/M6a.md）')),
            onChanged: !st.installed || _busy
                ? null
                : (v) async {
                    setState(() => _busy = true);
                    await s.setDesktopProxify(v);
                    if (mounted) setState(() => _busy = false);
                  },
          ),
          if (st.proxify)
            ListTile(
              leading: const SizedBox(width: 36, child: Icon(Icons.query_stats_rounded)),
              title: Text(tr('进程代理计数')),
              subtitle: Text([for (final e in st.stats.entries) '${e.key} ${e.value}'].join(' · ')),
              trailing: IconButton(icon: const Icon(Icons.refresh_rounded), onPressed: s.refreshTunStatus),
            ),
          ListTile(
            leading: const SizedBox(width: 36, child: Icon(Icons.layers_outlined)),
            title: Text(tr('协议栈')),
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
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 14),
          child: Text(
            s.settings.desktopProxify && !s.settings.desktopTun
                ? tr('不开 TUN 的进程代理：只有下面规则匹配到的程序被接管（从上到下），其余程序和系统路由都不变。')
                : tr('TUN 模式下的进程规则：程序的流量先按这里匹配（从上到下），没有匹配到的按当前配置的规则走。MimoX 自己的内核和 Xray 总是直连，不会绕回 TUN。'),
            style: TextStyle(color: m.muted, fontSize: 12.5),
          ),
        ),
        SettingsGroup(title: tr('程序规则'), children: [
          if (_rules.isEmpty)
            ListTile(
              leading: IconBadge(Icons.apps_rounded, color: m.muted),
              title: Text(tr('还没有程序规则')),
              subtitle: Text(tr('例如让某个游戏总是走「游戏」策略组，让更新程序直连')),
            ),
          for (final r in _rules)
            ListTile(
              leading: IconBadge(Icons.apps_rounded, color: s.tunProblems.containsKey(r.id) ? t.colorScheme.error : null),
              title: Text(r.pattern, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                s.tunProblems[r.id] ?? '${_kindLabel(r.matchKind)} · ${_actionLabel(r)}',
                style: s.tunProblems.containsKey(r.id) ? TextStyle(color: t.colorScheme.error) : null,
              ),
              trailing: Switch(
                value: r.enabled,
                onChanged: (v) async {
                  await s.processRules.update(r.id, enabled: v);
                  await s.processRulesChanged();
                  await _load();
                },
              ),
              onTap: () => _edit(r),
            ),
        ]),
      ]),
    );
  }
}

/// Adds or edits one program rule.
class _RuleEditor extends ConsumerStatefulWidget {
  const _RuleEditor({this.rule});
  final ProxifierRule? rule;
  @override
  ConsumerState<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends ConsumerState<_RuleEditor> {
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
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.rule == null ? tr('添加程序规则') : tr('编辑程序规则')),
        actions: [
          if (widget.rule != null)
            IconButton(
              tooltip: tr('删除'),
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                await s.processRules.delete(widget.rule!.id);
                if (context.mounted) Navigator.pop(context, true);
              },
            ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.only(top: 8, bottom: 16), children: [
        SettingsGroup(title: tr('程序'), children: [
          ListTile(
            leading: const SizedBox(width: 36, child: Icon(Icons.list_alt_rounded)),
            title: Text(tr('从运行中的程序选择')),
            onTap: _pickRunning,
          ),
          ListTile(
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
            child: TextField(
              controller: _pattern,
              decoration: InputDecoration(
                labelText: _kind == 'exe_name' || _kind == 'name_glob' ? tr('程序名') : tr('完整路径'),
                hintText: switch (_kind) {
                  'exe_path' => r'C:\Games\Game\Game.exe',
                  'name_glob' => 'Game*.exe',
                  'path_glob' => r'C:\Games\*\*.exe',
                  _ => 'Game.exe',
                },
              ),
            ),
          ),
        ]),
        RadioGroup<String>(
          groupValue: _action,
          onChanged: (v) => setState(() => _action = v ?? _action),
          child: SettingsGroup(title: tr('这个程序的流量'), children: [
            RadioListTile(value: 'force_group', title: Text(tr('走指定的策略组'))),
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
            RadioListTile(value: 'follow_rules', title: Text(tr('按配置规则')), subtitle: Text(tr('和没有程序规则时一样'))),
            RadioListTile(value: 'direct', title: Text(tr('直连'))),
            RadioListTile(value: 'reject', title: Text(tr('拒绝')), subtitle: Text(tr('这个程序不能联网'))),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
          child: Text(
            tr('指定的策略组属于当前配置。切换到别的配置后，如果那里没有这个组（同名组也不会自动沿用），这个程序的新连接会被拒绝而不是直连，规则标红，重新选择即可。'),
            style: TextStyle(color: m.muted, fontSize: 12.5),
          ),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(onPressed: _save, child: Text(tr('保存'))),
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
          child: TextField(
            autofocus: true,
            decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr('搜索程序')),
            onChanged: (v) => setState(() => _q = v),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: items.length,
            itemBuilder: (c, i) => ListTile(
              dense: true,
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
