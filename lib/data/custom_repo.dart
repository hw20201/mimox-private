import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';

import '../domain/member_ref.dart';
import '../domain/overrides.dart';
import 'db.dart';
import 'profile_repo.dart';
import 'subscription_fetcher.dart';
import '../l10n/l10n.dart';

/// M3 deep customisation (SPEC §2.5, §2.6, F-PRO-9): overrides, user rules,
/// local YAML profiles, cross-subscription composition.
extension CustomRepo on ProfileRepo {
  // ================================================================ overrides (F-OVR-1…4)

  Future<List<Override>> allOverrides() => (db.select(db.overrides)
        ..orderBy([(o) => OrderingTerm.asc(o.priority), (o) => OrderingTerm.asc(o.id)]))
      .get();

  /// Enabled overrides that apply to [profileId]: global ones and its own.
  Future<List<OverrideItem>> overridesFor(int profileId) async {
    final rows = await (db.select(db.overrides)
          ..where((o) => o.enabled.equals(true) & (o.scope.equals('global') | o.profileId.equals(profileId)))
          ..orderBy([(o) => OrderingTerm.asc(o.priority), (o) => OrderingTerm.asc(o.id)]))
        .get();
    return [
      for (final o in rows)
        OverrideItem(id: o.id, name: o.name, kind: OverrideKind.byId(o.kind), content: o.content, priority: o.priority),
    ];
  }

  Future<int> saveOverride({
    int? id,
    required String name,
    required OverrideKind kind,
    required String content,
    int? profileId,
    bool enabled = true,
  }) =>
      db.transaction(() async {
        final scope = profileId == null ? 'global' : 'profile';
        final int outId;
        if (id != null) {
          await (db.update(db.overrides)..where((o) => o.id.equals(id))).write(OverridesCompanion(
            name: Value(name),
            kind: Value(kind.id),
            content: Value(content),
            scope: Value(scope),
            profileId: Value(profileId),
            enabled: Value(enabled),
          ));
          outId = id;
        } else {
          final last = await (db.select(db.overrides)
                ..orderBy([(o) => OrderingTerm.desc(o.priority)])
                ..limit(1))
              .getSingleOrNull();
          outId = await db.into(db.overrides).insert(OverridesCompanion.insert(
                name: name,
                scope: scope,
                profileId: Value(profileId),
                kind: kind.id,
                content: content,
                enabled: Value(enabled),
                priority: Value((last?.priority ?? 0) + 1),
              ));
        }
        await bumpCatalogRevision();
        return outId;
      });

  Future<void> setOverrideEnabled(int id, bool on) => db.transaction(() async {
        await (db.update(db.overrides)..where((o) => o.id.equals(id))).write(OverridesCompanion(enabled: Value(on)));
        await bumpCatalogRevision();
      });

  Future<void> deleteOverride(int id) => db.transaction(() async {
        final deleted = await (db.delete(db.overrides)..where((o) => o.id.equals(id))).go();
        if (deleted > 0) await bumpCatalogRevision();
      });

  /// Persists a new order (index = priority).
  Future<void> reorderOverrides(List<int> ids) => db.transaction(() async {
        for (final (i, id) in ids.indexed) {
          await (db.update(db.overrides)..where((o) => o.id.equals(id))).write(OverridesCompanion(priority: Value(i)));
        }
        if (ids.isNotEmpty) await bumpCatalogRevision();
      });

  // ================================================================ user rules (F-RUL-3/4)

  /// The profile's own rules plus global ones (profile_id NULL).
  Future<List<Rule>> userRules(int profileId) => (db.select(db.rules)
        ..where((r) => (r.profileId.equals(profileId) | r.profileId.isNull()) & r.source.equals('user'))
        ..orderBy([(r) => OrderingTerm.asc(r.sortOrder), (r) => OrderingTerm.asc(r.id)]))
      .get();

  /// New rules go before the terminal rule by default (position 'append').
  Future<int> addUserRule(int? profileId, String raw, {String position = 'append'}) => db.transaction(() async {
        final last = await (db.select(db.rules)
              ..where((r) => r.source.equals('user'))
              ..orderBy([(r) => OrderingTerm.desc(r.sortOrder)])
              ..limit(1))
            .getSingleOrNull();
        final id = await db.into(db.rules).insert(RulesCompanion.insert(
              profileId: Value(profileId),
              source: 'user',
              position: position,
              sortOrder: (last?.sortOrder ?? 0) + 1,
              raw: raw.trim(),
            ));
        await bumpCatalogRevision();
        return id;
      });

  Future<void> updateUserRule(int id, {String? raw, String? position, bool? enabled}) => db.transaction(() async {
        await (db.update(db.rules)..where((r) => r.id.equals(id) & r.source.equals('user'))).write(RulesCompanion(
          raw: raw == null ? const Value.absent() : Value(raw.trim()),
          position: position == null ? const Value.absent() : Value(position),
          enabled: enabled == null ? const Value.absent() : Value(enabled),
        ));
        await bumpCatalogRevision();
      });

  Future<void> deleteUserRule(int id) => db.transaction(() async {
        final deleted = await (db.delete(db.rules)..where((r) => r.id.equals(id) & r.source.equals('user'))).go();
        if (deleted > 0) await bumpCatalogRevision();
      });

  Future<void> reorderUserRules(List<int> ids) => db.transaction(() async {
        for (final (i, id) in ids.indexed) {
          await (db.update(db.rules)..where((r) => r.id.equals(id))).write(RulesCompanion(sortOrder: Value(i)));
        }
        if (ids.isNotEmpty) await bumpCatalogRevision();
      });

  // ================================================================ local YAML (F-OVR-6, F-IMP-5)

  Future<int> createLocalProfile(String name, String yaml) async {
    final id = await db.into(db.profiles).insert(ProfilesCompanion.insert(kind: 'local_yaml', name: name));
    try {
      await applySubscriptionContent(id, FetchResult(body: yaml));
    } catch (_) {
      await (db.delete(db.profiles)..where((p) => p.id.equals(id))).go();
      rethrow;
    }
    return id;
  }

  /// The source text of a profile (subscription or local), if cached.
  Future<String?> rawText(int profileId) async {
    final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingle();
    if (p.rawRelPath == null) return null;
    final f = File('${dataDir.path}/${p.rawRelPath}');
    return await f.exists() ? f.readAsString() : null;
  }

  /// Saves an edited local profile through the same update path, so node
  /// identity, user data and the core check all apply (SPEC §3.5).
  Future<UpdateReport> saveLocalYaml(int profileId, String yaml) async {
    final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingle();
    if (p.kind != 'local_yaml') throw StateError(tr('只有本地配置可以直接编辑原文'));
    return applySubscriptionContent(profileId, FetchResult(body: yaml));
  }

  // ================================================================ composition (F-PRO-9)

  /// Group additions of [profileId] with the node rows they point at.
  Future<List<(GroupAddition, Node?)>> additionsOf(int profileId) async {
    final rows = await (db.select(db.groupAdditions)..where((a) => a.profileId.equals(profileId))).get();
    final out = <(GroupAddition, Node?)>[];
    for (final a in rows) {
      final m = MemberRef.fromJson(Map<String, Object?>.from(jsonDecode(a.member) as Map));
      out.add((a, m is NodeRef ? await node(m.nodeId) : null));
    }
    return out;
  }

  Future<void> removeAddition(int id) => db.transaction(() async {
        final deleted = await (db.delete(db.groupAdditions)..where((a) => a.id.equals(id))).go();
        if (deleted > 0) await bumpCatalogRevision();
      });

  /// Re-anchors an orphaned addition to another group.
  Future<void> moveAddition(int id, String groupName) => db.transaction(() async {
        await (db.update(db.groupAdditions)..where((a) => a.id.equals(id)))
            .write(GroupAdditionsCompanion(groupName: Value(groupName), orphaned: const Value(false)));
        await bumpCatalogRevision();
      });

  /// Every runnable node outside [profileId], grouped by owner, for the picker.
  Future<List<(Profile, List<Node>)>> nodesOutside(int profileId) async {
    final profiles = await (db.select(db.profiles)
          ..where((p) => p.id.equals(profileId).not())
          ..orderBy([(p) => OrderingTerm.asc(p.sortOrder), (p) => OrderingTerm.asc(p.id)]))
        .get();
    return [
      for (final p in profiles)
        (p, [for (final n in await nodesOf(p.id)) if ((n.mihomoSpec != null || n.xrayOutbound != null) && !n.stale) n]),
    ];
  }
}
