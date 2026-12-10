import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'mimo_dropdown.dart';
import '../app/app_state.dart';
import '../app/providers.dart';
import '../data/db.dart';
import '../data/profile_repo.dart';
import '../data/subscription_fetcher.dart';
import '../domain/rule_template.dart' show libraryRuleSource;
import 'adaptive.dart';
import 'borrow_page.dart';
import 'composition_page.dart';
import 'local_profile_page.dart';
import 'common.dart';
import 'glass.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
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
import 'capsule/popup.dart' as capsule;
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

/// What the profiles UI redraws for: data edits and the busy flag. Traffic
/// ticks call notifyListeners() every second but leave this record equal, so
/// Riverpod skips the page instead of rebuilding it (and its header blur).
({int revision, bool busy}) _profilesSignal(AppState s) =>
    (revision: s.dataRevision, busy: s.busy);

class _ProfilesPageState extends ConsumerState<ProfilesPage> {
  Future<_Info>? _info;
  int _rev = -1;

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
    final signal = ref.watch(appStateProvider.select(_profilesSignal));
    final s = ref.read(appStateProvider);
    // Reload only when the data changed, not on every traffic tick.
    if (_rev != signal.revision || _info == null) {
      _rev = signal.revision;
      _info = _load(s);
    }
    final lib = s.profiles.where((p) => p.kind == 'library').firstOrNull;
    final subs = s.profiles.where((p) => p.kind == 'subscription').toList();
    final m = Mimo.of(context);
    final content = FutureBuilder<_Info>(
      future: _info,
      builder: (context, snap) {
        final info = snap.data;
        return _TwoPane(
          padding: EdgeInsets.fromLTRB(
            16,
            4,
            16,
            24 + MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            _currentBar(context, s, info),
            _Section(tr('订阅')),
            if (subs.isEmpty)
              prism.Card(
                inert: true,
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('还没有订阅')),
                    const SizedBox(height: 6),
                    Text(
                      tr('点右上角「＋」导入订阅地址。节点和本地文件在节点库管理。'),
                      style: TextStyle(color: m.muted, fontSize: 12.5),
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
                  ),
                ),
              ),
            // Sources stay left and node management right on wide layouts.
            const _PaneBreak(),
            _Section(tr('节点')),
            if (lib != null) _libraryCard(context, s, lib, info),
          ],
        );
      },
    );
    return widget.standalone
        ? MimoPageScaffold(
            backgroundColor: Colors.transparent,
            appBar: mimoBar(
              context,
              tr('配置'),
              actions: [_importButton(context, s)],
            ),
            body: PrismBridge(child: content),
          )
        // Inside the shell the outer Scaffold already owns the page: adding a
        // second one only doubled the padding and broke the shared SafeArea.
        : PrismBridge(
            child: MimoPageChrome(
              safeTop: true,
              header: PageHeader(
                tr('配置'),
                actions: [_importButton(context, s)],
              ),
              child: content,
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
                  ? tr('选择订阅、节点库或本地来源')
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

  Widget _libraryCard(
    BuildContext context,
    AppState s,
    Profile lib,
    _Info? info,
  ) {
    final m = Mimo.of(context);
    final whole = lib.isActive && lib.soloNode == null;
    final localIds = {
      lib.id,
      for (final p in s.profiles)
        if (p.kind == 'local_yaml') p.id,
    };
    final count = info == null
        ? null
        : {
            for (final id in localIds)
              for (final n in info.byProfile[id] ?? const <Node>[]) n.id,
            ...info.pickIds,
          }.length;
    return _ProfileCard(
      key: const ValueKey('profile-node-library'),
      active: whole,
      onTap: s.busy || whole ? null : () => s.setActive(lib.id),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 4, 6),
            child: Row(
              children: [
                IconBadge(Icons.inventory_2_rounded, color: m.muted, size: 38),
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
                          ruleSourceLabel(s, libraryRuleSource(lib.ruleSource)),
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: m.muted),
                      ),
                    ],
                  ),
                ),
                if (whole) const _ProfileSelection(),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Row(
              key: const ValueKey('profile-library-actions'),
              children: [
                Expanded(flex: 2, child: _AddNodeButton(s: s)),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: ProfilePanelButton(
                    compact: true,
                    enabled: !s.busy,
                    label: tr('挑选节点'),
                    icon: Icons.playlist_add_rounded,
                    popupBuilder: (_) => ProfileLibraryPicker(origin: context),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: ProfilePanelButton(
                    compact: true,
                    enabled: !s.busy,
                    label: tr('查看节点'),
                    icon: Icons.expand_more_rounded,
                    popupBuilder: (_) =>
                        _LibraryNodesPanel(origin: context, profileId: lib.id),
                  ),
                ),
              ],
            ),
          ),
          if (s.profiles.any((p) => p.kind == 'local_yaml'))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: ProfilePanelButton(
                enabled: !s.busy,
                label: tr('本地来源'),
                icon: Icons.description_outlined,
                popupBuilder: (_) => _LocalSourcesPanel(origin: context),
              ),
            ),
        ],
      ),
    );
  }
}

/// Saved members and local nodes remain visible without rewriting membership.
class _LibraryNodes extends StatelessWidget {
  const _LibraryNodes({
    required this.s,
    required this.profileId,
    required this.info,
    required this.onRetry,
    required this.onDrag,
    this.error,
    this.panelOrigin,
    this.query = '',
  });
  final String query;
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
      final locals = s.profiles.where((p) => p.kind == 'local_yaml');
      bool matches(Node n) =>
          query.isEmpty ||
          '${n.remark ?? ''} ${n.upstreamName} ${n.type} ${_NodeListState._server(n)}'
              .toLowerCase()
              .contains(query.toLowerCase());
      final picks = data.picks.where(matches).toList();
      final unpicked = own
          .where((n) => !data.pickIds.contains(n.id) && matches(n))
          .toList();
      final localNodes = {
        for (final p in locals)
          p.id: (data.byProfile[p.id] ?? const <Node>[])
              .where((n) => !data.pickIds.contains(n.id) && matches(n))
              .toList(),
      };
      Widget nodeList(List<Node> nodes, {required bool picked, int? localId}) =>
          _NodeList(
            s: s,
            list: picked
                ? 'lib'
                : localId == null
                ? 'own'
                : 'local:$localId',
            canReorder: query.isEmpty,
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
                // Keep selected nodes in their original owner/order slots.
                final ordered = localId == null
                    ? own
                    : data.byProfile[localId]!;
                final reordered = ids.iterator;
                s.reorderNodes([
                  for (final n in ordered)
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
      if (picks.isEmpty &&
          unpicked.isEmpty &&
          localNodes.values.every((nodes) => nodes.isEmpty)) {
        content.add(
          message(
            Text(
              query.isEmpty ? tr('添加自建节点，或从订阅中挑选节点。') : tr('没有匹配的节点'),
              style: TextStyle(color: m.muted, fontSize: 12.5),
            ),
          ),
        );
      } else {
        if (picks.isNotEmpty) {
          content.add(nodeList(picks, picked: true));
        }
        if (unpicked.isNotEmpty) {
          content.add(nodeList(unpicked, picked: false));
        }
        for (final entry in localNodes.entries) {
          if (entry.value.isNotEmpty) {
            content.add(
              nodeList(entry.value, picked: false, localId: entry.key),
            );
          }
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
  const _LibraryNodesPanel({required this.origin, required this.profileId});
  final BuildContext origin;
  final int profileId;

  @override
  ConsumerState<_LibraryNodesPanel> createState() => _LibraryNodesPanelState();
}

class _LibraryNodesPanelState extends ConsumerState<_LibraryNodesPanel> {
  Future<_Info>? _data;
  int? _revision;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final signal = ref.watch(appStateProvider.select(_profilesSignal));
    final s = ref.read(appStateProvider);
    if (_data == null || _revision != signal.revision) {
      _revision = signal.revision;
      _data = _ProfilesPageState._load(s);
    }
    return FutureBuilder<_Info>(
      future: _data,
      builder: (context, snap) => ProfilePanelFrame(
        title: tr('节点库'),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: prism.TextField(
                decoration: prism.InputDecoration(hintText: tr('搜索节点')),
                onChanged: (value) => setState(() => _query = value.trim()),
              ),
            ),
            Expanded(
              child: _LibraryNodes(
                s: s,
                profileId: widget.profileId,
                info: snap.data,
                error: snap.error,
                query: _query,
                onRetry: () =>
                    setState(() => _data = _ProfilesPageState._load(s)),
                onDrag: (_) {},
                panelOrigin: widget.origin,
              ),
            ),
          ],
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
      compact: true,
      enabled: !s.busy,
      label: tr('添加'),
      icon: Icons.add_rounded,
      popupBuilder: (_) => capsule.PopupMenu(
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

/// Full local configs keep their source identity and activation semantics.
/// Only their management location moves under the library.
class _LocalSourcesPanel extends ConsumerStatefulWidget {
  const _LocalSourcesPanel({required this.origin});
  final BuildContext origin;

  @override
  ConsumerState<_LocalSourcesPanel> createState() => _LocalSourcesPanelState();
}

class _LocalSourcesPanelState extends ConsumerState<_LocalSourcesPanel> {
  int? _selected;

  void _open(Widget page) {
    final s = ref.read(appStateProvider);
    closeProfilePanel(context, () {
      if (widget.origin.mounted && !s.busy) push(widget.origin, page);
    });
  }

  @override
  Widget build(BuildContext context) {
    // Redraw for data edits only; traffic ticks leave dataRevision unchanged.
    ref.watch(appStateProvider.select((s) => s.dataRevision));
    final s = ref.read(appStateProvider);
    final sources = s.profiles.where((p) => p.kind == 'local_yaml').toList();
    final selected = sources.where((p) => p.id == _selected).firstOrNull;
    if (selected != null) {
      return _ProfileNodesPanel(
        key: ValueKey(selected.id),
        origin: widget.origin,
        profile: selected,
        onBack: () => setState(() => _selected = null),
      );
    }
    return ProfilePanelFrame(
      title: tr('本地来源'),
      child: ListView.builder(
        itemCount: sources.length,
        itemBuilder: (context, index) {
          final p = sources[index];
          return PrismTile(
            key: ValueKey('profile-local-source-${p.id}'),
            leading: const Icon(Icons.description_outlined),
            title: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(tr('完整配置 · 保留原文、规则与 DNS')),
            selected: p.isActive,
            onTap: s.busy || p.isActive
                ? null
                : () => closeProfilePanel(context, () {
                    if (widget.origin.mounted && !s.busy) s.setActive(p.id);
                  }),
            trailing: s.busy
                ? const SizedBox(width: 44)
                : PrismMenuButton(
                    tooltip: tr('更多'),
                    icon: const Icon(Icons.more_vert_rounded),
                    items: () => [
                      prism.PopupMenuItem(
                        label: tr('查看节点'),
                        onPressed: () {
                          if (mounted && !s.busy) {
                            setState(() => _selected = p.id);
                          }
                        },
                      ),
                      prism.PopupMenuItem(
                        label: tr('编辑原文'),
                        onPressed: () => _open(LocalProfilePage(profile: p)),
                      ),
                      prism.PopupMenuItem(
                        label: tr('加入其他来源的节点'),
                        onPressed: () => closeProfilePanel(context, () {
                          if (widget.origin.mounted && !s.busy) {
                            openComposition(widget.origin, s, p);
                          }
                        }),
                      ),
                      if (p.ruleSource != null)
                        prism.PopupMenuItem(
                          label: tr('规则来源'),
                          onPressed: () => _open(BorrowPage(profileId: p.id)),
                        ),
                      prism.PopupMenuItem(
                        label: tr('删除'),
                        danger: true,
                        onPressed: () => closeProfilePanel(context, () async {
                          if (!widget.origin.mounted || s.busy) return;
                          final borrowers = await s.repo.borrowersOf(p.id);
                          if (!widget.origin.mounted) return;
                          final extra = borrowers.isEmpty
                              ? ''
                              : tr('\n\n{0}正在借用它的规则，删除后会改用内置模板「绕过大陆」。', [
                                  borrowers
                                      .map((b) => tr('「{0}」', [b.name]))
                                      .join(tr('、')),
                                ]);
                          if (await confirm(
                            widget.origin,
                            tr('删除「{0}」？', [p.name]),
                            tr('这个本地来源的原文、节点及其修改都会删除。{0}', [extra]),
                            ok: tr('删除'),
                            danger: true,
                          )) {
                            await s.deleteProfile(p.id);
                          }
                        }),
                      ),
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class _ProfileNodesPanel extends ConsumerStatefulWidget {
  const _ProfileNodesPanel({
    super.key,
    required this.origin,
    required this.profile,
    this.onBack,
  });
  final BuildContext origin;
  final Profile profile;
  final VoidCallback? onBack;

  @override
  ConsumerState<_ProfileNodesPanel> createState() => _ProfileNodesPanelState();
}

class _ProfileNodesPanelState extends ConsumerState<_ProfileNodesPanel> {
  Future<(List<Node>, Set<int>)>? _data;
  int? _revision;

  Future<(List<Node>, Set<int>)> _load(AppState s) async {
    final ids = await s.repo.libraryPickIds();
    final nodes = await s.repo.nodesOf(widget.profile.id);
    return (nodes, ids.toSet());
  }

  @override
  Widget build(BuildContext context) {
    final signal = ref.watch(appStateProvider.select(_profilesSignal));
    final s = ref.read(appStateProvider);
    if (_data == null || _revision != signal.revision) {
      _revision = signal.revision;
      _data = _load(s);
    }
    void open(Widget page) => closeProfilePanel(context, () {
      if (widget.origin.mounted && !s.busy) push(widget.origin, page);
    });
    return FutureBuilder(
      future: _data,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final nodes = data?.$1;
        return ProfilePanelFrame(
          title: widget.profile.name,
          footer: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.profile.kind == 'subscription')
                _LibraryDropTarget(
                  s: s,
                  pickedIds: data?.$2,
                  sourceId: widget.profile.id,
                ),
              Wrap(
                spacing: 8,
                children: [
                  if (widget.onBack != null)
                    prism.TextButton(
                      onPressed: s.busy ? null : widget.onBack,
                      child: Text(tr('本地来源')),
                    ),
                  prism.TextButton(
                    onPressed: s.busy
                        ? null
                        : () => open(NodesPage(profileId: widget.profile.id)),
                    child: Text(tr('节点')),
                  ),
                  if (widget.profile.kind == 'local_yaml')
                    _ProfileAction(
                      onPressed: s.busy
                          ? null
                          : () =>
                                open(LocalProfilePage(profile: widget.profile)),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: Text(tr('编辑原文')),
                    ),
                ],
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
                  list: 'sub:${widget.profile.id}',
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

/// Panel-local target keeps adding unpicked nodes available without outer rows.
class _LibraryDropTarget extends StatelessWidget {
  const _LibraryDropTarget({
    required this.s,
    required this.pickedIds,
    required this.sourceId,
  });
  final AppState s;
  final Set<int>? pickedIds;
  final int sourceId;

  bool accepts(_Drag drag) =>
      !s.busy &&
      drag.list == 'sub:$sourceId' &&
      drag.node.ownerProfile == sourceId &&
      !(pickedIds?.contains(drag.node.id) ?? true);

  @override
  Widget build(BuildContext context) => DragTarget<_Drag>(
    onWillAcceptWithDetails: (d) => accepts(d.data),
    onAcceptWithDetails: (d) {
      if (accepts(d.data)) s.addLibraryPick(d.data.node.id);
    },
    builder: (context, candidates, _) => Padding(
      padding: const EdgeInsets.all(8),
      child: Text(
        candidates.isEmpty ? tr('拖到这里加入节点库') : tr('松手加入节点库'),
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).colorScheme.primary),
      ),
    ),
  );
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
        return LayoutSwitchFade(
          layout: two,
          child: _layout(context, two, at, c),
        );
      },
    );
  }

  Widget _layout(BuildContext context, bool two, int at, BoxConstraints c) {
    if (!two) {
      return ListView(
        padding: MimoPageInsets.padding(context, padding),
        children: children,
      );
    }
    final extra = ((c.maxWidth - 1400) / 2).clamp(0.0, double.infinity);
    Widget col(List<Widget> w) =>
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: w);
    return SingleChildScrollView(
      padding: MimoPageInsets.padding(
        context,
        padding.copyWith(
          left: padding.left + extra,
          right: padding.right + extra,
        ),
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
    this.canReorder = true,
    this.panelOrigin,
  });
  final bool lazy;
  final bool sliver;
  final bool libraryNodes;
  final bool canReorder;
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
          widget.canReorder &&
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
        maxSimultaneousDrags: widget.s.busy || !widget.canReorder ? 0 : 1,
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
    final source = widget.s.profiles
        .where((p) => p.id == n.ownerProfile)
        .firstOrNull;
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
                Tag(
                  own
                      ? tr('自建节点')
                      : source?.kind == 'local_yaml'
                      ? tr('本地来源：{0}', [source!.name])
                      : tr('订阅挑选'),
                  color: m.muted,
                ),
              NodeTags(n),
              if ((widget.list == 'own' || widget.list.startsWith('local:')) &&
                  inLib == false)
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
  if (src == 'template:map') return tr('应用内置分流');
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
    super.key,
    required this.active,
    required this.child,
    this.onTap,
  });
  final bool active;
  final Widget child;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Semantics(
      selected: active,
      child: AnimatedContainer(
        curve: Curves.easeOutCubic,
        duration: const Duration(milliseconds: 240),
        decoration: BoxDecoration(
          color: m.panel,
          borderRadius: BorderRadius.circular(kRadius),
          border: Border.all(color: Colors.transparent, width: 1.5),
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

class _SubscriptionCard extends StatelessWidget {
  const _SubscriptionCard({
    required this.s,
    required this.p,
    required this.nodes,
  });
  final AppState s;
  final Profile p;
  final List<Node>? nodes;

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
      key: ValueKey('profile-source-${p.id}'),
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
                    if (pureNode && local)
                      prism.PopupMenuItem(
                        label: tr('规则来源'),
                        onPressed: () => _menu(context, 'rules'),
                      ),
                    prism.PopupMenuItem(
                      label: tr('加入其他来源的节点'),
                      onPressed: () => _menu(context, 'compose'),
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
              child: ProfilePanelButton(
                enabled: !s.busy,
                label: tr('查看节点'),
                icon: Icons.expand_more_rounded,
                popupBuilder: (_) =>
                    _ProfileNodesPanel(origin: context, profile: p),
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
      case 'rules':
        await push(context, BorrowPage(profileId: p.id));
      case 'compose':
        await openComposition(context, s, p);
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
