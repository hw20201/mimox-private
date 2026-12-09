import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../core_bridge/tun_service.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'mimo_dropdown.dart';
import 'theme.dart';
import 'card_panel.dart';
import 'widgets.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';

/// One program chosen in the picker, as a rule pattern.
class PickedProgram {
  const PickedProgram({required this.name, required this.matchKind, required this.pattern, this.icon});
  final String name, matchKind, pattern;
  final Uint8List? icon;
}

/// A rule pattern covering everything inside [dir].
String folderPattern(String dir) => '${dir.replaceAll(RegExp(r'[\\/]+$'), '')}\\*';

/// True for a rule made from a folder (the picker's apps and games).
bool isFolderPattern(String kind, String pattern) => kind == 'path_glob' && pattern.endsWith(r'\*') && !pattern.substring(0, pattern.length - 2).contains('*');

/// Picks programs and adds a rule for each, with the one action the user
/// chooses for all of them. Returns how many rules were added.
Future<int> addProgramsFlow(BuildContext context, AppState s) async {
  final existing = {for (final r in await s.processRules.all()) r.pattern.toLowerCase()};
  if (!context.mounted) return 0;
  // Wide windows: a floating window over the page instead of a new page.
  final sz = MediaQuery.sizeOf(context);
  final picked = sz.width >= 700
      ? await showCardPanel<List<PickedProgram>>(
          context,
          width: 960,
          maxHeight: 720,
          builder: (_) => SizedBox(height: 720, child: ProgramPickerPage(existing: existing)),
        )
      : await push<List<PickedProgram>>(context, ProgramPickerPage(existing: existing));
  if (picked == null || picked.isEmpty || !context.mounted) return 0;
  final action = await prism.showSheet<({String action, String? group})>(
    context: context,
    builder: (_) => _ActionSheet(s: s, count: picked.length),
  );
  if (action == null) return 0;
  final force = action.action == 'force_group';
  for (final p in picked) {
    await s.processRules.add(
      name: p.name,
      matchKind: p.matchKind,
      pattern: p.pattern,
      action: action.action,
      targetProfileId: force ? s.active?.id : null,
      targetGroup: force ? action.group : null,
    );
  }
  await s.processRulesChanged();
  return picked.length;
}

/// 选择程序 (desktop): installed apps and games found on this PC (Uninstall
/// entries, Steam, Epic, with their icons), the running programs, or any
/// exe / folder by hand. Apps and games become a rule for their whole
/// folder, so launchers, helpers and updated exe names are all covered.
class ProgramPickerPage extends ConsumerStatefulWidget {
  const ProgramPickerPage({super.key, this.existing = const {}});

  /// Patterns (lower case) that already have a rule.
  final Set<String> existing;
  @override
  ConsumerState<ProgramPickerPage> createState() => _ProgramPickerPageState();
}

class _Item {
  _Item(this.p, this.sub);
  final PickedProgram p;
  final String sub;
}

class _ProgramPickerPageState extends ConsumerState<ProgramPickerPage> {
  List<InstalledProgram>? _apps;
  List<RunningProgram>? _running;
  String? _error;
  String _q = '';
  bool _system = false;
  final _sel = <String, PickedProgram>{}; // pattern (lower) → pick

  @override
  void initState() {
    super.initState();
    final t = ref.read(appStateProvider).tunService;
    t.apps().then((a) {
      if (mounted) setState(() => _apps = a);
    }).catchError((Object e) {
      if (mounted) setState(() => _error = '$e');
    });
    _loadRunning();
  }

  Future<void> _loadRunning() async {
    try {
      final r = await ref.read(appStateProvider).tunService.running();
      if (mounted) setState(() => _running = r);
    } catch (e) {
      if (mounted) setState(() => _running = const []);
    }
  }

  static bool _isSystem(String? path) {
    if (path == null) return true;
    final p = path.toLowerCase();
    return p.startsWith(r'c:\windows\') || p.contains(r'\windowsapps\') || p.contains(r'\microsoft\edgewebview\');
  }

  List<_Item> _installed(bool games) => [
        for (final a in _apps ?? const <InstalledProgram>[])
          if (a.game == games)
            _Item(PickedProgram(name: a.name, matchKind: 'path_glob', pattern: folderPattern(a.dir), icon: a.icon), a.dir),
      ];

  List<_Item> _runningItems() {
    final seen = <String>{};
    return [
      for (final r in _running ?? const <RunningProgram>[])
        if ((_system || !_isSystem(r.path)) && seen.add((r.path ?? r.name).toLowerCase()))
          _Item(
            r.path == null
                ? PickedProgram(name: r.name, matchKind: 'exe_name', pattern: r.name, icon: r.icon)
                : PickedProgram(name: r.name, matchKind: 'exe_path', pattern: r.path!, icon: r.icon),
            r.path ?? tr('（没有权限读取路径，按程序名匹配）'),
          ),
    ];
  }

  void _toggle(PickedProgram p) => setState(() {
        final k = p.pattern.toLowerCase();
        _sel.containsKey(k) ? _sel.remove(k) : _sel[k] = p;
      });

  Future<void> _browseExe() async {
    final f = await FilePicker.pickFile(dialogTitle: tr('选择程序'), type: FileType.custom, allowedExtensions: const ['exe']);
    final path = f?.path;
    if (path == null || !mounted) return;
    Navigator.pop(context, [
      ..._sel.values,
      PickedProgram(name: path.split(RegExp(r'[\\/]')).last, matchKind: 'exe_path', pattern: path),
    ]);
  }

  Future<void> _browseFolder() async {
    final uri = await FilePicker.pickDirectory(dialogTitle: tr('选择文件夹：里面的所有程序都按这条规则走'));
    if (uri == null || !mounted) return;
    final dir = uri.toFilePath(windows: true);
    Navigator.pop(context, [
      ..._sel.values,
      PickedProgram(name: dir.split(RegExp(r'[\\/]')).last, matchKind: 'path_glob', pattern: folderPattern(dir)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final q = _q.toLowerCase();
    List<_Item> filter(List<_Item> l) => [
          for (final i in l)
            if (q.isEmpty || i.p.name.toLowerCase().contains(q) || i.sub.toLowerCase().contains(q)) i,
        ];
    Widget list(List<_Item>? items, {String? empty, bool headerInset = true}) {
      Widget status(Widget child) => headerInset
          ? Builder(builder: (context) => Padding(
              padding: MimoPageInsets.padding(context), child: child))
          : child;
      if (items == null) {
        return status(_error != null
            ? Center(child: Text(_error!, style: TextStyle(color: m.muted)))
            : const Center(child: prism.ActivityIndicator()));
      }
      final shown = filter(items);
      if (shown.isEmpty) return status(Center(child: Text(empty ?? tr('没有找到'), style: TextStyle(color: m.muted))));
      return LayoutBuilder(builder: (context, c) {
        final cols = (c.maxWidth / 360).floor().clamp(1, 4);
        return GridView.builder(
          padding: headerInset
              ? MimoPageInsets.padding(context, const EdgeInsets.fromLTRB(12, 4, 12, 96))
              : const EdgeInsets.fromLTRB(12, 4, 12, 96),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisExtent: 64, crossAxisSpacing: 8),
          itemCount: shown.length,
          itemBuilder: (context, i) {
            final it = shown[i];
            final k = it.p.pattern.toLowerCase();
            final added = widget.existing.contains(k);
            return _ProgramTile(
              item: it,
              selected: added || _sel.containsKey(k),
              added: added,
              onTap: added ? null : () => _toggle(it.p),
            );
          },
        );
      });
    }

    return PrismBridge(child: DefaultTabController(
      length: 3,
      child: MimoPageScaffold(
        appBar: mimoBar(context, tr('选择程序'),
          actions: [
            prism.TextButton.icon(onPressed: _browseExe, icon: const Icon(Icons.description_outlined, size: 18), label: Text(tr('浏览 exe'))),
            prism.TextButton.icon(onPressed: _browseFolder, icon: const Icon(Icons.folder_open_rounded, size: 18), label: Text(tr('选文件夹'))),
            const SizedBox(width: 8),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(104),
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: prism.SearchField(
                  hintText: tr('搜索程序或路径'),
                  onChanged: (v) => setState(() => _q = v.trim()),
                ),
              ),
              TabBar(tabs: [
                Tab(text: tr('应用 {0}', [_apps == null ? '' : _installed(false).length])),
                Tab(text: tr('游戏 {0}', [_apps == null ? '' : _installed(true).length])),
                Tab(text: tr('正在运行')),
              ]),
            ]),
          ),
        ),
        body: TabBarView(children: [
          list(_apps == null ? null : _installed(false)),
          list(_apps == null ? null : _installed(true), empty: tr('没有找到 Steam / Epic / GOG 游戏。别的游戏在「应用」里，或者用「选文件夹」')),
          Builder(builder: (context) => Padding(
            padding: MimoPageInsets.padding(context),
            child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Row(children: [
                prism.Chip(
                  label: tr('显示系统进程'),
                  selected: _system,
                  onPressed: () => setState(() => _system = !_system),
                ),
                const Spacer(),
                prism.IconButton(tooltip: tr('刷新'), onPressed: _loadRunning, icon: const Icon(Icons.refresh_rounded)),
              ]),
            ),
            Expanded(child: MimoScrollEdges(bottom: false, child: list(_running == null ? null : _runningItems(), headerInset: false))),
          ]),
          )),
        ]),
        bottomBlur: true,
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(children: [
              Expanded(
                child: Text(
                  _sel.isEmpty ? tr('应用和游戏按整个文件夹匹配：启动器、子进程和更新后的程序都包括在内') : tr('已选 {0} 个', [_sel.length]),
                  style: TextStyle(color: m.muted, fontSize: 12.5),
                ),
              ),
              const SizedBox(width: 12),
              prism.FilledButton(
                onPressed: _sel.isEmpty ? null : () => Navigator.pop(context, _sel.values.toList()),
                child: Text(tr('下一步')),
              ),
            ]),
          ),
        ),
      ),
    ));
  }
}

class _ProgramTile extends StatelessWidget {
  const _ProgramTile({required this.item, required this.selected, required this.added, this.onTap});
  final _Item item;
  final bool selected, added;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final icon = item.p.icon;
    return prism.PressRegion(
      onTap: onTap,
      shape: prism.AppShape.all(kRadiusSmall),
      fill: selected && !added ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.10) : null,
      overlay: prism.PressRegion.pressOverlay,
      child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(children: [
            SizedBox(
              width: 36,
              height: 36,
              child: icon != null
                  ? Image.memory(icon, width: 32, height: 32, filterQuality: FilterQuality.medium, gaplessPlayback: true)
                  : IconBadge(Icons.apps_rounded, size: 32, color: m.muted),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(added ? tr('已有规则') : item.sub,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: m.muted, fontSize: 11.5)),
                ],
              ),
            ),
            prism.Checkbox(value: selected, onChanged: onTap == null ? null : (_) => onTap!()),
          ]),
        ),
    );
  }
}

/// What the picked programs' traffic does (one choice for all).
class _ActionSheet extends StatefulWidget {
  const _ActionSheet({required this.s, required this.count});
  final AppState s;
  final int count;
  @override
  State<_ActionSheet> createState() => _ActionSheetState();
}

class _ActionSheetState extends State<_ActionSheet> {
  String _action = 'follow_rules';
  String? _group;

  /// One choice row: prism has no radio, so the row carries the tick icon.
  Widget _choice(String value, String title, [String? subtitle]) {
    final m = Mimo.of(context);
    final on = _action == value;
    return PrismTile(
      leading: Icon(
        on ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
        color: on ? Theme.of(context).colorScheme.primary : m.muted,
      ),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      onTap: () => setState(() => _action = value),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groups = [for (final g in widget.s.groups) g.name];
    final m = Mimo.of(context);
    // The group dropdown is still a Material widget: prism's sheet does not
    // bring a Material ancestor of its own.
    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(tr('这 {0} 个程序的流量', [widget.count]), style: Theme.of(context).textTheme.titleMedium),
            ),
            _choice('follow_rules', tr('按配置规则'), tr('和浏览器一样按当前配置的规则分流')),
            _choice('force_group', tr('走指定的策略组'), tr('例如游戏总是走「游戏」组')),
            if (_action == 'force_group')
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: groups.isEmpty
                    ? Text(tr('连接后才能选择策略组；也可以先选「按配置规则」，以后再改'), style: TextStyle(color: m.muted))
                    : MimoDropdownField<String>(
                        initialValue: _group,
                        decoration: InputDecoration(labelText: tr('策略组（属于当前配置「{0}」）', [widget.s.active?.name ?? ''])),
                        items: [for (final g in groups) DropdownMenuItem(value: g, child: Text(g))],
                        onChanged: (v) => setState(() => _group = v),
                      ),
              ),
            _choice('direct', tr('直连')),
            _choice('reject', tr('拒绝'), tr('这些程序不能联网')),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
              child: prism.FilledButton(
                onPressed: _action == 'force_group' && _group == null
                    ? null
                    : () => Navigator.pop(context, (action: _action, group: _group)),
                child: Text(tr('添加 {0} 条规则', [widget.count])),
              ),
            ),
          ]),
        ),
      ),
      ));
  }
}
