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
import 'import_page.dart';
import 'node_builder_page.dart';
import 'node_form.dart';
import 'node_page.dart';
import 'nodes_page.dart';
import 'patch_review.dart';
import 'pick_nodes_page.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';
import 'prism_bridge.dart';
import 'prism_menu.dart';

/// docs/M3.2.md R6 + docs/M3.3.md R5/R6: three parts — ① 节点库, ② 自建节点
/// (each usable on its own), ③ 订阅. Tap a card to switch to it; expand it to
/// see its nodes; long-press a node to drag it (reorder within its list, or
/// drop on the library to add it there); "⋮" on a node edits it.
class ProfilesPage extends ConsumerStatefulWidget {
  const ProfilesPage({super.key});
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
  final _open = <String>{};
  bool _dial = false;
  _Drag? _dragging;

  Future<_Info> _load(AppState s) async {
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
      body: Stack(
        fit: StackFit.expand,
        children: [
          FutureBuilder<_Info>(
            future: _info,
            builder: (context, snap) {
              final info = snap.data;
              _pickIds = info?.pickIds;
              final own = lib == null
                  ? const <Node>[]
                  : info?.byProfile[lib.id] ?? const <Node>[];
              return _TwoPane(
                // 110 clears the import button; the dock floats below it.
                padding: EdgeInsets.fromLTRB(
                  16,
                  4,
                  16,
                  110 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  _Section(
                    tr('节点库'),
                    icon: Icons.inventory_2_rounded,
                    hint: tr('你自己的节点集合，规则可以自由选择；长按自建或订阅里的节点拖到这里即可加入'),
                  ),
                  if (lib != null) _libraryCard(context, s, lib, info),
                  _Section(
                    tr('自建节点'),
                    icon: Icons.dns_rounded,
                    hint: tr('单独导入的节点，点一下就只用这一个节点'),
                    action: prism.TextButton.icon(
                      onPressed: s.busy
                          ? null
                          : () => push(context, const ImportPage()),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(tr('添加')),
                    ),
                  ),
                  if (lib != null)
                    own.isEmpty
                        ? PrismBridge(
                            child: prism.Card(
                              child: Text(
                                tr(
                                  '还没有自建节点。点「添加」粘贴 vless:// ss:// 等分享链接，或扫码导入。',
                                ),
                                style: TextStyle(color: m.muted),
                              ),
                            ),
                          )
                        : PrismBridge(
                            child: prism.Card(
                              padding: EdgeInsets.zero,
                              child: _NodeList(
                                s: s,
                                list: 'own',
                                nodes: own,
                                activeId: s.active?.id == lib.id
                                    ? s.active?.soloNode
                                    : null,
                                inLibrary: info?.pickIds,
                                onTap: (n) => s.activateNode(n.id),
                                onReorder: (ids) => s.reorderNodes(ids),
                                onDrag: (d) => setState(() => _dragging = d),
                              ),
                            ),
                          ),
                  // Wide: the library and own nodes on the left, the
                  // subscriptions on the right.
                  const _PaneBreak(),
                  _Section(
                    tr('订阅'),
                    icon: Icons.cloud_download_rounded,
                    hint: tr('机场订阅和本地 Clash 配置，点卡片切换'),
                  ),
                  if (subs.isEmpty)
                    PrismBridge(
                      child: prism.Card(
                        child: Text(
                          tr('还没有订阅。点右下角「导入」粘贴订阅地址、分享链接或整篇 Clash 配置。'),
                        ),
                      ),
                    ),
                  for (final p in subs)
                    Padding(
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
                      onWillAcceptWithDetails: (d) => _canDropOnLibrary(d.data),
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
      // The dock floats over the page, so the button keeps its distance.
      floatingActionButton: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        child: _ImportDial(
          open: _dial,
          busy: s.busy,
          onToggle: () => setState(() => _dial = !_dial),
          onPick: (src) {
            setState(() => _dial = false);
            push(
              context,
              src == ImportStart.form
                  ? const NodeBuilderPage()
                  : ImportPage(start: src),
            );
          },
        ),
      ),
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
    _Info? info,
  ) {
    final m = Mimo.of(context);
    final whole = lib.isActive && lib.soloNode == null;
    final open = _open.contains('lib');
    final ownCount = info?.picks.where((n) => n.ownerProfile == lib.id).length;
    final subCount = info == null ? null : info.picks.length - ownCount!;
    return DragTarget<_Drag>(
      onWillAcceptWithDetails: (d) => _canDropOnLibrary(d.data),
      onAcceptWithDetails: (d) => _addToLibrary(context, s, d.data.node),
      builder: (context, cand, _) => _ActiveBorder(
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
                  const IconBadge(
                    Icons.inventory_2_rounded,
                    filled: true,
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
                          tr('规则：{0}', [ruleSourceLabel(s, lib.ruleSource)]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: m.muted),
                        ),
                      ],
                    ),
                  ),
                  if (whole) Tag(tr('当前')),
                  PrismMenuButton(
                    tooltip: tr('更多'),
                    icon: Icon(Icons.more_vert_rounded, color: m.muted),
                    items: () => [
                      prism.PopupMenuItem(
                        label: tr('挑选节点'),
                        onPressed: () => push(context, const PickNodesPage()),
                      ),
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
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 6),
              child: Row(
                children: [
                  _Stat(tr('自建节点'), '${ownCount ?? '…'}'),
                  _Stat(tr('从订阅挑选'), '${subCount ?? '…'}'),
                  prism.TextButton.icon(
                    onPressed: () => setState(
                      () => open ? _open.remove('lib') : _open.add('lib'),
                    ),
                    icon: Icon(
                      open
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 20,
                    ),
                    label: Text(open ? tr('收起') : tr('查看节点')),
                  ),
                ],
              ),
            ),
            if (open)
              (info?.picks.isEmpty ?? true)
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      child: Text(
                        tr('节点库是空的。长按自建或订阅里的节点拖到这张卡片上，或用「⋮ → 挑选节点」。'),
                        style: TextStyle(color: m.muted, fontSize: 12.5),
                      ),
                    )
                  : _NodeList(
                      s: s,
                      list: 'lib',
                      nodes: info!.picks,
                      onReorder: (ids) => s.setLibraryPicks(ids),
                      onDrag: (d) => setState(() => _dragging = d),
                      inLibrary: info.pickIds,
                      onRemove: (n) => s.removeLibraryPick(n.id),
                    ),
          ],
        ),
      ),
    );
  }
}

/// Floating import button that unfolds into the import sources.
/// The import button and its menu. Opening, the entries rise out of the
/// button one after another (nearest first), growing and fading in;
/// closing plays it backwards.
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
    {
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
}

class _ImportDial extends StatefulWidget {
  const _ImportDial({
    required this.open,
    required this.busy,
    required this.onToggle,
    required this.onPick,
  });
  final bool open, busy;
  final VoidCallback onToggle;
  final ValueChanged<ImportStart> onPick;
  @override
  State<_ImportDial> createState() => _ImportDialState();
}

class _ImportDialState extends State<_ImportDial>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    reverseDuration: const Duration(milliseconds: 220),
    value: widget.open ? 1 : 0,
  );

  /// Open, the menu and its scrim are drawn in the window's overlay, so the
  /// whole window dims (header and navigation too), with the button and
  /// its entries above the scrim.
  final _portal = OverlayPortalController();
  final _anchor = GlobalKey();

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((st) {
      if (st == AnimationStatus.dismissed && _portal.isShowing && mounted) {
        setState(_portal.hide);
      }
    });
    if (widget.open) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => mounted ? setState(_portal.show) : null,
      );
    }
  }

  @override
  void didUpdateWidget(_ImportDial old) {
    super.didUpdateWidget(old);
    if (widget.open != old.open) {
      if (widget.open) {
        _portal.show();
        _c.forward();
      } else {
        _c.reverse();
      }
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  /// One entry's own 0..1 progress: entry [j] counted from the button.
  double _t(int j, int n) {
    const span = 0.55;
    final start = n <= 1 ? 0.0 : j * (1 - span) / (n - 1);
    final v = ((_c.value - start) / span).clamp(0.0, 1.0);
    return (_c.status == AnimationStatus.reverse
            ? Curves.easeInCubic
            : Curves.easeOutBack)
        .transform(v);
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final items = [
      if (canScanCamera)
        (ImportStart.camera, Icons.qr_code_scanner_rounded, tr('扫描二维码')),
      if (canScanCamera)
        (ImportStart.image, Icons.image_search_rounded, tr('识别图片二维码')),
      (ImportStart.clipboard, Icons.content_paste_rounded, tr('从剪贴板导入')),
      (ImportStart.file, Icons.file_open_rounded, tr('从文件导入')),
      (ImportStart.manual, Icons.edit_note_rounded, tr('手动输入')),
      (ImportStart.form, Icons.tune_rounded, tr('填写节点参数')),
    ];
    return LayoutBuilder(
      builder: (context, c) => OverlayPortal(
        controller: _portal,
        overlayChildBuilder: (_) => _overlay(context, m, items, c.maxHeight),
        child: Opacity(
          opacity: _portal.isShowing ? 0 : 1,
          child: KeyedSubtree(key: _anchor, child: _button(context)),
        ),
      ),
    );
  }

  Widget _button(BuildContext context) {
    final m = Mimo.of(context);
    final cs = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => GestureDetector(
        onTap: widget.busy ? null : widget.onToggle,
        child: GlassSurface(
          radius: 20,
          onDark: m.dark,
          blur: 20,
          glow: cs.primary.withValues(alpha: 0.25),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Transform.rotate(
                angle: Curves.easeOutCubic.transform(_c.value) * 0.785398,
                child: Icon(Icons.add, color: cs.primary, size: 22),
              ),
              const SizedBox(width: 8),
              AnimatedSwitcher(
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                duration: const Duration(milliseconds: 180),
                child: Text(
                  widget.open ? tr('关闭') : tr('导入'),
                  key: ValueKey(widget.open),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: m.dark ? Colors.white : Colors.black,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _overlay(
    BuildContext context,
    Mimo m,
    List<(ImportStart, IconData, String)> items,
    double height,
  ) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) {
        final box = _anchor.currentContext?.findRenderObject() as RenderBox?;
        final ov = Overlay.of(context).context.findRenderObject() as RenderBox?;
        if (box == null || ov == null || !box.attached || !box.hasSize) {
          return const SizedBox.shrink();
        }
        final br = box.localToGlobal(
          box.size.bottomRight(Offset.zero),
          ancestor: ov,
        );
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: widget.open ? widget.onToggle : null,
                child: ColoredBox(
                  color: Colors.black.withValues(
                    alpha: 0.4 * Curves.easeOut.transform(_c.value),
                  ),
                ),
              ),
            ),
            Positioned(
              right: ov.size.width - br.dx,
              bottom: ov.size.height - br.dy,
              child: _build(context, m, items, height),
            ),
          ],
        );
      },
    );
  }

  Widget _build(
    BuildContext context,
    Mimo m,
    List<(ImportStart, IconData, String)> items,
    double height,
  ) {
    const step = 50.0; // one entry's height with its gap
    // A short page (a phone on its side) has no room for six entries above
    // the button: they then form columns side by side, each rising from the
    // button. Measured in the space the page gives the button — the screen
    // height let the column outgrow the page and push the button out of
    // sight.
    final room = height - 56 - 24;
    final perColumn = (room / step).floor().clamp(1, items.length);
    final fromButton = items.reversed.toList(); // nearest first
    final columns = <List<(int, int, (ImportStart, IconData, String))>>[];
    for (final (j, it) in fromButton.indexed) {
      final c = j ~/ perColumn;
      if (columns.length <= c) columns.add([]);
      columns[c].add((j, j % perColumn, it));
    }

    Widget entry(int j, int row, (ImportStart, IconData, String) it) {
      final (src, icon, label) = it;
      final t = _t(j, items.length);
      return IgnorePointer(
        ignoring: !widget.open,
        child: Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            // Starts inside the import button and rises to its place.
            offset: Offset(0, (1 - t) * step * (row + 1)),
            child: Transform.scale(
              scale: 0.5 + 0.5 * t,
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 10, left: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlassSurface(
                      radius: 12,
                      onDark: m.dark,
                      blur: 14,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      child: Text(
                        label,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                          color: m.dark ? Colors.white : Colors.black,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    GlassIconButton(
                      icon: icon,
                      onTap: () => widget.onPick(src),
                      size: 40,
                      onDark: m.dark,
                      accent: Theme.of(context).colorScheme.primary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (_c.value > 0)
            Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final col in columns.reversed)
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final (j, row, it) in col.reversed)
                        entry(j, row, it),
                    ],
                  ),
              ],
            ),
          _button(context),
        ],
      ),
    );
  }
}

/// Nodes of one list. Long-press lifts a row: drop it on another row of the
/// same list to move it there, or on the library to add it.
class _NodeList extends StatelessWidget {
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
  });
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
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Column(
      children: [
        for (final (i, n) in nodes.indexed) ...[
          if (i > 0)
            const Padding(
              padding: EdgeInsets.only(left: 60),
              child: prism.Divider(height: 1, thickness: 1),
            ),
          DragTarget<_Drag>(
            onWillAcceptWithDetails: (d) =>
                d.data.list == list && d.data.node.id != n.id,
            onAcceptWithDetails: (d) {
              final ids = [
                for (final x in nodes)
                  if (x.id != d.data.node.id) x.id,
              ];
              ids.insert(ids.indexOf(n.id), d.data.node.id);
              onReorder(ids);
            },
            builder: (context, cand, _) => LongPressDraggable<_Drag>(
              data: _Drag(n, list),
              onDragStarted: () => onDrag(_Drag(n, list)),
              onDragEnd: (_) => onDrag(null),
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
              childWhenDragging: Opacity(
                opacity: 0.35,
                child: _row(context, n),
              ),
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
          ),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, Node n) {
    final m = Mimo.of(context);
    final active = n.id == activeId && activeId != null;
    final inLib = inLibrary?.contains(n.id);
    // The node row's menu, once per row: the menu items only pick a value.
    Future<void> pick(String v) async {
      switch (v) {
        case 'edit':
          if (n.mihomoSpec == null) {
            await push(context, NodePage(nodeId: n.id));
          } else {
            await push(context, NodeFormPage(nodeId: n.id));
            await s.change(() async {});
          }
        case 'detail':
          await push(context, NodePage(nodeId: n.id));
        case 'lib':
          await s.addLibraryPick(n.id);
          if (context.mounted) {
            snack(context, tr('已加入节点库：{0}', [n.remark ?? n.upstreamName]));
          }
        case 'remove':
          onRemove?.call(n);
        case 'unlib':
          await s.removeLibraryPick(n.id);
          if (context.mounted) {
            snack(context, tr('已移出节点库：{0}', [n.remark ?? n.upstreamName]));
          }
        case 'delete':
          if (await confirm(
            context,
            tr('删除「{0}」？', [n.remark ?? n.upstreamName]),
            tr('这个自建节点会被删除。'),
            ok: tr('删除'),
            danger: true,
          )) {
            await s.editNodes(() => s.repo.deleteNodes([n.id]));
          }
      }
    }

    return PrismTile(
      selected: active,
      leading: IconBadge(
        active ? Icons.radio_button_checked_rounded : Icons.dns_rounded,
        size: 30,
        color: n.stale ? m.muted : null,
      ),
      title: Text(
        n.remark ?? n.upstreamName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          color: n.stale ? m.muted : null,
        ),
      ),
      subtitle: Text(
        [
          n.type,
          _server(n),
          if (n.userPatch != null) tr('已修改'),
        ].where((x) => x.isNotEmpty).join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          NodeTags(n),
          if (list == 'own' && inLib == false) ...[
            const SizedBox(width: 4),
            Tag(tr('不在库中'), color: m.muted),
          ],
          if (list.startsWith('sub:') && inLib == true) ...[
            const SizedBox(width: 4),
            Icon(
              Icons.inventory_2_rounded,
              size: 15,
              color: Theme.of(context).colorScheme.primary,
            ),
          ],
          if (n.stale) ...[
            const SizedBox(width: 4),
            Tag(tr('已移除'), color: m.muted),
          ],
          PrismMenuButton(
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
              if (list != 'lib' && inLib == false)
                prism.PopupMenuItem(
                  label: tr('加入节点库'),
                  onPressed: () => pick('lib'),
                ),
              if (list != 'lib' && inLib == true)
                prism.PopupMenuItem(
                  label: tr('移出节点库'),
                  onPressed: () => pick('unlib'),
                ),
              if (onRemove != null)
                prism.PopupMenuItem(
                  label: tr('移出节点库'),
                  onPressed: () => pick('remove'),
                ),
              if (list == 'own')
                prism.PopupMenuItem(
                  label: tr('删除'),
                  danger: true,
                  onPressed: () => pick('delete'),
                ),
            ],
          ),
        ],
      ),
      onTap: onTap == null
          ? () => push(context, NodePage(nodeId: n.id))
          : () => onTap!(n),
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
  const _Section(this.title, {this.hint, this.action, this.icon});
  final String title;
  final String? hint;
  final Widget? action;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    return PrismBridge(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (icon != null) ...[
              IconBadge(icon!, size: 30),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: prism.ListHeader(title: title, caption: hint),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}

/// Opened from the home page's profile chip.
class ProfilesPageRoute extends StatelessWidget {
  const ProfilesPageRoute({super.key});
  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: mimoBar(context, tr('配置')), body: const ProfilesPage());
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

/// A tappable panel with the accent outline when the profile is in use.
class _ActiveBorder extends StatelessWidget {
  const _ActiveBorder({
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
    return AnimatedContainer(
      curve: Curves.easeOutCubic,
      duration: const Duration(milliseconds: 150),
      decoration: BoxDecoration(
        color: m.panel,
        gradient: active || highlight ? m.accentSoft : null,
        borderRadius: BorderRadius.circular(kRadius),
        border: Border.all(
          color: highlight
              ? cs.primary
              : (active ? cs.primary.withValues(alpha: 0.7) : m.border),
          width: active || highlight ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: prism.PressRegion(
        onTap: onTap,
        overlay: prism.PressRegion.pressOverlay,
        child: child,
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.label, this.value, {this.sub, this.color});
  final String label, value;
  final String? sub;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: m.muted)),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          if (sub != null)
            Text(
              sub!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: color ?? m.muted),
            ),
        ],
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

    return _ActiveBorder(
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
                    color: local ? Mimo.cyan : null,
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
                if (p.isActive) Tag(tr('当前')),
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
                        FractionallySizedBox(
                          widthFactor: ratio,
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: ratio > 0.9 ? null : m.accent,
                              color: ratio > 0.9 ? m.bad : null,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Stat(
                      tr('剩余流量'),
                      fmtBytes(left),
                      sub: total == null
                          ? null
                          : tr('共 {0}', [fmtBytes(total)]),
                      color: leftColor,
                    ),
                    _Stat(
                      tr('到期'),
                      expireValue,
                      sub: expireSub,
                      color: expireColor,
                    ),
                    _Stat(
                      tr('更新于'),
                      fmtTime(p.lastUpdatedAt),
                      sub: p.autoUpdate
                          ? tr('每 {0} 小时自动', [
                              ((p.updateIntervalMin ?? 1440) / 60).round(),
                            ])
                          : tr('手动更新'),
                    ),
                  ],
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
            Row(
              children: [
                if (local)
                  prism.TextButton.icon(
                    onPressed: s.busy
                        ? null
                        : () => push(context, LocalProfilePage(profile: p)),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: Text(tr('编辑')),
                  ),
                const Spacer(),
                prism.TextButton.icon(
                  onPressed: onToggle,
                  icon: Icon(
                    open
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 20,
                  ),
                  label: Text(open ? tr('收起') : tr('查看节点')),
                ),
              ],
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
