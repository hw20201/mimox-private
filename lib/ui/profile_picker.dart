import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../data/db.dart';
import '../l10n/l10n.dart';
import 'card_panel.dart';
import 'common.dart';
import 'import_page.dart';
import 'capsule/popup.dart' as capsule;
import 'prism_bridge.dart';
import 'glass_style.dart';
import 'prism_tiles.dart';
import 'profile_panels.dart';
import 'profiles_page.dart';
import 'theme.dart';

/// Existing home callers retain their API. Configuration uses the real anchor.
Future<void> showProfilePicker(
  BuildContext from, {
  bool showManageAction = true,
}) => showCardPanel<void>(
  from,
  width: 480,
  builder: (_) =>
      _ProfilePicker(origin: from, showManageAction: showManageAction),
);

/// The icon or labelled capsule is the actual source captured by PopupAnchor.
class ProfilePickerButton extends ConsumerWidget {
  const ProfilePickerButton({
    super.key,
    this.showManageAction = false,
    this.label,
  });

  final bool showManageAction;

  /// Null keeps the compact 44 by 44 arrow used by configuration cards.
  final String? label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(appStateProvider.select((s) => s.busy));
    final scheme = prismSchemeOf(context);
    final background = prism.LiquidGlass.buttonBackground(
      (_) => glassControl(scheme),
    );
    return PrismBridge(
      child: capsule.PopupAnchor(
        targetBuilder: (open) {
          final name = label;
          if (name != null) {
            // Keep the home shortcut compact; the picker shows the full name.
            return prism.Tooltip(
              message: tr('切换配置'),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 112),
                child: prism.TextButton(
                  onPressed: busy ? null : open,
                  style: prism.ButtonStyle.from(
                    foregroundColor: scheme.onSurface,
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    backgroundColor: Colors.transparent,
                    backgroundBuilder: background,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.expand_more_rounded, size: 14),
                    ],
                  ),
                ),
              ),
            );
          }
          return prism.IconButton(
            onPressed: busy ? null : open,
            tooltip: tr('切换配置'),
            icon: const Icon(Icons.unfold_more_rounded, size: 22),
            style: prism.ButtonStyle.from(
              fixedSize: const Size.square(44),
              padding: EdgeInsets.zero,
              backgroundColor: Colors.transparent,
              backgroundBuilder: background,
            ),
          );
        },
        popupBuilder: (_) => _ProfilePicker(
          origin: context,
          showManageAction: showManageAction,
          anchored: true,
        ),
      ),
    );
  }
}

class _ProfilePicker extends ConsumerStatefulWidget {
  const _ProfilePicker({
    required this.origin,
    required this.showManageAction,
    this.anchored = false,
  });
  final BuildContext origin;
  final bool showManageAction;
  final bool anchored;
  @override
  ConsumerState<_ProfilePicker> createState() => _ProfilePickerState();
}

class _ProfilePickerState extends ConsumerState<_ProfilePicker> {
  Future<(List<Node> own, int picks, Map<int, int> counts)>? _data;
  int? _rev;

  Future<(List<Node>, int, Map<int, int>)> _load(AppState s) async {
    final counts = <int, int>{};
    var own = const <Node>[];
    for (final p in s.profiles) {
      final nodes = await s.repo.nodesOf(p.id);
      counts[p.id] = nodes.length;
      if (p.kind == 'library') own = nodes;
    }
    return (own, (await s.repo.libraryPickIds()).length, counts);
  }

  Future<void> _use(VoidCallback action) => closeProfilePanel(context, () {
    if (!widget.origin.mounted) return;
    action();
  });

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    if (_rev != s.dataRevision || _data == null) {
      _rev = s.dataRevision;
      _data = _load(s);
    }
    final lib = s.profiles.where((p) => p.kind == 'library').firstOrNull;
    final subs = s.profiles.where((p) => p.kind == 'subscription').toList();
    final locals = s.profiles.where((p) => p.kind == 'local_yaml').toList();
    final active = s.active;
    final list = FutureBuilder(
      future: _data,
      builder: (context, snap) {
        final d = snap.data;
        final own = d?.$1 ?? const <Node>[];
        // Index sections rather than materializing a widget for every node.
        final libraryRows = lib == null
            ? 0
            : own.length + 2 + (locals.isEmpty ? 0 : locals.length + 1);
        return ListView.builder(
          shrinkWrap: !widget.anchored,
          padding: const EdgeInsets.only(bottom: 8),
          itemCount: libraryRows + 1 + (subs.isEmpty ? 1 : subs.length),
          itemBuilder: (context, index) {
            Widget heading(String title) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Text(
                title,
                style: TextStyle(
                  color: Mimo.of(context).muted,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            );
            if (lib != null && index < libraryRows) {
              if (index == 0) return heading(tr('节点库'));
              if (index == 1) {
                return _Choice(
                  icon: Icons.inventory_2_rounded,
                  title: tr('整个节点库'),
                  subtitle: d == null ? null : tr('{0} 个节点', [d.$2]),
                  selected: active?.id == lib.id && active?.soloNode == null,
                  onTap: s.busy
                      ? null
                      : () => _use(() {
                          if (!s.busy) s.setActive(lib.id);
                        }),
                );
              }
              final localIndex = index - own.length - 3;
              if (index >= own.length + 2) {
                if (localIndex < 0) return heading(tr('本地来源'));
                final p = locals[localIndex];
                return _Choice(
                  icon: Icons.description_rounded,
                  title: p.name,
                  subtitle: tr('完整配置 · 保留原文、规则与 DNS'),
                  selected: p.isActive,
                  onTap: s.busy
                      ? null
                      : () => _use(() {
                          if (!s.busy) s.setActive(p.id);
                        }),
                );
              }
              final n = own[index - 2];
              return _Choice(
                icon: Icons.dns_rounded,
                title: n.remark ?? n.upstreamName,
                subtitle: tr('只用这一个节点 · {0}', [n.type]),
                selected: active?.id == lib.id && active?.soloNode == n.id,
                onTap: s.busy
                    ? null
                    : () => _use(() {
                        if (!s.busy) s.activateNode(n.id);
                      }),
              );
            }
            final subIndex = index - libraryRows - 1;
            if (subIndex < 0) return heading(tr('订阅'));
            if (subs.isEmpty) {
              return Padding(
                padding: const EdgeInsets.all(20),
                child: Text(tr('还没有订阅')),
              );
            }
            final p = subs[subIndex];
            return _Choice(
              icon: Icons.cloud_rounded,
              title: p.name,
              subtitle: d == null ? null : tr('{0} 个节点', [d.$3[p.id] ?? 0]),
              selected: p.isActive,
              onTap: s.busy
                  ? null
                  : () => _use(() {
                      if (!s.busy) s.setActive(p.id);
                    }),
            );
          },
        );
      },
    );
    final footer = OverflowBar(
      alignment: widget.showManageAction
          ? MainAxisAlignment.spaceBetween
          : MainAxisAlignment.end,
      overflowAlignment: OverflowBarAlignment.end,
      overflowSpacing: 8,
      children: [
        if (widget.showManageAction)
          prism.TextButton(
            onPressed: () =>
                _use(() => push(widget.origin, const ProfilesPageRoute())),
            child: Text(tr('管理配置')),
          ),
        prism.FilledButton.icon(
          onPressed: s.busy
              ? null
              : () => _use(() {
                  if (!s.busy) push(widget.origin, const ImportPage());
                }),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(tr('导入')),
        ),
      ],
    );
    if (widget.anchored) {
      return ProfilePanelFrame(title: tr('切换配置'), footer: footer, child: list);
    }
    return PrismBridge(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 10, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('切换配置'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                prism.IconButton(
                  tooltip: tr('关闭'),
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Flexible(child: list),
          const prism.Divider(height: 1, thickness: 1),
          Padding(padding: const EdgeInsets.all(12), child: footer),
        ],
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.selected,
    this.onTap,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
    child: PrismTile(
      leading: Icon(icon, color: Mimo.of(context).muted),
      title: Text(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Mimo.of(context).muted, fontSize: 12),
            ),
      trailing: selected
          ? Icon(
              Icons.check_circle_rounded,
              color: Theme.of(context).colorScheme.primary,
            )
          : const SizedBox(width: 24),
      onTap: selected ? null : onTap,
    ),
  );
}
