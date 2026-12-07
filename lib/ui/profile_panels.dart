import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../data/db.dart';
import '../domain/geo_region.dart';
import '../l10n/l10n.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'widgets.dart';

/// Custom popup content uses the same return-to-control route as PopupMenu.
/// A pushed editor or a data change must wait until the source has re-formed.
Future<void> closeProfilePanel(BuildContext panel, VoidCallback action) async {
  final route = ModalRoute.of(panel);
  if (route == null || !route.isCurrent) return;
  Navigator.of(panel).pop();
  await route.completed;
  action();
}

/// Shared, truly disabled glass control; PopupAnchor inspects its PressSurface.
class ProfilePanelButton extends StatelessWidget {
  const ProfilePanelButton({
    super.key,
    required this.enabled,
    required this.label,
    required this.icon,
    required this.popupBuilder,
  });

  final bool enabled;
  final String label;
  final IconData icon;
  final WidgetBuilder popupBuilder;

  @override
  Widget build(BuildContext context) => PrismBridge(
    child: prism.PopupAnchor(
      targetBuilder: (open) => prism.TextButton(
        onPressed: enabled ? open : null,
        style: prism.ButtonStyle.from(
          foregroundColor: Theme.of(context).colorScheme.onSurface,
          backgroundColor: Colors.transparent,
          backgroundBuilder: prism.LiquidGlass.buttonBackground(
            (_) => prism.LiquidGlassStyle.regular(prismSchemeOf(context)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          minimumSize: const Size(0, 40),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18),
            const SizedBox(width: 6),
            Flexible(child: Text(label)),
          ],
        ),
      ),
      popupBuilder: (context) => PrismBridge(child: popupBuilder(context)),
    ),
  );
}

/// Bounded content in the actual PopupAnchor platter. The route owns the glass,
/// source snapshot, safe-area placement and return animation.
class ProfilePanelFrame extends StatelessWidget {
  const ProfilePanelFrame({
    super.key,
    required this.title,
    required this.child,
    this.footer,
  });

  final String title;
  final Widget child;
  final Widget? footer;

  @override
  Widget build(BuildContext context) => PrismBridge(
    child: _ProfilePanelGlass(
      // A PopupRoute sits above the page's Material text defaults. PrismBridge
      // supplies prism theme data, but does not install DefaultTextStyle.
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!
            .copyWith(color: Theme.of(context).colorScheme.onSurface),
        child: LayoutBuilder(
          builder: (context, constraints) => SizedBox(
            width: math.min(480.0, constraints.maxWidth),
            height: math.min(600.0, constraints.maxHeight),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: constraints.maxHeight < 360 ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      prism.IconButton(
                        tooltip: tr('关闭'),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Expanded(child: child),
                if (footer != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: constraints.maxHeight * .35,
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: footer,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _ProfilePanelGlass extends StatelessWidget {
  const _ProfilePanelGlass({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final animation = ModalRoute.of(context)?.animation;
    Widget surface(bool settled) => prism.LiquidGlass(
      style: prism.LiquidGlassStyle.menu(prismSchemeOf(context))
          .scale(settled ? 1 : 0),
      borderRadius: BorderRadius.circular(20),
      child: ClipRRect(borderRadius: BorderRadius.circular(20), child: child),
    );
    if (animation == null) return surface(true);
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) =>
          surface(animation.status == AnimationStatus.completed),
    );
  }
}

class _PickSource {
  const _PickSource(this.profile, this.nodes);
  final Profile profile;
  final List<Node> nodes;
}

/// Draft library membership, retaining the ordering rules of PickNodesPage.
class ProfileLibraryPicker extends ConsumerStatefulWidget {
  const ProfileLibraryPicker({super.key, required this.origin});
  final BuildContext origin;

  @override
  ConsumerState<ProfileLibraryPicker> createState() =>
      _ProfileLibraryPickerState();
}

class _ProfileLibraryPickerState extends ConsumerState<ProfileLibraryPicker> {
  List<_PickSource>? _sources;
  final _selected = <int>{};
  final _open = <int>{};
  String _query = '';
  bool _saving = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = ref.read(appStateProvider);
      final picked = await s.repo.libraryPickIds();
      final sources = <_PickSource>[];
      for (final p in s.profiles) {
        if (p.kind == 'library') continue;
        final nodes = [
          for (final n in await s.repo.nodesOf(p.id))
            if (n.mihomoSpec != null || n.xrayOutbound != null) n,
        ];
        if (nodes.isNotEmpty) sources.add(_PickSource(p, nodes));
      }
      if (!mounted) return;
      setState(() {
        _sources = sources;
        _selected.addAll(picked);
        _open.addAll([
          for (final src in sources)
            if (src.nodes.any((n) => _selected.contains(n.id))) src.profile.id,
        ]);
        if (_open.isEmpty && sources.isNotEmpty) {
          _open.add(sources.first.profile.id);
        }
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _save() async {
    if (_saving || ref.read(appStateProvider).busy) return;
    setState(() => _saving = true);
    final s = ref.read(appStateProvider);
    try {
      final eligible = {
        for (final src in _sources!)
          for (final n in src.nodes) n.id,
      };
      final current = await s.repo.libraryPickIds();
      final currentIds = current.toSet();
      final ids = [
        for (final id in current)
          if (!eligible.contains(id) || _selected.contains(id)) id,
        for (final src in _sources!)
          for (final n in src.nodes)
            if (_selected.contains(n.id) && !currentIds.contains(n.id)) n.id,
      ];
      if (!mounted) return;
      await closeProfilePanel(context, () {
        if (widget.origin.mounted && !s.busy) s.setLibraryPicks(ids);
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error;
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _saving || ref.watch(appStateProvider).busy;
    final sources = _sources;
    final q = _query.toLowerCase();
    // Descriptors are cheap; only visible source headers and node rows build.
    final rows = <Object>[];
    for (final source in sources ?? const <_PickSource>[]) {
      final nodes = source.nodes
          .where(
            (n) =>
                q.isEmpty ||
                (n.remark ?? n.upstreamName).toLowerCase().contains(q) ||
                n.type.toLowerCase().contains(q) ||
                (regionOf(n.upstreamName)?.zh.contains(q) ?? false),
          )
          .toList();
      if (nodes.isEmpty) continue;
      rows.add(_PickSource(source.profile, nodes));
      if (_open.contains(source.profile.id) || q.isNotEmpty) rows.addAll(nodes);
    }
    return ProfilePanelFrame(
      title: tr('挑选节点到节点库'),
      footer: prism.FilledButton(
        onPressed: busy || sources == null ? null : _save,
        child: Text(tr('保存（{0}）', [_selected.length])),
      ),
      child: sources == null
          ? Center(
              child: _error == null
                  ? const prism.ActivityIndicator()
                  : Text('$_error'),
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: 1 + (rows.isEmpty ? 1 : rows.length),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: prism.SearchField(
                      hintText: tr('搜索节点名称、地区或协议'),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  );
                }
                if (rows.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(tr('还没有订阅或本地配置。先导入订阅，再来挑选节点。')),
                  );
                }
                final row = rows[index - 1];
                if (row is _PickSource) {
                  final all = row.nodes.every((n) => _selected.contains(n.id));
                  return Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        prism.TextButton(
                          onPressed: busy
                              ? null
                              : () => setState(
                                  () => _open.contains(row.profile.id)
                                      ? _open.remove(row.profile.id)
                                      : _open.add(row.profile.id),
                                ),
                          child: Text(row.profile.name),
                        ),
                        prism.TextButton(
                          onPressed: busy
                              ? null
                              : () => setState(
                                  () => all
                                      ? _selected.removeAll(
                                          row.nodes.map((n) => n.id),
                                        )
                                      : _selected.addAll(
                                          row.nodes.map((n) => n.id),
                                        ),
                                ),
                          child: Text(
                            '${tr('已选 {0} / {1}', [row.nodes.where((n) => _selected.contains(n.id)).length, row.nodes.length])} · ${all ? tr('全不选') : tr('全选')}',
                          ),
                        ),
                      ],
                    ),
                  );
                }
                final n = row as Node;
                void toggle() => setState(
                  () => _selected.contains(n.id)
                      ? _selected.remove(n.id)
                      : _selected.add(n.id),
                );
                return PrismTile(
                  title: Text(
                    n.remark ?? n.upstreamName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        [n.type, if (n.stale) tr('已移除')].join(' · '),
                        style: TextStyle(color: Mimo.of(context).muted),
                      ),
                      NodeTags(n),
                    ],
                  ),
                  trailing: prism.Checkbox(
                    value: _selected.contains(n.id),
                    onChanged: busy ? null : (_) => toggle(),
                  ),
                  onTap: busy ? null : toggle,
                );
              },
            ),
    );
  }
}
