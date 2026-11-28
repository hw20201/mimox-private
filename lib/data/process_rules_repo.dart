import 'package:drift/drift.dart';

import '../domain/tun_plan.dart';
import 'db.dart';

/// Per-program rules (proxifier_rules, SPEC §6.5.5 / §6.5.7).
class ProcessRulesRepo {
  ProcessRulesRepo(this.db);
  final AppDb db;

  Future<List<ProxifierRule>> all() =>
      (db.select(db.proxifierRules)..orderBy([(r) => OrderingTerm.asc(r.sortOrder), (r) => OrderingTerm.asc(r.id)])).get();

  Future<List<ProcessRule>> forTun() async => [
        for (final r in await all())
          ProcessRule(
            id: r.id,
            matchKind: r.matchKind,
            pattern: r.pattern,
            action: r.action,
            targetProfileId: r.targetProfileId,
            targetGroup: r.targetGroup,
            enabled: r.enabled,
            children: r.children,
          ),
      ];

  Future<int> add({
    required String name,
    required String matchKind,
    required String pattern,
    required String action,
    int? targetProfileId,
    String? targetGroup,
    bool children = false,
  }) async {
    final last = await (db.select(db.proxifierRules)
          ..orderBy([(r) => OrderingTerm.desc(r.sortOrder)])
          ..limit(1))
        .getSingleOrNull();
    return db.into(db.proxifierRules).insert(ProxifierRulesCompanion.insert(
          name: Value(name),
          matchKind: matchKind,
          pattern: pattern,
          action: action,
          targetProfileId: Value(targetProfileId),
          targetGroup: Value(targetGroup),
          children: Value(children),
          sortOrder: Value((last?.sortOrder ?? 0) + 1),
        ));
  }

  Future<void> update(int id, {String? matchKind, String? pattern, String? action, int? targetProfileId, String? targetGroup, bool? enabled, bool? children}) =>
      (db.update(db.proxifierRules)..where((r) => r.id.equals(id))).write(ProxifierRulesCompanion(
        matchKind: matchKind == null ? const Value.absent() : Value(matchKind),
        pattern: pattern == null ? const Value.absent() : Value(pattern),
        action: action == null ? const Value.absent() : Value(action),
        targetProfileId: action == null ? const Value.absent() : Value(targetProfileId),
        targetGroup: action == null ? const Value.absent() : Value(targetGroup),
        enabled: enabled == null ? const Value.absent() : Value(enabled),
        children: children == null ? const Value.absent() : Value(children),
      ));

  Future<void> delete(int id) => (db.delete(db.proxifierRules)..where((r) => r.id.equals(id))).go();

  Future<void> reorder(List<int> ids) => db.transaction(() async {
        for (final (i, id) in ids.indexed) {
          await (db.update(db.proxifierRules)..where((r) => r.id.equals(id))).write(ProxifierRulesCompanion(sortOrder: Value(i)));
        }
      });
}
