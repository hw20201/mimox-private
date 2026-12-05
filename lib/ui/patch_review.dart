import 'dart:convert';

import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../data/db.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'prism_tiles.dart';
import 'theme.dart';

/// Upstream spec of every node the user edited in a profile, before an update.
Future<Map<int, Map<String, Object?>>> patchSnapshot(
  AppState s,
  int profileId,
) async {
  final rows =
      await (s.db.select(s.db.nodes)..where(
            (n) => n.ownerProfile.equals(profileId) & n.userPatch.isNotNull(),
          ))
          .get();
  return {
    for (final n in rows)
      if (n.mihomoSpec != null)
        n.id: Map<String, Object?>.from(jsonDecode(n.mihomoSpec!) as Map),
  };
}

class _Edited {
  _Edited(this.node, this.patch, this.conflicts);
  final Node node;
  final Map<String, Object?> patch;

  /// Patched keys the subscription also changed: key → (new upstream, mine).
  final Map<String, (Object?, Object?)> conflicts;
}

/// docs/M3.2.md R8: after a manual update, asks whether to keep the user's
/// edits on nodes of this subscription (identity matching already carried
/// them over). Policy "keep" / "discard" in settings skips the question.
Future<void> resolvePatchedNodes(
  BuildContext context,
  AppState s,
  int profileId,
  Map<int, Map<String, Object?>> before,
) async {
  final rows =
      await (s.db.select(s.db.nodes)..where(
            (n) => n.ownerProfile.equals(profileId) & n.userPatch.isNotNull(),
          ))
          .get();
  if (rows.isEmpty) return;
  final edited = <_Edited>[];
  for (final n in rows) {
    final patch = Map<String, Object?>.from(jsonDecode(n.userPatch!) as Map);
    final now = n.mihomoSpec == null
        ? const <String, Object?>{}
        : Map<String, Object?>.from(jsonDecode(n.mihomoSpec!) as Map);
    final old = before[n.id];
    final conflicts = <String, (Object?, Object?)>{};
    if (old != null) {
      for (final k in patch.keys) {
        if (jsonEncode(old[k]) != jsonEncode(now[k])) {
          conflicts[k] = (now[k], patch[k]);
        }
      }
    }
    edited.add(_Edited(n, patch, conflicts));
  }
  final policy = s.settings.patchPolicy;
  if (policy == 'keep') return;
  if (policy == 'discard') {
    await s.change(() async {
      for (final e in edited) {
        await s.repo.clearPatch(e.node.id);
      }
    });
    return;
  }
  if (!context.mounted) return;
  final keep = {for (final e in edited) e.node.id};
  final ok = await prism.showFloatingDialog<bool>(
    context: context,
    child: StatefulBuilder(
      builder: (c, set) {
        final m = Mimo.of(c);
        final nConflicts = edited.where((e) => e.conflicts.isNotEmpty).length;
        return prism.AlertDialog(
          title: tr('保留你对节点的修改？'),
          actions: [
            prism.TextButton(
              onPressed: () => set(keep.clear),
              child: Text(tr('全部用订阅的新值')),
            ),
            prism.FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(tr('确定')),
            ),
          ],
          child: SizedBox(
            width: 460,
            child: ListView(
              shrinkWrap: true,
              children: [
                Text(
                  nConflicts == 0
                      ? tr('这次更新后，{0} 个节点仍带着你的修改。勾选的保留，不勾选的改用订阅的值。', [
                          edited.length,
                        ])
                      : tr(
                          '{0} 个节点带着你的修改，其中 {1} 个订阅也改了同一项（标为冲突）。勾选的保留你的值，不勾选的改用订阅的新值。',
                          [edited.length, nConflicts],
                        ),
                  style: TextStyle(color: m.muted, fontSize: 13),
                ),
                const SizedBox(height: 8),
                for (final e in edited)
                  PrismTile(
                    trailing: prism.Checkbox(
                      value: keep.contains(e.node.id),
                      onChanged: (v) => set(
                        () => v! ? keep.add(e.node.id) : keep.remove(e.node.id),
                      ),
                    ),
                    title: Row(
                      children: [
                        Flexible(
                          child: Text(
                            e.node.remark ?? e.node.upstreamName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (e.conflicts.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Tag(tr('冲突'), color: m.fair),
                        ],
                      ],
                    ),
                    subtitle: Text(
                      e.conflicts.isEmpty
                          ? tr('你改了：{0}', [e.patch.keys.join(', ')])
                          : [
                              for (final c in e.conflicts.entries)
                                tr('{0}：订阅 {1} / 你的 {2}', [
                                  c.key,
                                  _short(c.value.$1),
                                  _short(c.value.$2),
                                ]),
                            ].join('\n'),
                      style: const TextStyle(fontSize: 12),
                    ),
                    onTap: () => set(
                      () => keep.contains(e.node.id)
                          ? keep.remove(e.node.id)
                          : keep.add(e.node.id),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
  if (ok != true) return;
  final drop = [
    for (final e in edited)
      if (!keep.contains(e.node.id)) e.node.id,
  ];
  if (drop.isEmpty) return;
  await s.change(() async {
    for (final id in drop) {
      await s.repo.clearPatch(id);
    }
  });
}

String _short(Object? v) {
  final t = v is String ? v : jsonEncode(v);
  return t.length > 28 ? '${t.substring(0, 27)}…' : t;
}
