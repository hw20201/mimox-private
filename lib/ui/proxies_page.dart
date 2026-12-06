import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../app/settings.dart';
import '../core_bridge/mihomo_api.dart';
import '../domain/member_ref.dart';
import 'common.dart';
import 'glass.dart';
import 'node_page.dart';
import 'prism_bridge.dart';
import 'theme.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';
import 'prism_menu.dart';

/// SPEC §7 代理: group cards with type badges, node grid, delay tests,
/// pin / "恢复自动" for automatic groups, stale nodes greyed out.
class ProxiesPage extends ConsumerStatefulWidget {
  const ProxiesPage({super.key});
  @override
  ConsumerState<ProxiesPage> createState() => _ProxiesPageState();
}

class _ProxiesPageState extends ConsumerState<ProxiesPage> {
  final _open = <String>{};
  bool _seeded = false;
  int? _seededProfile;
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    // Before connecting the groups come from the generated config
    // (AppState.loadOfflineGroups): nodes can be picked, then connected.
    if (s.groups.isEmpty) {
      return PrismBridge(
        child: Empty(
          Icons.hub_outlined,
          tr('连接后显示策略组'),
          action: prism.FilledButton.icon(
            onPressed: s.busy ? null : s.connect,
            icon: const Icon(Icons.power_settings_new),
            label: Text(tr('连接')),
          ),
        ),
      );
    }
    var groups = s.groups;
    // Earth mode shows only the default exit group (F-SET-7).
    if (s.settings.uiMode == UiMode.earth && s.primaryGroup != null) {
      groups = [s.primaryGroup!];
    }
    // Open the default exit group once per active profile; after that the
    // user's choice stands (collapsing the last open group used to reopen it).
    final pid = s.active?.id;
    if (_seededProfile != pid) {
      _seededProfile = pid;
      _seeded = false;
      _open.clear();
    }
    if (!_seeded && groups.isNotEmpty) {
      _seeded = true;
      _open.add(s.primaryGroup?.name ?? groups.first.name);
    }

    final view = _MemberView(s, _q.toLowerCase());
    return PrismBridge(
      child: RefreshIndicator(
        onRefresh: s.refreshGroups,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: _Toolbar(
                s: s,
                onQuery: (v) => setState(() => _q = v.trim()),
              ),
            ),
            Expanded(
              child: ListView.builder(
                // The dock floats over the page: keep the last row above it.
                padding: EdgeInsets.fromLTRB(
                  16,
                  4,
                  16,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
                itemCount: groups.length,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _GroupCard(
                    s: s,
                    view: view,
                    g: groups[i],
                    open: _open.contains(groups[i].name) || _q.isNotEmpty,
                    onToggle: () => setState(
                      () => _open.contains(groups[i].name)
                          ? _open.remove(groups[i].name)
                          : _open.add(groups[i].name),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Which members a group card lists, in what order (F-PRX-6): search,
/// sort by delay or name, timed-out and hidden nodes left out. The chosen
/// member is always listed.
class _MemberView {
  _MemberView(this.s, this.q);
  final AppState s;
  final String q;

  List<String> of(ProxyGroup g) {
    final st = s.settings;
    final out = [
      for (final m in g.members)
        if (m == g.now ||
            ((q.isEmpty ||
                    m.toLowerCase().contains(q) ||
                    (s.nodeByName[m]?.remark?.toLowerCase().contains(q) ??
                        false)) &&
                (st.proxyShowHidden || !(s.nodeByName[m]?.hidden ?? false)) &&
                (!st.proxyHideTimeout || (s.delays[m] ?? 0) >= 0)))
          m,
    ];
    final pos = {for (final (i, m) in g.members.indexed) m: i};
    int fav(String m) => (s.nodeByName[m]?.favorite ?? false) ? 0 : 1;
    int d(String m) {
      final v = s.delays[m];
      return v == null ? 1 << 29 : (v < 0 ? 1 << 30 : v);
    }

    switch (st.proxySort) {
      case 'delay':
        out.sort(
          (a, b) =>
              d(a) != d(b) ? d(a).compareTo(d(b)) : pos[a]!.compareTo(pos[b]!),
        );
      case 'name':
        out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      default:
        // Favourites first, otherwise the config's order.
        out.sort(
          (a, b) => fav(a) != fav(b)
              ? fav(a).compareTo(fav(b))
              : pos[a]!.compareTo(pos[b]!),
        );
    }
    return out;
  }
}

/// Search, sort and what to leave out, above the groups.
class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.s, required this.onQuery});
  final AppState s;
  final ValueChanged<String> onQuery;
  @override
  Widget build(BuildContext context) {
    final st = s.settings;
    final m = Mimo.of(context);
    final cs = Theme.of(context).colorScheme;
    final sorts = {
      'default': tr('默认顺序'),
      'delay': tr('按延迟'),
      'name': tr('按名称'),
    };
    return Row(
      children: [
        Expanded(
          child: PrismBridge(
            child: GlassSurface(
              radius: 16,
              blur: 18,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: prism.SearchField(
                hintText: tr('搜索节点'),
                onChanged: onQuery,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox.square(
          dimension: 44,
          child: GlassSurface(
            radius: 22,
            blur: 18,
            // Kept Material: prism's PopupAnchor opens a press-and-drag menu whose
            // route sits above PrismBridge, so the prism theme would not reach it.
            child: Center(
              child: PrismMenuButton(
                tooltip: tr('排序和筛选'),
                icon: Icon(
                  Icons.filter_list_rounded,
                  size: 20,
                  color:
                      st.proxySort != 'default' ||
                          st.proxyHideTimeout ||
                          st.proxyShowHidden
                      ? cs.primary
                      : m.muted,
                ),
                items: () {
                  void pick(String v) {
                    switch (v) {
                      case 'timeout':
                        st.proxyHideTimeout = !st.proxyHideTimeout;
                      case 'hidden':
                        st.proxyShowHidden = !st.proxyShowHidden;
                      default:
                        st.proxySort = v;
                    }
                    s.displayChanged();
                  }

                  return [
                    for (final e in sorts.entries)
                      prism.PopupMenuItem(
                        label: e.value,
                        checked: st.proxySort == e.key,
                        onPressed: () => pick(e.key),
                      ),
                    prism.PopupMenuItem(
                      label: tr('不显示超时的节点'),
                      section: prism.PopupMenuSection(),
                      keepsOpen: true,
                      checked: st.proxyHideTimeout,
                      onPressed: () => pick('timeout'),
                    ),
                    prism.PopupMenuItem(
                      label: tr('显示已隐藏的节点'),
                      keepsOpen: true,
                      checked: st.proxyShowHidden,
                      onPressed: () => pick('hidden'),
                    ),
                  ];
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

IconData _groupIcon(String type) => switch (type) {
  'Selector' => Icons.touch_app_rounded,
  'URLTest' => Icons.bolt_rounded,
  'Fallback' => Icons.shield_rounded,
  'LoadBalance' => Icons.balance_rounded,
  'Relay' => Icons.link_rounded,
  _ => Icons.hub_rounded,
};

class _GroupCard extends StatelessWidget {
  const _GroupCard({
    required this.s,
    required this.view,
    required this.g,
    required this.open,
    required this.onToggle,
  });
  final AppState s;
  final _MemberView view;
  final ProxyGroup g;
  final bool open;
  final VoidCallback onToggle;

  Future<void> _tap(BuildContext context, String m) async {
    if (g.isSelect) return s.select(g.name, m);
    if (!g.isAuto) return; // load-balance: display only
    if (g.fixed == m) return;
    final ok = await confirm(
      context,
      tr('固定到此节点？'),
      tr('「{0}」会一直使用「{1}」，不再自动切换。之后可以点「恢复自动」。', [g.name, m]),
      ok: tr('固定'),
    );
    if (ok) await s.select(g.name, m);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final m = Mimo.of(context);
    final testing = s.testing.contains(g.name);
    return PrismBridge(
      child: prism.Card(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            prism.PressRegion(
              onTap: onToggle,
              shape: RoundedSuperellipseBorder(
                borderRadius: prism.AppRadius.top(kRadius),
              ),
              overlay: prism.PressRegion.pressOverlay,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 6, 14),
                child: Row(
                  children: [
                    IconBadge(_groupIcon(g.type), filled: open, size: 40),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  g.name,
                                  style: t.textTheme.titleMedium,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Tag(groupTypeLabel(g.type)),
                              if (g.fixed != null) ...[
                                const SizedBox(width: 4),
                                Tag(tr('已固定'), color: t.colorScheme.tertiary),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  g.now ?? '-',
                                  style: TextStyle(
                                    color: m.muted,
                                    fontSize: 12.5,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '· ${g.members.length}',
                                style: TextStyle(
                                  color: m.muted,
                                  fontSize: 12.5,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (g.fixed != null)
                      prism.TextButton(
                        onPressed: () => s.unfix(g.name),
                        child: Text(tr('恢复自动')),
                      ),
                    prism.IconButton(
                      tooltip: tr('测速'),
                      onPressed: testing ? null : () => s.testGroup(g),
                      icon: testing
                          ? const prism.ActivityIndicator(size: 18)
                          : Icon(
                              Icons.bolt_rounded,
                              color: t.colorScheme.primary,
                            ),
                    ),
                    AnimatedRotation(
                      curve: Curves.easeOutCubic,
                      turns: open ? 0.5 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Icon(Icons.expand_more_rounded, color: m.muted),
                    ),
                    const SizedBox(width: 6),
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: !open
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                      child: LayoutBuilder(
                        builder: (context, c) {
                          final cols = (c.maxWidth / 220).floor().clamp(2, 6);
                          final w = (c.maxWidth - (cols - 1) * 8) / cols;
                          return Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final mem in view.of(g))
                                SizedBox(
                                  width: w,
                                  child: _MemberTile(
                                    s: s,
                                    g: g,
                                    m: mem,
                                    onTap: () => _tap(context, mem),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    required this.s,
    required this.g,
    required this.m,
    required this.onTap,
  });
  final AppState s;
  final ProxyGroup g;
  final String m;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final mm = Mimo.of(context);
    final selected = g.now == m;
    final node = s.nodeByName[m];
    final stale = node?.stale ?? false;
    final isGroup = s.groups.any((x) => x.name == m);
    final fg = stale ? mm.muted : cs.onSurface;
    final r = BorderRadius.circular(kRadiusSmall);
    return AnimatedContainer(
      curve: Curves.easeOutCubic,
      duration: const Duration(milliseconds: 180),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: selected ? mm.accentSoft : null,
        color: selected ? null : mm.panelHigh,
        borderRadius: r,
        border: Border.all(
          color: selected
              ? cs.primary.withValues(alpha: 0.8)
              : Colors.transparent,
          width: 1.2,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: r,
          onTap: onTap,
          onLongPress: node == null
              ? null
              : () => push(context, NodePage(nodeId: node.id)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (node?.favorite ?? false) ...[
                      Icon(Icons.star_rounded, size: 14, color: cs.tertiary),
                      const SizedBox(width: 2),
                    ],
                    Expanded(
                      child: Text(
                        m,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: fg,
                          fontSize: 13.5,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (stale)
                            Tag(tr('已移除'), color: mm.muted)
                          else if (node == null &&
                              !isGroup &&
                              !builtinOutbounds.contains(m))
                            Tag(tr('动态'), color: cs.secondary)
                          else
                            Text(
                              isGroup
                                  ? tr('策略组')
                                  : (node?.type ??
                                        (builtinOutbounds.contains(m)
                                            ? tr('内置')
                                            : '')),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, color: mm.muted),
                            ),
                          if (node != null) NodeTags(node),
                        ],
                      ),
                    ),
                    if (!isGroup) ...[
                      const SizedBox(width: 6),
                      DelayPill(
                        s.delays[m],
                        testing: s.testing.contains(m),
                        onTap: () => s.testOne(m),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
