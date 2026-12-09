import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'prism_menu.dart';
import 'prism_tiles.dart';

/// F-PRO-9 + SPEC §3.4: nodes added to this profile's groups from the node
/// library or from other subscriptions. Same reference mechanism; the node
/// stays owned by its source and follows that source's updates.
class CompositionPage extends ConsumerStatefulWidget {
  const CompositionPage({super.key, required this.profile});
  final Profile profile;
  @override
  ConsumerState<CompositionPage> createState() => _CompositionPageState();
}

class _CompositionPageState extends ConsumerState<CompositionPage> {
  List<(GroupAddition, Node?)>? _rows;
  List<String> _groups = const [];
  Map<int, String> _owners = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = ref.read(appStateProvider);
    final rows = await s.repo.additionsOf(widget.profile.id);
    final input = await s.repo.buildGenInput(widget.profile.id);
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _groups = [for (final g in input.groups) g.name];
      _owners = {
        for (final p in s.profiles)
          p.id: p.kind == 'library' ? tr('节点库') : p.name,
      };
    });
  }

  Future<void> _change(Future<void> Function() body) async {
    final s = ref.read(appStateProvider);
    if (s.active?.id == widget.profile.id) {
      await s.change(body);
    } else {
      await body();
    }
    await _load();
  }

  Future<void> _add() async {
    final s = ref.read(appStateProvider);
    final picked = await push<List<int>>(
      context,
      _NodePicker(profileId: widget.profile.id),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final group = await _pickGroup(tr('加入哪个策略组？'));
    if (group == null) return;
    await _change(() async {
      for (final id in picked) {
        await s.repo.addToGroup(widget.profile.id, group, id);
      }
    });
    if (mounted) {
      snack(context, tr('已把 {0} 个节点加入「{1}」', [picked.length, group]));
    }
  }

  Future<String?> _pickGroup(String title) => prism.showFloatingDialog<String>(
    context: context,
    child: Builder(
      builder: (c) => prism.AlertDialog(
        title: title,
        actions: [
          prism.TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(tr('取消')),
          ),
        ],
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final g in _groups)
                prism.TextButton(
                  onPressed: () => Navigator.pop(c, g),
                  child: Text(g, overflow: TextOverflow.ellipsis),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final rows = _rows;
    return MimoPageScaffold(
      appBar: mimoBar(context, tr('「{0}」的加入节点', [widget.profile.name])),
      // Kept Material: prism_ui has no floating action button.
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _groups.isEmpty ? null : _add,
        icon: const Icon(Icons.add),
        label: Text(tr('从其他来源加入')),
      ),
      body: rows == null || rows.isEmpty
          ? Builder(builder: (context) => Padding(
              padding: MimoPageInsets.padding(context),
              child: rows == null
                  ? const Center(child: prism.ActivityIndicator())
                  : Empty(
                      Icons.call_merge,
                      tr('可以把节点库或其他订阅里的节点加入这个配置的策略组。\n它们仍然跟随各自的来源更新。'),
                    ),
            ))
          : AdaptiveListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                for (final (a, n) in rows)
                  PrismTile(
                    leading: Icon(
                      a.orphaned ? Icons.link_off : Icons.call_merge,
                      color: a.orphaned
                          ? Theme.of(context).colorScheme.error
                          : null,
                    ),
                    title: Text(
                      n == null ? tr('已删除的节点') : (n.remark ?? n.upstreamName),
                    ),
                    subtitle: Text(
                      [
                        tr('来自 {0}', [
                          n == null ? '?' : _owners[n.ownerProfile] ?? '?',
                        ]),
                        a.orphaned
                            ? tr('目标组「{0}」已不存在，请重新选择', [a.groupName])
                            : tr('加入「{0}」', [a.groupName]),
                        if (n?.stale ?? false) tr('已从来源移除'),
                      ].join(' · '),
                    ),
                    // Kept Material: prism has no popup-menu equivalent that
                    trailing: PrismMenuButton(
                      tooltip: tr('更多'),
                      icon: const Icon(Icons.more_vert_rounded),
                      items: () => [
                        prism.PopupMenuItem(
                          label: tr('换一个组'),
                          onPressed: () async {
                            final g = await _pickGroup(tr('改为加入哪个组？'));
                            if (g != null) {
                              await _change(() => s.repo.moveAddition(a.id, g));
                            }
                          },
                        ),
                        prism.PopupMenuItem(
                          label: tr('移出'),
                          danger: true,
                          onPressed: () => _change(() => s.repo.removeAddition(a.id)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

class _NodePicker extends ConsumerStatefulWidget {
  const _NodePicker({required this.profileId});
  final int profileId;
  @override
  ConsumerState<_NodePicker> createState() => _NodePickerState();
}

class _NodePickerState extends ConsumerState<_NodePicker> {
  List<(Profile, List<Node>)>? _sources;
  final _sel = <int>{};
  String _q = '';

  @override
  void initState() {
    super.initState();
    ref.read(appStateProvider).repo.nodesOutside(widget.profileId).then((v) {
      if (mounted) setState(() => _sources = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.toLowerCase();
    final sources = _sources;
    return MimoPageScaffold(
      appBar: mimoBar(context, tr('选择节点'),
        actions: [
          prism.TextButton(
            onPressed: _sel.isEmpty
                ? null
                : () => Navigator.pop(context, _sel.toList()),
            child: Text(tr('确定（{0}）', [_sel.length])),
          ),
        ],
      ),
      body: Builder(builder: (context) => Padding(
        padding: MimoPageInsets.padding(context),
        child: sources == null
          ? const Center(child: prism.ActivityIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: prism.SearchField(
                    hintText: tr('搜索节点'),
                    onChanged: (v) => setState(() => _q = v.trim()),
                  ),
                ),
                Expanded(
                  child: MimoScrollEdges(bottom: false, child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      for (final (p, nodes) in sources)
                        if (nodes.isNotEmpty) ...[
                          SectionTitle(
                            p.kind == 'library' ? tr('节点库') : p.name,
                          ),
                          for (final n in nodes)
                            if (q.isEmpty ||
                                (n.remark ?? n.upstreamName)
                                    .toLowerCase()
                                    .contains(q))
                              PrismTile(
                                leading: prism.Checkbox(
                                  value: _sel.contains(n.id),
                                  onChanged: (v) => setState(
                                    () => v! ? _sel.add(n.id) : _sel.remove(n.id),
                                  ),
                                ),
                                title: Text(n.remark ?? n.upstreamName),
                                subtitle: Text(n.type),
                                onTap: () => setState(
                                  () => _sel.contains(n.id)
                                      ? _sel.remove(n.id)
                                      : _sel.add(n.id),
                                ),
                              ),
                        ],
                    ],
                  )),
                ),
              ],
            ),
      )),
    );
  }
}

/// Used by the profile card menu.
Future<void> openComposition(BuildContext context, AppState s, Profile p) =>
    push(context, CompositionPage(profile: p));
