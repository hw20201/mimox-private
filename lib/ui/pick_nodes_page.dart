import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../data/db.dart';
import '../domain/geo_region.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'theme.dart';
import 'widgets.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_tiles.dart';

/// docs/M3.2.md R7: pick nodes from any subscription into the node library.
/// Picks are references: the nodes keep following their subscription.
class PickNodesPage extends ConsumerStatefulWidget {
  const PickNodesPage({super.key});
  @override
  ConsumerState<PickNodesPage> createState() => _PickNodesPageState();
}

class _Source {
  _Source(this.profile, this.nodes);
  final Profile profile;
  final List<Node> nodes;
}

class _PickNodesPageState extends ConsumerState<PickNodesPage> {
  List<_Source>? _sources;
  final _sel = <int>{};
  final _open = <int>{};
  String _q = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = ref.read(appStateProvider);
    final picked = await s.repo.libraryPickIds();
    final out = <_Source>[];
    for (final p in s.profiles) {
      if (p.kind == 'library') continue;
      final nodes = [
        for (final n in await s.repo.nodesOf(p.id))
          if (n.mihomoSpec != null || n.xrayOutbound != null) n,
      ];
      if (nodes.isNotEmpty) out.add(_Source(p, nodes));
    }
    if (!mounted) return;
    setState(() {
      _sources = out;
      _sel.addAll(picked);
      // Open the sources that already have picks, or the first one.
      _open.addAll([
        for (final src in out)
          if (src.nodes.any((n) => picked.contains(n.id))) src.profile.id,
      ]);
      if (_open.isEmpty && out.isNotEmpty) _open.add(out.first.profile.id);
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final s = ref.read(appStateProvider);
    // Own nodes in the library stay; kept picks keep their place, new ones
    // follow in the order the sources list them.
    final subIds = {
      for (final src in _sources!)
        for (final n in src.nodes) n.id,
    };
    final current = await s.repo.libraryPickIds();
    final ids = [
      for (final id in current)
        if (!subIds.contains(id) || _sel.contains(id)) id,
      for (final src in _sources!)
        for (final n in src.nodes)
          if (_sel.contains(n.id) && !current.contains(n.id)) n.id,
    ];
    await s.setLibraryPicks(ids);
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final srcs = _sources;
    final q = _q.toLowerCase();
    return MimoPageScaffold(
      appBar: mimoBar(context, tr('挑选节点到节点库'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: prism.FilledButton(
              onPressed: srcs == null || _saving ? null : _save,
              child: Text(tr('保存（{0}）', [_sel.length])),
            ),
          ),
        ],
      ),
      body: Builder(builder: (context) => srcs == null || srcs.isEmpty
          ? Padding(
              padding: MimoPageInsets.padding(context),
              child: srcs == null
                  ? const Center(child: prism.ActivityIndicator())
                  : Empty(Icons.cloud_off_outlined, tr('还没有可挑选的来源。先导入订阅或本地文件。')),
            )
          : ListView(
              padding: MimoPageInsets.padding(context, const EdgeInsets.fromLTRB(16, 4, 16, 32)),
              children: [
                prism.SearchField(
                  hintText: tr('搜索节点名称、地区或协议'),
                  onChanged: (v) => setState(() => _q = v),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
                  child: Text(
                    tr('挑选的节点是引用：订阅更新后参数自动跟随，你的修改照样保留；被机场删除的会标为「已移除」。'),
                    style: TextStyle(color: m.muted, fontSize: 12),
                  ),
                ),
                for (final src in srcs) ..._source(context, src, q),
              ],
            )),
    );
  }

  List<Widget> _source(BuildContext context, _Source src, String q) {
    final m = Mimo.of(context);
    final nodes = [
      for (final n in src.nodes)
        if (q.isEmpty ||
            (n.remark ?? n.upstreamName).toLowerCase().contains(q) ||
            n.type.contains(q) ||
            (regionOf(n.upstreamName)?.zh.contains(q) ?? false))
          n,
    ];
    if (nodes.isEmpty) return const [];
    final open = _open.contains(src.profile.id) || q.isNotEmpty;
    final picked = nodes.where((n) => _sel.contains(n.id)).length;
    final all = picked == nodes.length;
    return [
      const SizedBox(height: 8),
      Panel(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            PrismTile(
              leading: IconBadge(
                src.profile.kind == 'local_yaml'
                    ? Icons.description_rounded
                    : Icons.cloud_rounded,
                size: 34,
              ),
              title: Text(
                src.profile.name,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(tr('已选 {0} / {1}', [picked, nodes.length])),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  prism.TextButton(
                    onPressed: () => setState(
                      () => all
                          ? _sel.removeAll(nodes.map((n) => n.id))
                          : _sel.addAll(nodes.map((n) => n.id)),
                    ),
                    child: Text(all ? tr('全不选') : tr('全选')),
                  ),
                  Icon(
                    open
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: m.muted,
                  ),
                ],
              ),
              onTap: () => setState(
                () => _open.contains(src.profile.id)
                    ? _open.remove(src.profile.id)
                    : _open.add(src.profile.id),
              ),
            ),
            if (open)
              for (final n in nodes)
                PrismTile(
                  title: Text(
                    n.remark ?? n.upstreamName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: n.stale ? TextStyle(color: m.muted) : null,
                  ),
                  subtitle: Row(
                    children: [
                      Text(
                        n.type,
                        style: TextStyle(color: m.muted, fontSize: 11.5),
                      ),
                      const SizedBox(width: 6),
                      NodeTags(n),
                      if (n.stale) ...[
                        const SizedBox(width: 6),
                        Tag(tr('已移除'), color: m.muted),
                      ],
                    ],
                  ),
                  trailing: prism.Checkbox(
                    value: _sel.contains(n.id),
                    onChanged: (v) =>
                        setState(() => v! ? _sel.add(n.id) : _sel.remove(n.id)),
                  ),
                  onTap: () => setState(
                    () => _sel.contains(n.id)
                        ? _sel.remove(n.id)
                        : _sel.add(n.id),
                  ),
                ),
          ],
        ),
      ),
    ];
  }
}
