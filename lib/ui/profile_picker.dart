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
import 'prism_tiles.dart';
import 'profiles_page.dart';
import 'theme.dart';

/// The home page's 节点库 chip: a card to switch what is in use — the whole
/// node library, one own node, or a subscription — without leaving the
/// page. Managing profiles is one tap further (配置).
Future<void> showProfilePicker(BuildContext from) => showCardPanel<void>(
      from,
      width: 480,
      builder: (_) => const _ProfilePicker(),
    );

class _ProfilePicker extends ConsumerStatefulWidget {
  const _ProfilePicker();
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

  Future<void> _use(Future<void> Function() f) async {
    Navigator.pop(context);
    await f();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    if (_rev != s.dataRevision || _data == null) {
      _rev = s.dataRevision;
      _data = _load(s);
    }
    final m = Mimo.of(context);
    final lib = s.profiles.where((p) => p.kind == 'library').firstOrNull;
    final subs = s.profiles.where((p) => p.kind != 'library').toList();
    final active = s.active;
    Widget head(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
          child: Text(t, style: TextStyle(color: m.muted, fontSize: 12.5, fontWeight: FontWeight.w700)),
        );
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 10, 4),
        child: Row(children: [
          Expanded(child: Text(tr('切换配置'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          prism.IconButton(tooltip: tr('关闭'), icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
        ]),
      ),
      Flexible(
        child: FutureBuilder(
          future: _data,
          builder: (context, snap) {
            final d = snap.data;
            return ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 8), children: [
              if (lib != null) ...[
                head(tr('节点库')),
                _Choice(
                  icon: Icons.inventory_2_rounded,
                  title: tr('整个节点库'),
                  subtitle: d == null ? null : tr('{0} 个节点，规则自由选择', [d.$2]),
                  selected: active?.id == lib.id && active?.soloNode == null,
                  onTap: s.busy ? null : () => _use(() => s.setActive(lib.id)),
                ),
                for (final n in d?.$1 ?? const <Node>[])
                  _Choice(
                    icon: Icons.dns_rounded,
                    title: n.remark ?? n.upstreamName,
                    subtitle: tr('只用这一个节点 · {0}', [n.type]),
                    selected: active?.id == lib.id && active?.soloNode == n.id,
                    onTap: s.busy ? null : () => _use(() => s.activateNode(n.id)),
                  ),
              ],
              head(tr('订阅')),
              if (subs.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Text(tr('还没有订阅'), style: TextStyle(color: m.muted)),
                ),
              for (final p in subs)
                _Choice(
                  icon: p.kind == 'local_yaml' ? Icons.description_rounded : Icons.cloud_rounded,
                  title: p.name,
                  subtitle: d == null ? null : tr('{0} 个节点', [d.$3[p.id] ?? 0]),
                  selected: p.isActive,
                  onTap: s.busy ? null : () => _use(() => s.setActive(p.id)),
                ),
            ]);
          },
        ),
      ),
      const prism.Divider(height: 1, thickness: 1),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 16, 12),
        child: Row(children: [
          prism.TextButton(
            onPressed: () {
              Navigator.pop(context);
              push(context, const ProfilesPageRoute());
            },
            child: Text(tr('管理配置')),
          ),
          const Spacer(),
          prism.FilledButton.icon(
            onPressed: () {
              Navigator.pop(context);
              push(context, const ImportPage());
            },
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text(tr('导入')),
          ),
        ]),
      ),
    ]);
  }
}

/// One row; the chosen one carries the accent outline and a check.
class _Choice extends StatelessWidget {
  const _Choice({required this.icon, required this.title, this.subtitle, required this.selected, this.onTap});
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        decoration: BoxDecoration(
          gradient: selected ? m.accentSoft : null,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? cs.primary.withValues(alpha: 0.5) : Colors.transparent),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: PrismTile(
            leading: Icon(icon, color: selected ? cs.primary : m.muted),
            title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: subtitle == null
                ? null
                : Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: m.muted, fontSize: 12)),
            trailing: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: selected
                  ? Icon(Icons.check_circle_rounded, key: const ValueKey(1), color: cs.primary)
                  : const SizedBox(key: ValueKey(0), width: 24),
            ),
            onTap: selected ? null : onTap,
          ),
        ),
      ),
    );
  }
}
