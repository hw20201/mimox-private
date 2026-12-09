import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../data/db.dart';
import '../domain/borrow.dart';
import '../domain/generator.dart' show GenNode;
import '../domain/member_ref.dart';
import '../domain/rule_template.dart' show libraryRuleSource;
import 'common.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'prism_menu.dart';
import 'prism_tiles.dart';

/// SPEC §3.8.2: where a pure-node source (the library, a Base64
/// subscription) gets its rules, and how each borrowed group is filled.
class BorrowPage extends ConsumerStatefulWidget {
  const BorrowPage({super.key, required this.profileId});
  final int profileId;
  @override
  ConsumerState<BorrowPage> createState() => _BorrowPageState();
}

class _Data {
  _Data(
    this.lenders,
    this.skel,
    this.map,
    this.effective,
    this.main,
    this.stripped,
    this.nodes,
  );
  final List<Profile> lenders;
  final LenderSkeleton? skel;
  final Map<String, BorrowEntry> map;
  final Map<String, BorrowMode> effective;
  final String? main;
  final List<String> stripped;
  final List<Node> nodes;
}

Map<BorrowMode, String> get _modeLabel => {
  BorrowMode.asIs: tr('原样保留'),
  BorrowMode.allNodes: tr('我的全部节点'),
  BorrowMode.followMain: tr('跟随主组'),
  BorrowMode.pick: tr('指定节点'),
};

class _BorrowPageState extends ConsumerState<BorrowPage> {
  late Future<_Data> _data;

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  Future<_Data> _load() async {
    final s = ref.read(appStateProvider);
    final repo = s.repo;
    final p = s.profiles.where((x) => x.id == widget.profileId).firstOrNull;
    if (p == null) {
      return _Data(
        const [],
        null,
        const {},
        const {},
        null,
        const [],
        const [],
      );
    }
    final lenders = await repo.lenders();
    final self = await repo.libraryId() == widget.profileId;
    final picked = self ? await repo.libraryPickIds() : const <int>[];
    final nodes = self
        // M3.4: the library is exactly its members.
        ? [for (final id in picked) ?await repo.node(id)]
        : await repo.nodesOf(widget.profileId);
    final src = p.ruleSource ?? '';
    if (!src.startsWith('borrow:')) {
      return _Data(lenders, null, const {}, const {}, null, const [], nodes);
    }
    final lenderId = int.parse(src.substring(7));
    if (!lenders.any((l) => l.id == lenderId)) {
      return _Data(lenders, null, const {}, const {}, null, const [], nodes);
    }
    final skel = await repo.lenderSkeleton(lenderId);
    final map = syncMap(skel, await repo.borrowMap(widget.profileId)).map;
    final genNodes = [
      for (final n in nodes)
        GenNode(
          id: n.id,
          spec: const {},
          displayName: n.remark ?? n.upstreamName,
          stale: n.stale,
        ),
    ];
    final out = borrow(skel, genNodes, map);
    return _Data(
      lenders,
      skel,
      map,
      out.effective,
      mainGroupOf(skel),
      groupsWithNodeSelectors(skel.groups),
      nodes,
    );
  }

  Future<void> _run(Future<void> Function() f) async {
    await f();
    if (!mounted) return;
    final s = ref.read(appStateProvider);
    if (s.lastError != null) snack(context, s.lastError!);
    setState(() => _data = _load());
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final p = s.profiles.where((x) => x.id == widget.profileId).firstOrNull;
    if (p == null) {
      return MimoPageScaffold(
        appBar: mimoBar(context, ''),
        body: const SizedBox.shrink(),
      );
    }
    return MimoPageScaffold(
      appBar: mimoBar(
        context,
        tr('{0} · 规则来源', [p.kind == 'library' ? tr('节点库') : p.name]),
      ),
      body: FutureBuilder<_Data>(
        future: _data,
        builder: (context, snap) {
          final d = snap.data;
          if (d == null) {
            return Padding(
              padding: MimoPageInsets.padding(context),
              child: snap.hasError
                  ? Center(child: Text('${snap.error}'))
                  : const Center(child: prism.ActivityIndicator()),
            );
          }
          return AdaptiveListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              Builder(
                builder: (context) {
                  final cur = p.kind == 'library'
                      ? libraryRuleSource(p.ruleSource)
                      : p.ruleSource ?? 'template:bypass_cn';
                  Widget choice(String value, Widget title, Widget? subtitle) =>
                      PrismTile(
                        selected: cur == value,
                        leading: Icon(
                          cur == value
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                        ),
                        title: title,
                        subtitle: subtitle,
                        onTap: s.busy
                            ? null
                            : () => _run(() => s.setRuleSource(p.id, value)),
                      );
                  return Column(
                    children: [
                      SectionTitle(tr('分流方式')),
                      choice(
                        'template:map',
                        Text(tr('应用内置分流')),
                        Text(tr('私网与国内直连，广告拦截，其余流量使用地图选中的节点')),
                      ),
                      if (p.kind != 'library') ...[
                        choice(
                          'template:bypass_cn',
                          Text(tr('绕过大陆')),
                          Text(
                            tr(
                              '内置官方 GeoSite/GeoIP 离线直连，零外部依赖，完整覆盖 Google / 翻译 / Play 商店',
                            ),
                          ),
                        ),
                        choice(
                          'template:fine',
                          Text(tr('精细分流（DustinWin）')),
                          Text(
                            tr(
                              '每日更新 .mrs 规则集，独立分组控制 AI 服务、谷歌服务、国际流媒体、电报消息与国内直连',
                            ),
                          ),
                        ),
                        choice(
                          'template:global',
                          Text(tr('全局代理')),
                          Text(tr('全部走「节点选择」')),
                        ),
                      ],
                      SectionTitle(tr('我自己的规则')),
                      for (final l in d.lenders)
                        if (l.kind == 'local_yaml')
                          choice(
                            'borrow:${l.id}',
                            Text(l.name),
                            Text(tr('本地配置里的规则和策略组')),
                          ),
                      PrismTile(
                        leading: const Icon(Icons.lightbulb_outline),
                        title: Text(
                          tr(
                            '需要完整自定义分流时，在节点库导入 Clash YAML 并保留完整配置，再在这里选择本地来源。单条规则在「设置 → 高级设置 → 自定义规则」中管理，并叠加在当前配置上。',
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              if (d.skel != null) ..._mapSection(context, s, p, d),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _mapSection(
    BuildContext context,
    AppState s,
    Profile p,
    _Data d,
  ) {
    final t = Theme.of(context);
    return [
      const Divider(height: 32),
      SectionTitle(
        tr('组映射（{0} 个组 · {1} 条规则）', [
          d.skel!.groups.length,
          d.skel!.rules.length,
        ]),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Text(
          tr('主组：{0}。机场节点不会出现在你的配置里；每个组按下面的方式换成你的节点。{1}', [
            d.main ?? '-',
            d.nodes.isEmpty ? tr('\n⚠ 你还没有节点，连接会失败。') : '',
          ]),
          style: t.textTheme.bodySmall,
        ),
      ),
      if (d.stripped.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            tr('「{0}」原本按名称或 provider 筛选机场节点，借用时去掉了筛选条件。', [
              d.stripped.join(tr('」「')),
            ]),
            style: TextStyle(color: t.colorScheme.tertiary, fontSize: 12),
          ),
        ),
      for (final g in d.skel!.groups)
        _groupTile(
          context,
          s,
          p,
          d,
          g.name,
          g.spec['type'] as String? ?? '',
          g.members,
        ),
    ];
  }

  Widget _groupTile(
    BuildContext context,
    AppState s,
    Profile p,
    _Data d,
    String name,
    String type,
    List<MemberRef> members,
  ) {
    final entry = d.map[name];
    final eff = d.effective[name] ?? BorrowMode.followMain;
    final hadNodes = members.any((m) => m is NodeRef);
    final picked = entry?.mode == BorrowMode.pick
        ? [
            for (final id in entry!.nodeIds)
              d.nodes
                  .where((n) => n.id == id)
                  .firstOrNull
                  ?.let((n) => n.remark ?? n.upstreamName),
          ].whereType<String>()
        : const <String>[];
    return PrismTile(
      title: Row(
        children: [
          Flexible(child: Text(name, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 6),
          Tag(groupTypeLabel(type)),
          if (name == d.main) ...[const SizedBox(width: 4), Tag(tr('主组'))],
        ],
      ),
      subtitle: Text(
        [
          _modeLabel[eff]!,
          if (eff == BorrowMode.pick) picked.join(tr('、')),
          if (entry?.mode != eff) tr('（为避免循环改为「{0}」）', [_modeLabel[eff]]),
          if (entry?.userSet ?? false) tr('手动设置') else tr('自动'),
        ].where((e) => e.isNotEmpty).join(' · '),
      ),
      trailing: PrismMenuButton(
        tooltip: tr('规则来源'),
        icon: const Icon(Icons.more_vert_rounded),
        items: () {
          Future<void> pick(String v) async {
            if (v == 'auto') return _run(() => s.resetBorrowEntry(p.id, name));
            final mode = BorrowMode.parse(v);
            if (mode != BorrowMode.pick) {
              return _run(() => s.setBorrowEntry(p.id, name, mode));
            }
            final ids = await _pickNodes(
              context,
              d.nodes,
              entry?.nodeIds ?? const [],
            );
            if (ids != null) {
              await _run(
                () => s.setBorrowEntry(p.id, name, mode, nodeIds: ids),
              );
            }
          }

          return [
            for (final m in BorrowMode.values)
              if (hadNodes ||
                  m == BorrowMode.asIs ||
                  m == BorrowMode.followMain)
                prism.PopupMenuItem(
                  label: _modeLabel[m]!,
                  onPressed: () => pick(m.id),
                ),
            prism.PopupMenuItem(
              label: tr('恢复自动'),
              section: prism.PopupMenuSection(),
              onPressed: () => pick('auto'),
            ),
          ];
        },
      ),
    );
  }

  Future<List<int>?> _pickNodes(
    BuildContext context,
    List<Node> nodes,
    List<int> initial,
  ) {
    final sel = {...initial};
    return prism.showFloatingDialog<List<int>>(
      context: context,
      child: StatefulBuilder(
        builder: (c, set) => prism.AlertDialog(
          title: tr('选择节点'),
          actions: [
            prism.TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(tr('取消')),
            ),
            prism.FilledButton(
              onPressed: sel.isEmpty
                  ? null
                  : () => Navigator.pop(c, sel.toList()),
              child: Text(tr('确定')),
            ),
          ],
          child: SizedBox(
            width: 360,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final n in nodes)
                  PrismTile(
                    leading: prism.Checkbox(
                      value: sel.contains(n.id),
                      onChanged: (v) =>
                          set(() => v! ? sel.add(n.id) : sel.remove(n.id)),
                    ),
                    title: Text(n.remark ?? n.upstreamName),
                    subtitle: n.stale ? Text(tr('已移除')) : null,
                    onTap: () => set(
                      () =>
                          sel.contains(n.id) ? sel.remove(n.id) : sel.add(n.id),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
