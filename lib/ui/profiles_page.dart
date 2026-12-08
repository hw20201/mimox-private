import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'mimo_dropdown.dart';
import '../app/app_state.dart';
import '../app/providers.dart';
import '../data/db.dart';
import '../data/profile_repo.dart';
import '../data/subscription_fetcher.dart';
import 'adaptive.dart';
import 'borrow_page.dart';
import 'composition_page.dart';
import 'local_profile_page.dart';
import 'common.dart';
import 'glass.dart';
import 'prism_bar.dart';
import 'profile_import_button.dart';
import 'profile_picker.dart';
import 'profile_panels.dart';
import 'import_page.dart';
import 'node_builder_page.dart';
import 'node_form.dart';
import 'node_page.dart';
import 'nodes_page.dart';
import 'patch_review.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';
import 'prism_bridge.dart';
import 'prism_menu.dart';

/// Configuration sources first, followed by one node library for own nodes
/// and subscription picks. Tap an own node to use it on its own; the library
/// card selects the whole saved collection.
class ProfilesPage extends ConsumerStatefulWidget {
  const ProfilesPage({super.key, this.standalone = false});
  final bool standalone;
  @override
  ConsumerState<ProfilesPage> createState() => _ProfilesPageState();
}

class _Info {
  _Info(this.byProfile, this.picks) : pickIds = {for (final n in picks) n.id};
  final Map<int, List<Node>> byProfile;

  /// The library's members in order: own nodes and subscription picks.
  final List<Node> picks;
  final Set<int> pickIds;
}

/// What is being dragged: a node and the list it comes from
/// ('lib' = library picks, 'own' = own nodes, `sub:<id>` = a subscription).
class _Drag {
  const _Drag(this.node, this.list);
  final Node node;
  final String list;
}

class _ProfilesPageState extends ConsumerState<ProfilesPage> {
  Future<_Info>? _info;
  int _rev = -1;
  final _open = <String>{'lib'};
  _Drag? _dragging;

  static Future<_Info> _load(AppState s) async {
    final by = <int, List<Node>>{};
    for (final p in s.profiles) {
      by[p.id] = await s.repo.nodesOf(p.id);
    }
    final picks = <Node>[
      for (final id in await s.repo.libraryPickIds()) ?await s.repo.node(id),
    ];
    return _Info(by, picks);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    // Reload only when the data changed, not on every traffic tick.
    if (_rev != s.dataRevision || _info == null) {
      _rev = s.dataRevision;
      _info = _load(s);
    }
    final lib = s.profiles.where((p) => p.kind == 'library').firstOrNull;
    final subs = s.profiles.where((p) => p.kind != 'library').toList();
    final m = Mimo.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: widget.standalone
          ? mimoBar(context, tr('配置'), actions: [_importButton(context, s)])
          : null,
      body: PrismBridge(
        child: Column(
          children: [
            if (!widget.standalone)
              PageHeader(
                tr('配置'),
                padding: const EdgeInsets.fromLTRB(20, 12, 16, 8),
                actions: [_importButton(context, s)],
              ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  FutureBuilder<_Info>(
                    future: _info,
                    builder: (context, snap) {
                      final info = snap.data;
                      _pickIds = info?.pickIds;
                      return _TwoPane(
                        padding: EdgeInsets.fromLTRB(
                          16,
                          4,
                          16,
                          24 + MediaQuery.paddingOf(context).bottom,
                        ),
                        children: [
                          _currentBar(context, s, info),
                          _Section(tr('订阅与本地配置')),
                          if (subs.isEmpty)
                            prism.Card(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(tr('还没有订阅或本地配置')),
                                  const SizedBox(height: 6),
                                  Text(
                                    tr('点右上角「＋」导入订阅地址、分享链接或 Clash 配置。'),
                                    style: TextStyle(
                                      color: m.muted,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          for (final (i, p) in subs.indexed)
                            _RiseIn(
                              key: ValueKey('rise-${p.id}'),
                              index: i,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _SubscriptionCard(
                                  s: s,
                                  p: p,
                                  nodes: info?.byProfile[p.id],
                                  open: _open.contains('sub:${p.id}'),
                                  onToggle: () => setState(
                                    () => _open.contains('sub:${p.id}')
                                        ? _open.remove('sub:${p.id}')
                                        : _open.add('sub:${p.id}'),
                                  ),
                                  onDrag: (d) => setState(() => _dragging = d),
                                  inLibrary: info?.pickIds,
                                ),
                              ),
                            ),
                          // On wide layouts, sources stay left and node management right.
                          const _PaneBreak(),
                          _Section(tr('节点')),
                          if (lib != null)
                            _libraryCard(
                              context,
                              s,
                              lib,
                              info,
                              error: snap.error,
                            ),
                        ],
                      );
                    },
                  ),
                  // While a node outside the library is dragged, a floating drop zone
                  // keeps the library in reach. It is a solid pill with a shadow so it
                  // never reads as part of the library card underneath.
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 10,
                    child: Center(
                      child: IgnorePointer(
                        ignoring: !_canDropOnLibrary(_dragging),
                        child: AnimatedSlide(
                          offset: _canDropOnLibrary(_dragging)
                              ? Offset.zero
                              : const Offset(0, -1.6),
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutBack,
                          child: AnimatedOpacity(
                            curve: Curves.easeOutCubic,
                            opacity: _canDropOnLibrary(_dragging) ? 1 : 0,
                            duration: const Duration(milliseconds: 180),
                            child: DragTarget<_Drag>(
                              onWillAcceptWithDetails: (d) =>
                                  _canDropOnLibrary(d.data),
                              onAcceptWithDetails: (d) =>
                                  _addToLibrary(context, s, d.data.node),
                              builder: (context, cand, _) =>
                                  _DropPill(hover: cand.isNotEmpty),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The saved selection uses the same label and picker as the home page.
  Widget _currentBar(BuildContext context, AppState s, _Info? info) {
    final active = s.active;
    final nodes = active == null
        ? null
        : active.soloNode != null
        ? 1
        : active.kind == 'library'
        ? info?.picks.length
        : info?.byProfile[active.id]?.length;
    return PrismBridge(
      child: prism.Card(
        padding: EdgeInsets.zero,
        child: Semantics(
          label: tr('切换配置'),
          child: PrismTile(
            leading: const IconBadge(Icons.layers_outlined, size: 34),
            title: Text(
              s.activeLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              s.busy
                  ? tr('处理中…')
                  : active == null
                  ? tr('选择订阅、本地配置或节点')
                  : [
                      tr('已选择'),
                      if (nodes != null) tr('{0} 个节点', [nodes]),
                    ].join(' · '),
            ),
            trailing: const ProfilePickerButton(),
          ),
        ),
      ),
    );
  }

  /// Keep navigation on the page; the button owns only its glass and menu.
  Widget _importButton(BuildContext context, AppState s) {
    return ProfileImportButton(
      enabled: !s.busy,
      supportsCamera: canScanCamera,
      onSelected: (src) {
        // The menu runs its action after returning into the button.
        if (!context.mounted || s.busy) return;
        push(
          context,
          src == ImportStart.form
              ? const NodeBuilderPage()
              : ImportPage(start: src),
        );
      },
    );
  }

  /// Own or subscription nodes that are not in the library yet.
  bool _canDropOnLibrary(_Drag? d) =>
      d != null && d.list != 'lib' && !(_pickIds?.contains(d.node.id) ?? false);
  Set<int>? _pickIds;

  Future<void> _addToLibrary(BuildContext context, AppState s, Node n) async {
    setState(() => _dragging = null);
    await s.addLibraryPick(n.id);
    if (context.mounted) {
      snack(context, tr('已加入节点库：{0}', [n.remark ?? n.upstreamName]));
    }
  }

  Widget _libraryCard(
    BuildContext context,
    AppState s,
    Profile lib,
    _Info? info, {
    Object? error,
  }) {
    final m = Mimo.of(context);
    final whole = lib.isActive && lib.soloNode == null;
    final open = _open.contains('lib');
    final own = info?.byProfile[lib.id] ?? const <Node>[];
    final count = info == null
        ? null
        : own.length + info.picks.where((n) => n.ownerProfile != lib.id).length;
    return DragTarget<_Drag>(
      key: const ValueKey('profile-node-library'),
      // Internal own-node drags use the explicit floating target to join.
      onWillAcceptWithDetails: (d) =>
          !s.busy && d.data.list != 'own' && _canDropOnLibrary(d.data),
      onAcceptWithDetails: (d) => _addToLibrary(context, s, d.data.node),
      builder: (context, cand, _) => _ProfileCard(
        active: whole,
        highlight: cand.isNotEmpty,
        onTap: s.busy || whole ? null : () => s.setActive(lib.id),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 4, 6),
              child: Row(
                children: [
                  IconBadge(
                    Icons.inventory_2_rounded,
                    color: m.muted,
                    size: 38,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr('节点库'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          [
                            if (count != null) tr('{0} 个节点', [count]),
                            if (info != null)
                              tr('已加入 {0} 个', [info.picks.length]),
                            ruleSourceLabel(s, lib.ruleSource),
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: m.muted),
                        ),
                      ],
                    ),
                  ),
                  if (whole) const _ProfileSelection(),
                  PrismMenuButton(
                    tooltip: tr('更多'),
                    icon: Icon(Icons.more_vert_rounded, color: m.muted),
                    items: () => [
                      prism.PopupMenuItem(
                        label: tr('规则来源'),
                        onPressed: () =>
                            push(context, BorrowPage(profileId: lib.id)),
                      ),
                      prism.PopupMenuItem(
                        label: tr('全部自建节点'),
                        onPressed: () =>
                            push(context, NodesPage(profileId: lib.id)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _AddNodeButton(s: s),
                  ProfilePanelButton(
                    enabled: !s.busy,
                    label: tr('挑选节点'),
                    icon: Icons.playlist_add_rounded,
                    popupBuilder: (_) => ProfileLibraryPicker(origin: context),
                  ),
                  ProfilePanelButton(
                    enabled: !s.busy,
                    label: tr('查看节点'),
                    icon: Icons.expand_more_rounded,
                    popupBuilder: (_) => _LibraryNodesPanel(
                      origin: context,
                      profileId: lib.id,
                      inlineOpen: open,
                      onInline: () => setState(
                        () => open ? _open.remove('lib') : _open.add('lib'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (open)
              _LibraryNodes(
                s: s,
                profileId: lib.id,
                info: info,
                error: error,
                onRetry: () => setState(() => _info = _load(s)),
                onDrag: (d) => setState(() => _dragging = d),
              ),
          ],
        ),
      ),
    );
  }
}

/// The saved collection and own nodes that remain outside that collection.
class _LibraryNodes extends StatelessWidget {
  const _LibraryNodes({
    required this.s,
    required this.profileId,
    required this.info,
    required this.onRetry,
    required this.onDrag,
    this.error,
    this.panelOrigin,
  });
  final AppState s;
  final int profileId;
  final _Info? info;
  final VoidCallback onRetry;
  final ValueChanged<_Drag?> onDrag;
  final Object? error;
  final BuildContext? panelOrigin;

  @override
  Widget build(BuildContext context) {
    final data = info;
    final m = Mimo.of(context);
    final inPanel = panelOrigin != null;
    Widget message(Widget child) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: child,
    );
    final content = <Widget>[];
    if (data == null) {
      content.add(
        message(
          error == null
              ? const prism.ActivityIndicator()
              : Row(
                  children: [
                    Expanded(child: Text(tr('无法加载节点'))),
                    prism.TextButton(onPressed: onRetry, child: Text(tr('重试'))),
                  ],
                ),
        ),
      );
    } else {
      final own = data.byProfile[profileId] ?? const <Node>[];
      final unpicked = own.where((n) => !data.pickIds.contains(n.id)).toList();
      Widget nodeList(List<Node> nodes, {required bool picked}) => _NodeList(
        s: s,
        list: picked ? 'lib' : 'own',
        nodes: nodes,
        sliver: inPanel,
        libraryNodes: true,
        panelOrigin: panelOrigin,
        activeId: s.active?.id == profileId ? s.active?.soloNode : null,
        inLibrary: data.pickIds,
        onTap: (n) {
          if (n.ownerProfile == profileId) {
            s.activateNode(n.id);
          } else {
            push(panelOrigin ?? context, NodePage(nodeId: n.id));
          }
        },
        onReorder: (ids) {
          if (picked) {
            s.setLibraryPicks(ids);
          } else {
            // Retain picked own nodes in their existing database order slots.
            final reordered = ids.iterator;
            s.reorderNodes([
              for (final n in own)
                if (data.pickIds.contains(n.id))
                  n.id
                else if (reordered.moveNext())
                  reordered.current,
            ]);
          }
        },
        onRemove: picked ? (n) => s.removeLibraryPick(n.id) : null,
        onDrag: onDrag,
      );
      if (data.picks.isEmpty && unpicked.isEmpty) {
        content.add(
          message(
            Text(
              tr('添加自建节点，或从订阅中挑选节点。'),
              style: TextStyle(color: m.muted, fontSize: 12.5),
            ),
          ),
        );
      } else {
        if (data.picks.isNotEmpty) {
          content.add(nodeList(data.picks, picked: true));
        }
        if (unpicked.isNotEmpty) {
          content.add(nodeList(unpicked, picked: false));
        }
      }
    }
    if (!inPanel) return Column(children: content);
    return CustomScrollView(
      slivers: [
        for (final child in content)
          if (child is _NodeList) child else SliverToBoxAdapter(child: child),
      ],
    );
  }
}

class _LibraryNodesPanel extends ConsumerStatefulWidget {
  const _LibraryNodesPanel({
    required this.origin,
    required this.profileId,
    required this.inlineOpen,
    required this.onInline,
  });
  final BuildContext origin;
  final int profileId;
  final bool inlineOpen;
  final VoidCallback onInline;

  @override
  ConsumerState<_LibraryNodesPanel> createState() => _LibraryNodesPanelState();
}

class _LibraryNodesPanelState extends ConsumerState<_LibraryNodesPanel> {
  Future<_Info>? _data;
  int? _revision;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    if (_data == null || _revision != s.dataRevision) {
      _revision = s.dataRevision;
      _data = _ProfilesPageState._load(s);
    }
    return FutureBuilder<_Info>(
      future: _data,
      builder: (context, snap) => ProfilePanelFrame(
        title: tr('节点库'),
        footer: prism.TextButton(
          onPressed: s.busy
              ? null
              : () => closeProfilePanel(context, () {
                  if (widget.origin.mounted) widget.onInline();
                }),
          child: Text(widget.inlineOpen ? tr('收起') : tr('查看节点')),
        ),
        child: _LibraryNodes(
          s: s,
          profileId: widget.profileId,
          info: snap.data,
          error: snap.error,
          onRetry: () => setState(() => _data = _ProfilesPageState._load(s)),
          onDrag: (_) {},
          panelOrigin: widget.origin,
        ),
      ),
    );
  }
}

class _AddNodeButton extends StatelessWidget {
  const _AddNodeButton({required this.s});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    void openImport(ImportStart start) {
      if (!context.mounted || s.busy) return;
      push(
        context,
        start == ImportStart.form
            ? const NodeBuilderPage()
            : ImportPage(start: start),
      );
    }

    return ProfilePanelButton(
      enabled: !s.busy,
      label: tr('添加'),
      icon: Icons.add_rounded,
      popupBuilder: (_) => prism.PopupMenu(
        maxVisibleItems: (canScanCamera ? 6 : 4) * 3,
        items: [
          if (canScanCamera)
            prism.PopupMenuItem(
              label: tr('扫描二维码'),
              subtitle: tr('用相机扫订阅或节点的二维码'),
              onPressed: () => openImport(ImportStart.camera),
            ),
          if (canScanCamera)
            prism.PopupMenuItem(
              label: tr('识别图片二维码'),
              subtitle: tr('从相册里的二维码图片识别'),
              onPressed: () => openImport(ImportStart.image),
            ),
          prism.PopupMenuItem(
            label: tr('从剪贴板导入'),
            subtitle: tr('订阅地址、分享链接或整篇 Clash 配置'),
            onPressed: () => openImport(ImportStart.clipboard),
          ),
          prism.PopupMenuItem(
            label: tr('从文件导入'),
            subtitle: tr('选择本地 YAML 或文本配置'),
            onPressed: () => openImport(ImportStart.file),
          ),
          prism.PopupMenuItem(
            label: tr('手动输入'),
            subtitle: tr('粘贴一大段配置文本'),
            onPressed: () => openImport(ImportStart.manual),
          ),
          prism.PopupMenuItem(
            label: tr('填写节点参数'),
            subtitle: tr('一项一项填节点信息'),
            onPressed: () => openImport(ImportStart.form),
          ),
        ],
      ),
    );
  }
}

class _ProfileNodesPanel extends ConsumerStatefulWidget {
  const _ProfileNodesPanel({
    required this.origin,
    required this.profileId,
    required this.onInline,
    required this.inlineOpen,
  });
  final BuildContext origin;
  final int profileId;
  final VoidCallback onInline;
  final bool inlineOpen;

  @override
  ConsumerState<_ProfileNodesPanel> createState() => _ProfileNodesPanelState();
}

class _ProfileNodesPanelState extends ConsumerState<_ProfileNodesPanel> {
  Future<(List<Node>, Set<int>)>? _data;
  int? _revision;

  Future<(List<Node>, Set<int>)> _load(AppState s) async {
    final ids = await s.repo.libraryPickIds();
    final nodes = await s.repo.nodesOf(widget.profileId);
    return (nodes, ids.toSet());
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    if (_data == null || _revision != s.dataRevision) {
      _revision = s.dataRevision;
      _data = _load(s);
    }
    return FutureBuilder(
      future: _data,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final nodes = data?.$1;
        return ProfilePanelFrame(
          title: tr('节点'),
          footer: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DragTarget<_Drag>(
                onWillAcceptWithDetails: (d) =>
                    !s.busy && !(data?.$2.contains(d.data.node.id) ?? true),
                onAcceptWithDetails: (d) => s.addLibraryPick(d.data.node.id),
                builder: (context, candidates, _) => Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    candidates.isEmpty ? tr('拖到这里加入节点库') : tr('松手加入节点库'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ),
              prism.TextButton(
                onPressed: s.busy || nodes == null
                    ? null
                    : () => closeProfilePanel(context, () {
                        if (widget.origin.mounted) widget.onInline();
                      }),
                child: Text(
                  widget.inlineOpen
                      ? tr('收起')
                      : tr('显示全部 {0} 个节点', [nodes?.length ?? 0]),
                ),
              ),
            ],
          ),
          child: nodes == null
              ? Center(
                  child: snapshot.hasError
                      ? Text('${snapshot.error}')
                      : const prism.ActivityIndicator(),
                )
              : nodes.isEmpty
              ? SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Text(tr('{0} 个节点', [0])),
                )
              : _NodeList(
                  s: s,
                  list: 'sub:${widget.profileId}',
                  nodes: nodes,
                  lazy: true,
                  panelOrigin: widget.origin,
                  inLibrary: data!.$2,
                  onReorder: (ids) {
                    if (s.busy) return;
                    s.reorderNodes(ids);
                  },
                  onDrag: (_) {},
                ),
        );
      },
    );
  }
}

/// Where [_TwoPane] splits its children.
class _PaneBreak extends StatelessWidget {
  const _PaneBreak();
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// One list when narrow; two columns side by side when wide (landscape,
/// tablets, desktop), split at the [_PaneBreak].
class _TwoPane extends StatelessWidget {
  const _TwoPane({required this.padding, required this.children});
  final EdgeInsets padding;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final at = children.indexWhere((w) => w is _PaneBreak);
        final two = twoColumns(c.maxWidth) && at >= 0;
        return LayoutSwitchFade(layout: two, child: _layout(two, at, c));
      },
    );
  }

  Widget _layout(bool two, int at, BoxConstraints c) {
    if (!two) {
      return ListView(padding: padding, children: children);
    }
    final extra = ((c.maxWidth - 1400) / 2).clamp(0.0, double.infinity);
    Widget col(List<Widget> w) =>
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: w);
    return SingleChildScrollView(
      padding: padding.copyWith(
        left: padding.left + extra,
        right: padding.right + extra,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: col(children.sublist(0, at))),
          const SizedBox(width: 20),
          Expanded(child: col(children.sublist(at + 1))),
        ],
      ),
    );
  }
}

/// Nodes of one list. Long-press lifts a row: drop it on another row of the
/// same list to move it there, or on the library to add it.
class _NodeList extends StatefulWidget {
  const _NodeList({
    required this.s,
    required this.list,
    required this.nodes,
    required this.onReorder,
    required this.onDrag,
    this.onTap,
    this.activeId,
    this.onRemove,
    this.inLibrary,
    this.lazy = false,
    this.sliver = false,
    this.libraryNodes = false,
    this.panelOrigin,
  });
  final bool lazy;
  final bool sliver;
  final bool libraryNodes;
  final BuildContext? panelOrigin;
  final AppState s;
  final String list;
  final List<Node> nodes;
  final ValueChanged<List<int>> onReorder;
  final ValueChanged<_Drag?> onDrag;
  final ValueChanged<Node>? onTap;
  final int? activeId;

  /// Library picks: "移出节点库".
  final ValueChanged<Node>? onRemove;

  /// Ids of the library's members, to offer "加入 / 移出节点库".
  final Set<int>? inLibrary;

  @override
  State<_NodeList> createState() => _NodeListState();
}

class _NodeListState extends State<_NodeList> {
  /// Long lists stay cheap: only this many rows are built until "全部".
  static const _cap = 40;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final nodes = widget.nodes;
    if (widget.sliver) {
      return SliverList.builder(
        itemCount: nodes.length,
        itemBuilder: (context, index) => _dragRow(context, nodes[index]),
      );
    }
    if (widget.lazy) {
      return ListView.builder(
        padding: const EdgeInsets.only(bottom: 8),
        itemCount: nodes.length,
        itemBuilder: (context, index) => _dragRow(context, nodes[index]),
      );
    }
    final shown = _all ? nodes : nodes.take(_cap).toList();
    return Column(
      children: [
        for (final (i, n) in shown.indexed) ...[
          if (i > 0)
            const Padding(
              padding: EdgeInsets.only(left: 60),
              child: prism.Divider(height: 1, thickness: 1),
            ),
          _dragRow(context, n),
        ],
        if (!_all && nodes.length > _cap)
          InkWell(
            onTap: () => setState(() => _all = true),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                tr('显示全部 {0} 个节点', [nodes.length]),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _dragRow(BuildContext context, Node n) {
    final m = Mimo.of(context);
    final nodes = widget.nodes;
    return DragTarget<_Drag>(
      onWillAcceptWithDetails: (d) =>
          !widget.s.busy &&
          d.data.list == widget.list &&
          d.data.node.id != n.id,
      onAcceptWithDetails: (d) {
        final ids = [
          for (final x in nodes)
            if (x.id != d.data.node.id) x.id,
        ];
        ids.insert(ids.indexOf(n.id), d.data.node.id);
        widget.onReorder(ids);
      },
      builder: (context, cand, _) => LongPressDraggable<_Drag>(
        maxSimultaneousDrags: widget.s.busy ? 0 : 1,
        data: _Drag(n, widget.list),
        onDragStarted: () => widget.onDrag(_Drag(n, widget.list)),
        onDragEnd: (_) => widget.onDrag(null),
        feedback: prism.Surface(
          elevation: 10,
          shape: prism.AppShape.all(kRadiusSmall),
          color: m.panelHigh,
          child: SizedBox(
            width: 300,
            child: PrismTile(
              leading: const IconBadge(
                Icons.drag_indicator_rounded,
                size: 30,
                filled: true,
              ),
              title: Text(
                n.remark ?? n.upstreamName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
        childWhenDragging: Opacity(opacity: 0.35, child: _row(context, n)),
        child: Container(
          decoration: BoxDecoration(
            border: cand.isNotEmpty
                ? Border(
                    top: BorderSide(
                      color: Theme.of(context).colorScheme.primary,
                      width: 2.5,
                    ),
                  )
                : null,
          ),
          child: _row(context, n),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, Node n) {
    final m = Mimo.of(context);
    final active = n.id == widget.activeId && widget.activeId != null;
    final inLib = widget.inLibrary?.contains(n.id);
    final own =
        widget.list == 'own' ||
        (widget.libraryNodes && n.ownerProfile == widget.s.libraryId);
    // The row's menu chooses an action after its own return animation.
    final origin = widget.panelOrigin ?? context;
    Future<void> pick(String v) async {
      Future<void> perform() async {
        switch (v) {
          case 'edit':
            if (n.mihomoSpec == null) {
              await push(origin, NodePage(nodeId: n.id));
            } else {
              await push(origin, NodeFormPage(nodeId: n.id));
              await widget.s.change(() async {});
            }
          case 'detail':
            await push(origin, NodePage(nodeId: n.id));
          case 'lib':
            await widget.s.addLibraryPick(n.id);
            if (origin.mounted) {
              snack(origin, tr('已加入节点库：{0}', [n.remark ?? n.upstreamName]));
            }
          case 'remove':
            widget.onRemove?.call(n);
          case 'unlib':
            await widget.s.removeLibraryPick(n.id);
            if (origin.mounted) {
              snack(origin, tr('已移出节点库：{0}', [n.remark ?? n.upstreamName]));
            }
          case 'delete':
            if (await confirm(
              origin,
              tr('删除「{0}」？', [n.remark ?? n.upstreamName]),
              tr('这个自建节点会被删除。'),
              ok: tr('删除'),
              danger: true,
            )) {
              await widget.s.editNodes(() => widget.s.repo.deleteNodes([n.id]));
            }
        }
      }

      if (widget.panelOrigin == null) {
        await perform();
      } else {
        await closeProfilePanel(context, () {
          if (origin.mounted && !widget.s.busy) perform();
        });
      }
    }

    final nodeMenu = widget.s.busy
        ? prism.IconButton(
            onPressed: null,
            icon: const Icon(Icons.more_vert_rounded),
          )
        : PrismMenuButton(
            tooltip: tr('更多'),
            icon: Icon(Icons.more_vert_rounded, color: m.muted, size: 20),
            items: () => [
              if (n.mihomoSpec != null)
                prism.PopupMenuItem(
                  label: tr('修改参数'),
                  onPressed: () => pick('edit'),
                ),
              prism.PopupMenuItem(
                label: tr('详情'),
                onPressed: () => pick('detail'),
              ),
              if (widget.list != 'lib' && inLib == false)
                prism.PopupMenuItem(
                  label: tr('加入节点库'),
                  onPressed: () => pick('lib'),
                ),
              if (widget.list != 'lib' && inLib == true)
                prism.PopupMenuItem(
                  label: tr('移出节点库'),
                  onPressed: () => pick('unlib'),
                ),
              if (widget.onRemove != null)
                prism.PopupMenuItem(
                  label: tr('移出节点库'),
                  onPressed: () => pick('remove'),
                ),
              if (own)
                prism.PopupMenuItem(
                  label: tr('删除'),
                  danger: true,
                  onPressed: () => pick('delete'),
                ),
            ],
          );

    return PrismTile(
      selected: active,
      leading: IconBadge(
        active ? Icons.radio_button_checked_rounded : Icons.dns_rounded,
        size: 30,
        color: n.stale ? m.muted : null,
      ),
      title: Text(
        n.remark ?? n.upstreamName,
        maxLines: widget.lazy || widget.sliver ? 2 : 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          color: n.stale ? m.muted : null,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              n.type,
              _server(n),
              if (n.userPatch != null) tr('已修改'),
            ].where((v) => v.isNotEmpty).join(' · '),
            maxLines: widget.lazy || widget.sliver ? 2 : 1,
            overflow: TextOverflow.ellipsis,
          ),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.libraryNodes)
                Tag(own ? tr('自建节点') : tr('订阅挑选'), color: m.muted),
              NodeTags(n),
              if (widget.list == 'own' && inLib == false)
                Tag(tr('不在库中'), color: m.muted),
              if (widget.list.startsWith('sub:') && inLib == true)
                Tag(tr('节点库')),
              if (n.stale) Tag(tr('已移除'), color: m.muted),
            ],
          ),
        ],
      ),
      trailing: nodeMenu,
      onTap: widget.s.busy
          ? null
          : () {
              void action() {
                if (!origin.mounted || widget.s.busy) return;
                if (widget.onTap == null) {
                  push(origin, NodePage(nodeId: n.id));
                } else {
                  widget.onTap!(n);
                }
              }

              if (widget.panelOrigin == null) {
                action();
              } else {
                closeProfilePanel(context, action);
              }
            },
    );
  }

  static String _server(Node n) {
    try {
      final j = nodeSpecOf(n) ?? const {};
      final host = j['server'];
      return host == null ? '' : '$host:${j['port'] ?? ''}';
    } catch (_) {
      return '';
    }
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 0, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                color: Mimo.of(context).muted,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opened from the home page's profile chip.
class ProfilesPageRoute extends StatelessWidget {
  const ProfilesPageRoute({super.key});
  @override
  Widget build(BuildContext context) => const ProfilesPage(standalone: true);
}

String ruleSourceLabel(AppState s, String? src) {
  if (src == 'template:map') return tr('内置模板：地图出口');
  if (src == null) return tr('订阅自带规则');
  if (src == 'template:global') return tr('内置模板：全局代理');
  if (src == 'template:fine') return tr('内置模板：精细分流');
  if (src.startsWith('borrow:')) {
    final id = int.tryParse(src.substring(7));
    final lender = s.profiles.where((p) => p.id == id).firstOrNull;
    return tr('借用：{0}', [lender?.name ?? tr('已删除的订阅')]);
  }
  return tr('内置模板：绕过大陆');
}

class _ProfileAction extends StatelessWidget {
  const _ProfileAction({
    required this.onPressed,
    required this.icon,
    required this.label,
  });

  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return prism.FilledButton.icon(
      style: prism.ButtonStyle.from(
        foregroundColor: Theme.of(context).colorScheme.onSurface
            .withValues(alpha: 0.82),
        backgroundColor: m.panelHigh,
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        minimumSize: const Size(0, 40),
      ),
      onPressed: onPressed,
      icon: icon,
      label: label,
    );
  }
}

class _ProfileSelection extends StatelessWidget {
  const _ProfileSelection();

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tr('已选择'),
    child: Icon(
      Icons.check_circle_rounded,
      color: Theme.of(context).colorScheme.primary,
      size: 22,
    ),
  );
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.active,
    required this.child,
    this.onTap,
    this.highlight = false,
  });
  final bool active, highlight;
  final Widget child;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      selected: active,
      child: AnimatedContainer(
        curve: Curves.easeOutCubic,
        duration: const Duration(milliseconds: 240),
        decoration: BoxDecoration(
          color: m.panel,
          gradient: highlight ? m.accentSoft : null,
          borderRadius: BorderRadius.circular(kRadius),
          border: Border.all(
            color: highlight ? cs.primary : Colors.transparent,
            width: 1.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: prism.PressRegion(
          onTap: onTap,
          overlay: prism.PressRegion.pressOverlay,
          child: child,
        ),
      ),
    );
  }
}

String _date(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Floating drop zone shown while a node outside the library is dragged.
class _DropPill extends StatelessWidget {
  const _DropPill({required this.hover});
  final bool hover;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return AnimatedScale(
      scale: hover ? 1.08 : 1,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        decoration: BoxDecoration(
          gradient: m.accent,
          borderRadius: BorderRadius.circular(40),
          border: Border.all(
            color: Colors.white.withValues(alpha: hover ? 0.95 : 0.35),
            width: hover ? 2.5 : 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Theme.of(context).colorScheme.primary
                  .withValues(alpha: hover ? 0.55 : 0.35),
              blurRadius: hover ? 28 : 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hover ? Icons.move_to_inbox_rounded : Icons.inventory_2_rounded,
              color: Colors.white,
              size: 22,
            ),
            const SizedBox(width: 10),
            Text(
              hover ? tr('松手加入节点库') : tr('拖到这里加入节点库'),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 14.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SubscriptionCard extends StatelessWidget {
  const _SubscriptionCard({
    required this.s,
    required this.p,
    required this.nodes,
    required this.open,
    required this.onToggle,
    required this.onDrag,
    this.inLibrary,
  });
  final AppState s;
  final Profile p;
  final List<Node>? nodes;
  final bool open;
  final VoidCallback onToggle;
  final ValueChanged<_Drag?> onDrag;
  final Set<int>? inLibrary;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final cs = Theme.of(context).colorScheme;
    final used = (p.infoUpload == null && p.infoDownload == null)
        ? null
        : (p.infoUpload ?? 0) + (p.infoDownload ?? 0);
    final total = p.infoTotal;
    final ratio = used != null && total != null && total > 0
        ? (used / total).clamp(0.0, 1.0)
        : null;
    final left = used != null && total != null && total > 0
        ? (total - used).clamp(0, total)
        : null;
    final pureNode = p.ruleSource != null;
    final local = p.kind == 'local_yaml';

    // Expiry: date and days left (F-PRO-1); never shown as 0 when unknown.
    String expireValue;
    String? expireSub;
    Color? expireColor;
    final e = p.infoExpire;
    if (e == null) {
      expireValue = tr('未提供');
    } else if (e == 0) {
      expireValue = tr('长期有效');
    } else {
      final d = DateTime.fromMillisecondsSinceEpoch(e * 1000).toLocal();
      final days = d.difference(DateTime.now()).inDays;
      expireValue = _date(d);
      expireSub = days < 0 ? tr('已过期') : tr('剩 {0} 天', [days]);
      if (days < 7) expireColor = days < 0 ? m.bad : m.fair;
    }
    final leftColor = ratio != null && ratio > 0.9 ? m.bad : null;

    return _ProfileCard(
      active: p.isActive,
      onTap: s.busy || p.isActive ? null : () => s.setActive(p.id),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Badge(
                  isLabelVisible: p.lastError != null,
                  child: IconBadge(
                    local ? Icons.description_rounded : Icons.cloud_rounded,
                    size: 34,
                    color: m.muted,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        [
                          if (local) tr('本地配置'),
                          tr('{0} 个节点', [nodes?.length ?? '…']),
                          if (!local)
                            tr('应用内置规则')
                          else if (pureNode)
                            ruleSourceLabel(s, p.ruleSource),
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: m.muted),
                      ),
                    ],
                  ),
                ),
                if (p.isActive) const _ProfileSelection(),
                if (!local)
                  prism.IconButton(
                    tooltip: tr('更新'),
                    onPressed: s.busy ? null : () => _update(context),
                    icon: Icon(Icons.refresh_rounded, color: m.muted, size: 20),
                  ),
                PrismMenuButton(
                  tooltip: tr('更多'),
                  icon: Icon(Icons.more_vert_rounded, color: m.muted),
                  items: () => [
                    prism.PopupMenuItem(
                      label: tr('节点'),
                      onPressed: () => _menu(context, 'nodes'),
                    ),
                    if (pureNode && local)
                      prism.PopupMenuItem(
                        label: tr('规则来源'),
                        onPressed: () => _menu(context, 'rules'),
                      ),
                    prism.PopupMenuItem(
                      label: tr('加入其他来源的节点'),
                      onPressed: () => _menu(context, 'compose'),
                    ),
                    if (local)
                      prism.PopupMenuItem(
                        label: tr('编辑原文'),
                        onPressed: () => _menu(context, 'raw'),
                      ),
                    if (!local)
                      prism.PopupMenuItem(
                        label: tr('订阅设置'),
                        onPressed: () => _menu(context, 'edit'),
                      ),
                    if (p.url != null)
                      prism.PopupMenuItem(
                        label: tr('复制订阅地址'),
                        onPressed: () => _menu(context, 'copy'),
                      ),
                    prism.PopupMenuItem(
                      label: tr('删除'),
                      danger: true,
                      onPressed: () => _menu(context, 'delete'),
                    ),
                  ],
                ),
              ],
            ),
            if (!local) ...[
              const SizedBox(height: 12),
              if (ratio != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: SizedBox(
                    height: 6,
                    child: Stack(
                      children: [
                        Container(color: m.panelHigh),
                        TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: ratio),
                          duration: const Duration(milliseconds: 700),
                          curve: Curves.easeOutCubic,
                          builder: (_, v, _) => FractionallySizedBox(
                            widthFactor: v,
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: ratio > 0.9 ? null : m.accent,
                                color: ratio > 0.9 ? m.bad : null,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: tr('剩余 {0}', [fmtBytes(left)]),
                        style: TextStyle(color: leftColor),
                      ),
                      TextSpan(text: ' · ${tr('到期 {0}', [expireValue])}'),
                      if (expireSub != null)
                        TextSpan(
                          text: '（$expireSub）',
                          style: TextStyle(color: expireColor),
                        ),
                      TextSpan(
                        text:
                            ' · ${tr('更新于 {0}', [fmtTime(p.lastUpdatedAt)])}'
                            '${p.autoUpdate ? tr(' · 自动更新') : ''}',
                      ),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: m.muted,
                  ),
                ),
              ),
            ] else
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  tr('修改于 {0}', [fmtTime(p.lastUpdatedAt)]),
                  style: TextStyle(fontSize: 12, color: m.muted),
                ),
              ),
            if (p.lastError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8, right: 12),
                child: Text(
                  tr('上次更新失败（仍在用旧数据）：{0}', [p.lastError]),
                  style: TextStyle(color: cs.error, fontSize: 12),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 8, right: 12, bottom: 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (local)
                    _ProfileAction(
                      onPressed: s.busy
                          ? null
                          : () => push(context, LocalProfilePage(profile: p)),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: Text(tr('编辑')),
                    ),
                  ProfilePanelButton(
                    enabled: !s.busy,
                    label: tr('查看节点'),
                    icon: Icons.expand_more_rounded,
                    popupBuilder: (_) => _ProfileNodesPanel(
                      origin: context,
                      profileId: p.id,
                      onInline: onToggle,
                      inlineOpen: open,
                    ),
                  ),
                ],
              ),
            ),
            if (open && nodes != null)
              Padding(
                padding: const EdgeInsets.only(right: 12, bottom: 6),
                child: Container(
                  decoration: BoxDecoration(
                    color: m.panelHigh.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(kRadiusSmall),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: _NodeList(
                    s: s,
                    list: 'sub:${p.id}',
                    nodes: nodes!,
                    onReorder: (ids) => s.reorderNodes(ids),
                    onDrag: onDrag,
                    inLibrary: inLibrary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _update(BuildContext context) async {
    final before = await patchSnapshot(s, p.id);
    final r = await s.updateSubscription(p.id);
    if (!context.mounted) return;
    if (r != null) {
      await resolvePatchedNodes(context, s, p.id, before);
      if (!context.mounted) return;
      await showUpdateReport(context, s, p.id, r);
    } else if (s.lastError != null) {
      snack(context, tr('更新失败，仍在使用旧数据'));
    }
  }

  Future<void> _menu(BuildContext context, String v) async {
    switch (v) {
      case 'nodes':
        await push(context, NodesPage(profileId: p.id));
      case 'rules':
        await push(context, BorrowPage(profileId: p.id));
      case 'compose':
        await openComposition(context, s, p);
      case 'raw':
        await push(context, LocalProfilePage(profile: p));
      case 'edit':
        await showSubscriptionSettings(context, s, p);
      case 'copy':
        await copyText(context, p.url!, what: tr('订阅地址'));
      case 'delete':
        final borrowers = await s.repo.borrowersOf(p.id);
        if (!context.mounted) return;
        final extra = borrowers.isEmpty
            ? ''
            : tr('\n\n{0}正在借用它的规则，删除后会改用内置模板「绕过大陆」。', [
                borrowers.map((b) => tr('「{0}」', [b.name])).join(tr('、')),
              ]);
        if (await confirm(
          context,
          tr('删除「{0}」？', [p.name]),
          tr('订阅的节点、你对它们的备注和修改都会删除。{0}', [extra]),
          ok: tr('删除'),
          danger: true,
        )) {
          await s.deleteProfile(p.id);
        }
    }
  }
}

/// F-PRO-1/2/3/4: name, URL, UA, auto update and its interval, update via proxy.
Future<void> showSubscriptionSettings(
  BuildContext context,
  AppState s,
  Profile p,
) async {
  final name = TextEditingController(text: p.name);
  final url = TextEditingController(text: p.url);
  final customUa = TextEditingController(text: p.userAgent);
  var ua = p.userAgent == null
      ? uaClashMeta
      : (p.userAgent == uaClashMeta || p.userAgent == uaV2rayN
            ? p.userAgent!
            : 'custom');
  var auto = p.autoUpdate;
  var hours = ((p.updateIntervalMin ?? 1440) / 60).round();
  var viaProxy = p.useProxyUpdate;
  try {
    final ok = await prism.showSheet<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            0,
            20,
            MediaQuery.viewInsetsOf(c).bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('订阅设置'), style: Theme.of(c).textTheme.titleLarge),
                const SizedBox(height: 12),
                prism.TextField(
                  controller: name,
                  decoration: prism.InputDecoration(hintText: tr('名称')),
                ),
                const SizedBox(height: 8),
                prism.TextField(
                  controller: url,
                  decoration: prism.InputDecoration(hintText: tr('订阅地址')),
                ),
                const SizedBox(height: 12),
                MimoDropdownField<String>(
                  initialValue: ua,
                  decoration: const InputDecoration(labelText: 'User-Agent'),
                  items: [
                    DropdownMenuItem(
                      value: uaClashMeta,
                      child: Text(tr('clash.meta（推荐）')),
                    ),
                    DropdownMenuItem(
                      value: uaV2rayN,
                      child: Text(tr('v2rayN（只返回链接）')),
                    ),
                    DropdownMenuItem(value: 'custom', child: Text(tr('自定义'))),
                  ],
                  onChanged: (v) => set(() => ua = v!),
                ),
                if (ua == 'custom')
                  prism.TextField(
                    controller: customUa,
                    decoration: prism.InputDecoration(hintText: tr('自定义 UA')),
                  ),
                PrismSwitchTile(
                  title: Text(tr('自动更新')),
                  subtitle: Text(tr('每 {0} 小时（App 打开时检查）', [hours])),
                  value: auto,
                  onChanged: (v) => set(() => auto = v),
                ),
                if (auto)
                  GlassSlider(
                    value: hours.toDouble().clamp(1, 72),
                    min: 1,
                    max: 72,
                    divisions: 71,
                    label: tr('{0} 小时', [hours]),
                    onChanged: (v) => set(() => hours = v.round()),
                  ),
                PrismSwitchTile(
                  title: Text(tr('连接时通过代理更新')),
                  subtitle: Text(tr('订阅地址被墙时打开')),
                  value: viaProxy,
                  onChanged: (v) => set(() => viaProxy = v),
                ),
                const SizedBox(height: 8),
                prism.FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(tr('保存')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok != true) return;
    await s.saveProfileSettings(
      p.id,
      name: name.text.trim().isEmpty ? null : name.text.trim(),
      url: url.text.trim().isEmpty ? null : url.text.trim(),
      userAgent: ua == 'custom' ? customUa.text.trim() : ua,
      autoUpdate: auto,
      intervalMin: hours * 60,
      useProxy: viaProxy,
    );
  } finally {
    name.dispose();
    url.dispose();
    customUa.dispose();
  }
}

/// SPEC §3.5 update report: counts, warnings, borrowed-group changes, and a
/// way into the "待确认" list.
Future<void> showUpdateReport(
  BuildContext context,
  AppState s,
  int profileId,
  UpdateReport r,
) {
  return prism.showFloatingDialog<void>(
    context: context,
    child: Builder(
      builder: (c) => prism.AlertDialog(
        title: tr('更新完成'),
        actions: [
          if (r.needsReview > 0 || r.stale > 0)
            prism.TextButton(
              onPressed: () {
                Navigator.pop(c);
                push(context, NodesPage(profileId: profileId));
              },
              child: Text(tr('查看节点')),
            ),
          prism.FilledButton(
            onPressed: () => Navigator.pop(c),
            child: Text(tr('好')),
          ),
        ],
        child: SizedBox(
          width: 400,
          // The alert already scrolls its child.
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _row(tr('沿用（含改名、换序）'), r.matched),
              _row(tr('新增'), r.inserted),
              _row(tr('删除'), r.deleted),
              _row(tr('已移除但保留（有你的数据）'), r.stale),
              _row(tr('待确认'), r.needsReview),
              if (r.duplicates > 0) _row(tr('完全重复，已合并'), r.duplicates),
              for (final l in r.borrowerChanges)
                PrismTile(
                  leading: const Icon(Icons.call_split, size: 18),
                  title: Text(l),
                ),
              if (r.warnings.isNotEmpty) ...[
                const prism.Divider(),
                for (final w in r.warnings)
                  PrismTile(
                    leading: const Icon(Icons.info_outline, size: 18),
                    title: Text(w),
                  ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

Widget _row(String label, int n) => PrismTile(
  title: Text(label),
  trailing: Text('$n', style: const TextStyle(fontWeight: FontWeight.w600)),
);

/// Fades and lifts its child in once, a little later for each index, so a
/// list arrives in order instead of all at once.
class _RiseIn extends StatelessWidget {
  const _RiseIn({super.key, required this.index, required this.child});
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final start = (index * 0.08).clamp(0.0, 0.6);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 520),
      curve: Interval(start, 1, curve: Curves.easeOutCubic),
      builder: (_, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * 12),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
