import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../data/db.dart';
import 'common.dart';
import 'node_builder_page.dart';
import 'node_page.dart';
import 'prism_tiles.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';

/// The nodes of one profile (library or subscription): search, stale
/// clean-up (F-PRX-11) and resolving "待确认" nodes (SPEC §3.5).
class NodesPage extends ConsumerStatefulWidget {
  const NodesPage({super.key, required this.profileId});
  final int profileId;
  @override
  ConsumerState<NodesPage> createState() => _NodesPageState();
}

class _NodesPageState extends ConsumerState<NodesPage> {
  String _q = '';
  Future<List<Node>>? _future;
  int? _rev;

  void _reload(AppState s) {
    _rev = s.dataRevision;
    _future = s.repo.nodesOf(widget.profileId);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    if (_future == null || _rev != s.dataRevision) {
      _reload(s);
    }
    final p = s.profiles.where((x) => x.id == widget.profileId).firstOrNull;
    final isLib = p?.kind == 'library';
    return FutureBuilder<List<Node>>(
      future: _future,
      builder: (context, snap) {
        final all = snap.data ?? const <Node>[];
        final review = all.where((n) => n.needsReview).toList();
        final stale = all.where((n) => n.stale).toList();
        final q = _q.toLowerCase();
        final shown = [
          for (final n in all)
            if (!n.needsReview &&
                (q.isEmpty ||
                    (n.remark ?? n.upstreamName).toLowerCase().contains(q) ||
                    n.type.contains(q)))
              n,
        ];
        return MimoPageScaffold(
          appBar: mimoBar(context, isLib ? tr('节点库') : tr('{0} 的节点', [p?.name ?? '']),
            actions: [
              if (stale.isNotEmpty)
                prism.TextButton(
                  onPressed: () async {
                    if (await confirm(
                      context,
                      tr('清理已移除的节点？'),
                      tr('{0} 个节点已不在订阅里。清理后，它们的备注、选择和加入的组都会一起删除。', [
                        stale.length,
                      ]),
                      ok: tr('清理'),
                      danger: true,
                    )) {
                      await s.editNodes(
                        () => s.repo.purgeStale(widget.profileId),
                      );
                      if (mounted) setState(() => _reload(s));
                    }
                  },
                  child: Text(tr('清理已移除（{0}）', [stale.length])),
                ),
            ],
          ),
          bottomBlur: isLib,
          floatingActionButton: isLib
              ? FloatingActionButton.extended(
                  onPressed: () async {
                    await push(context, const NodeBuilderPage());
                    if (mounted) setState(() => _reload(s));
                  },
                  icon: const Icon(Icons.add),
                  label: Text(tr('新建节点')),
                )
              : null,
          body: AdaptiveListView(
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: prism.TextField(
                  decoration: prism.InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: tr('搜索名称或协议'),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _q = v.trim()),
                ),
              ),
              if (review.isNotEmpty) ...[
                SectionTitle(tr('待确认')),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    tr('订阅更新后无法确定这些节点变成了哪一个（例如两个同名节点同时变化）。你的数据还在它们身上，请指定去向。'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                for (final n in review)
                  _ReviewTile(
                    s: s,
                    n: n,
                    candidates: [
                      for (final c in all)
                        if (!c.stale) c,
                    ],
                    onDone: () {
                      if (mounted) setState(() => _reload(s));
                    },
                  ),
              ],
              SectionTitle(tr('{0} 个节点', [shown.length])),
              if (snap.connectionState == ConnectionState.done && all.isEmpty)
                Empty(Icons.inbox_outlined, tr('还没有节点')),
              for (final n in shown)
                PrismTile(
                  leading: Icon(
                    n.favorite ? Icons.star : Icons.dns_outlined,
                    color: n.favorite
                        ? Theme.of(context).colorScheme.tertiary
                        : null,
                  ),
                  title: Text(
                    n.remark ?? n.upstreamName,
                    style: n.stale
                        ? TextStyle(
                            color: Theme.of(context).colorScheme.outline,
                          )
                        : null,
                  ),
                  subtitle: Text(
                    [
                      n.type,
                      if (n.remark != null) tr('原名 {0}', [n.upstreamName]),
                      if (n.userPatch != null) tr('已修改'),
                    ].join(' · '),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      NodeTags(n),
                      if (n.stale) ...[
                        const SizedBox(width: 6),
                        Tag(
                          tr('已移除'),
                          color: Theme.of(context).colorScheme.outline,
                        ),
                      ],
                    ],
                  ),
                  onTap: () async {
                    await push(context, NodePage(nodeId: n.id));
                    if (mounted) setState(() => _reload(s));
                  },
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ReviewTile extends StatelessWidget {
  const _ReviewTile({
    required this.s,
    required this.n,
    required this.candidates,
    required this.onDone,
  });
  final AppState s;
  final Node n;
  final List<Node> candidates;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: prism.Card(
        inert: true,
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              n.remark ?? n.upstreamName,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              tr('{0} · 原名 {1}', [n.type, n.upstreamName]),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              children: [
                prism.TextButton(
                  onPressed: () async {
                    final to = await showDialog<Node>(
                      context: context,
                      builder: (c) => SimpleDialog(
                        title: Text(tr('它现在是哪个节点？')),
                        children: [
                          for (final c2 in candidates)
                            SimpleDialogOption(
                              onPressed: () => Navigator.pop(c, c2),
                              child: Text(
                                tr('{0}（{1}）', [c2.upstreamName, c2.type]),
                              ),
                            ),
                        ],
                      ),
                    );
                    if (to == null) return;
                    await s.editNodes(() => s.repo.transferNode(n.id, to.id));
                    onDone();
                  },
                  child: Text(tr('转移到…')),
                ),
                prism.TextButton(
                  onPressed: () async {
                    await s.repo.keepNode(n.id);
                    onDone();
                  },
                  child: Text(tr('保留')),
                ),
                prism.TextButton(
                  onPressed: () async {
                    await s.editNodes(() => s.repo.deleteNodes([n.id]));
                    onDone();
                  },
                  child: Text(tr('删除')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
