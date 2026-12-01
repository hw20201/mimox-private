import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';

import '../domain/borrow.dart';
import '../domain/clash_profile.dart';
import '../domain/generator.dart' as gen;
import '../domain/import_analyzer.dart';
import '../domain/member_ref.dart';
import '../domain/merge_patch.dart';
import '../domain/node_identity.dart';
import '../domain/rule_template.dart';
import '../domain/share_link.dart';
import '../domain/xray.dart';
import 'db.dart';
import 'subscription_fetcher.dart';
import '../domain/subscription_headers.dart' show subscriptionNameFromUrl;
import '../l10n/l10n.dart';

/// Outcome of a subscription update, for the update report (SPEC §3.5).
class UpdateReport {
  int matched = 0;
  int inserted = 0;
  int deleted = 0;
  int stale = 0;
  int needsReview = 0;
  int duplicates = 0;
  final warnings = <String>[];

  /// Profiles borrowing this subscription's rules whose group set changed (SPEC §3.8.2).
  final borrowerChanges = <String>[];
  @override
  String toString() =>
      tr('匹配 {0} · 新增 {1} · 删除 {2} · 已移除保留 {3} · 待确认 {4} · 重复 {5}', [matched, inserted, deleted, stale, needsReview, duplicates]);
}

/// Thrown when an update or import would leave the profile unusable; the
/// transaction is rolled back and the old data stays (SPEC §3.5 last line).
class ProfileRejected implements Exception {
  ProfileRejected(this.issues);
  final List<String> issues;
  @override
  String toString() => issues.join('\n');
}

/// Thrown when an in-flight subscription refresh was invalidated by a backup
/// restore or profile deletion/URL change before its result could be written.
class StaleRefreshException implements Exception {
  const StaleRefreshException();
  @override
  String toString() => 'stale subscription refresh';
}

/// Validates a candidate config with the real core (`mihomo -t`), returning
/// an error message or null. Optional so pure-Dart tests can skip it.
typedef CoreValidator = Future<String?> Function(String yaml);

class ProfileRepo {
  ProfileRepo(this.db, this.dataDir, {this.validator});

  final AppDb db;
  final Directory dataDir;
  final CoreValidator? validator;

  int _generation = 0;
  int _rawSeq = 0;
  final _pinnedRawFiles = <String, int>{};
  final _deferredRawDeletes = <String>{};

  /// Monotonic counter bumped whenever a backup restore replaces the database.
  int get generation => _generation;

  /// Invalidates any in-flight subscription refreshes so stale responses
  /// cannot overwrite newly restored profiles.
  void invalidateInFlight() => _generation++;

  /// Reads the durable catalog epoch & edit revision from `catalog_meta` (M5 / DATA-01).
  Future<CatalogMetaRow> catalogMeta() => db.ensureCatalogMeta();

  /// Increments `catalog_meta.catalog_revision` (called inside mutating write transactions).
  Future<int> bumpCatalogRevision() async {
    final cur = await db.ensureCatalogMeta();
    final next = cur.catalogRevision + 1;
    await (db.update(db.catalogMeta)..where((m) => m.id.equals(1)))
        .write(CatalogMetaCompanion(catalogRevision: Value(next)));
    return next;
  }

  /// Advances `catalog_meta.catalog_epoch` (e.g. during backup restore) so any
  /// refresh or plan created under an earlier epoch cannot commit (DATA-01 / DATA-07).
  Future<void> advanceCatalogEpoch(String newEpoch) async {
    final cur = await db.ensureCatalogMeta();
    await (db.update(db.catalogMeta)..where((m) => m.id.equals(1))).write(
      CatalogMetaCompanion(
        catalogEpoch: Value(newEpoch),
        catalogRevision: Value(cur.catalogRevision + 1),
      ),
    );
    invalidateInFlight();
  }

  /// Pins raw relative paths during a consistent backup export so concurrent
  /// subscription refreshes do not delete files still being archived (DATA-07).
  void pinRawFiles(Iterable<String> relPaths) {
    for (final p in relPaths) {
      _pinnedRawFiles[p] = (_pinnedRawFiles[p] ?? 0) + 1;
    }
  }

  /// Releases raw file pins and garbage-collects any superseded raw files whose
  /// deletion was deferred while pinned.
  Future<void> unpinRawFiles(Iterable<String> relPaths) async {
    final toDelete = <String>[];
    for (final p in relPaths) {
      final left = (_pinnedRawFiles[p] ?? 0) - 1;
      if (left <= 0) {
        _pinnedRawFiles.remove(p);
        if (_deferredRawDeletes.remove(p)) toDelete.add(p);
      } else {
        _pinnedRawFiles[p] = left;
      }
    }
    for (final rel in toDelete) {
      try {
        final f = File('${dataDir.path}/$rel');
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  /// Atomically allocates the next per-source `refresh_seq` and captures the
  /// profile URL, user-agent, and current catalog epoch/revision (M5 / DATA-01).
  Future<({int refreshSeq, String catalogEpoch, int catalogRevision, String url, String userAgent, bool useProxyUpdate})>
      allocateRefreshSeq(int profileId) async {
    return db.transaction(() async {
      final meta = await db.ensureCatalogMeta();
      final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingle();
      if (p.kind != 'subscription' || p.url == null || p.url!.isEmpty) {
        throw StateError('profile $profileId is not a subscription with a URL');
      }
      final nextSeq = p.refreshSeq + 1;
      await (db.update(db.profiles)..where((x) => x.id.equals(profileId)))
          .write(ProfilesCompanion(refreshSeq: Value(nextSeq)));
      return (
        refreshSeq: nextSeq,
        catalogEpoch: meta.catalogEpoch,
        catalogRevision: meta.catalogRevision,
        url: p.url!,
        userAgent: p.userAgent ?? uaClashMeta,
        useProxyUpdate: p.useProxyUpdate,
      );
    });
  }

  // ================================================================ library

  /// The node library (SPEC §3.4): one per install.
  Future<int> libraryId() async {
    final row = await (db.select(db.profiles)..where((p) => p.kind.equals('library'))).getSingleOrNull();
    if (row != null) return row.id;
    return db.into(db.profiles).insert(ProfilesCompanion.insert(
          kind: 'library',
          name: '节点库',
          ruleSource: const Value('template:bypass_cn'),
          sortOrder: const Value(-1),
        ));
  }

  /// Saves nodes as own nodes (自建节点). A node identical to one already
  /// there (same full fingerprint) is not duplicated; its existing id is
  /// returned. With [pick], new nodes also join the node library.
  Future<List<int>> addToLibrary(List<ProxyMap> nodes, {List<String?>? sourceRaw, List<XrayOutbound?>? xray, bool pick = true}) =>
      addNodesToLibrary([
        for (final (i, p) in nodes.indexed) NodeInput(p, xray: xray?[i], raw: sourceRaw?[i]),
      ], pick: pick);

  /// [addToLibrary] for nodes that may carry an Xray outbound or be Xray-only.
  Future<List<int>> addNodesToLibrary(List<NodeInput> nodes, {bool pick = true}) async {
    final lib = await libraryId();
    return db.transaction(() async {
      final ids = <int>[];
      for (final n in nodes) {
        final fp = n.fingerprint;
        final existing = await (db.select(db.nodes)
              ..where((n) => n.ownerProfile.equals(lib) & n.fpFull.equals(fp.full)))
            .getSingleOrNull();
        if (existing != null) {
          ids.add(existing.id);
          continue;
        }
        final id = await db.into(db.nodes).insert(_nodeCompanion(lib, 'user', n));
        ids.add(id);
        // M3.4: a new own node joins the library (it can be taken out later),
        // unless the user chose 仅导入.
        if (pick) {
          await db.into(db.libraryPicks).insert(
              LibraryPicksCompanion.insert(nodeId: Value(id), sortOrder: Value(await _nextPickOrder())),
              mode: InsertMode.insertOrIgnore);
        }
      }
      await bumpCatalogRevision();
      return ids;
    });
  }

  NodesCompanion _nodeCompanion(int owner, String source, NodeInput n) {
    final p = n.spec;
    final fp = n.fingerprint;
    return NodesCompanion.insert(
      ownerProfile: owner,
      source: source,
      type: p['type'] as String,
      upstreamName: (p['name'] as String?) ?? '',
      fpFull: fp.full,
      fpCore: fp.core,
      mihomoSpec: Value(n.xrayOnly ? null : jsonEncode(p)),
      xrayOutbound: Value(n.xray == null ? null : jsonEncode(n.xray)),
      sourceRaw: Value(n.raw),
      caps: Value(n.caps),
      engine: Value(n.engine),
    );
  }

  /// "Add to the current group" (SPEC §3.4).
  Future<void> addToGroup(int profileId, String groupName, int nodeId, {bool head = false}) => db.transaction(() async {
        final member = jsonEncode(NodeRef(nodeId).toJson());
        final exists = await (db.select(db.groupAdditions)
              ..where((a) => a.profileId.equals(profileId) & a.groupName.equals(groupName) & a.member.equals(member)))
            .getSingleOrNull();
        if (exists != null) return;
        await db.into(db.groupAdditions).insert(GroupAdditionsCompanion.insert(
              profileId: profileId,
              groupName: groupName,
              member: member,
              position: Value(head ? 'head' : 'tail'),
            ));
        await bumpCatalogRevision();
      });

  // ================================================================ subscriptions

  Future<int> createSubscription({required String url, String? name, String userAgent = uaClashMeta}) {
    return db.into(db.profiles).insert(ProfilesCompanion.insert(
          kind: 'subscription',
          name: name ?? subscriptionNameFromUrl(url),
          url: Value(url),
          userAgent: Value(userAgent),
        ));
  }

  /// Downloads and applies a subscription. On any failure the old data is
  /// kept and the (redacted) error is stored in `last_error`.
  ///
  /// Uses per-source `refresh_seq` and durable `catalog_epoch` fencing (DATA-01):
  /// if a newer refresh is started, the URL changes, or a restore advances the
  /// epoch while this download is in flight, this refresh throws
  /// [StaleRefreshException] without overwriting newer data.
  Future<UpdateReport> refreshSubscription(int profileId, {String? viaProxy}) async {
    final gen = _generation;
    final ticket = await allocateRefreshSeq(profileId);
    final expectedUrl = ticket.url;
    try {
      final res = await fetchSubscription(
        Uri.parse(expectedUrl),
        userAgent: ticket.userAgent,
        viaProxy: ticket.useProxyUpdate ? viaProxy : null,
      );
      if (_generation != gen) throw const StaleRefreshException();
      final report = await applySubscriptionContent(
        profileId,
        res,
        expectedGeneration: gen,
        expectedUrl: expectedUrl,
        expectedEpoch: ticket.catalogEpoch,
        expectedRefreshSeq: ticket.refreshSeq,
      );
      if (_generation != gen) throw const StaleRefreshException();
      report.borrowerChanges.addAll(await syncBorrowers(profileId));
      return report;
    } on StaleRefreshException {
      rethrow;
    } catch (e) {
      if (_generation != gen) throw const StaleRefreshException();
      final meta = await db.ensureCatalogMeta();
      if (meta.catalogEpoch != ticket.catalogEpoch) throw const StaleRefreshException();
      final cur = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingleOrNull();
      if (cur == null ||
          cur.kind != 'subscription' ||
          cur.url != expectedUrl ||
          cur.refreshSeq != ticket.refreshSeq) {
        throw const StaleRefreshException();
      }
      final msg = e is FetchException || e is ProfileRejected ? '$e' : redact('$e');
      await (db.update(db.profiles)..where((x) => x.id.equals(profileId)))
          .write(ProfilesCompanion(lastError: Value(msg)));
      rethrow;
    }
  }

  /// Applies downloaded content (SPEC §5.3 + §3.5 + M5 DATA-01 conditional commit).
  Future<UpdateReport> applySubscriptionContent(
    int profileId,
    FetchResult res, {
    int? expectedGeneration,
    String? expectedUrl,
    String? expectedEpoch,
    int? expectedRefreshSeq,
    int? expectedCatalogRevision,
  }) async {
    final items = analyzeImport(res.body);
    ClashProfile? clash;
    String sourceFormat = 'base64_links';
    final linkNodes = <ProxyMap>[];
    final linkXray = <XrayOutbound?>[];
    final linkXrayOnly = <bool>[];
    final report = UpdateReport();
    for (final it in items) {
      switch (it.kind) {
        case ImportKind.clashYaml:
          clash = it.profile;
          sourceFormat = 'clash_yaml';
        case ImportKind.singboxJson:
          sourceFormat = 'singbox_json';
          final sb = it.singboxJson!;
          for (var i = 0; i < sb.nodes.length; i++) {
            linkNodes.add(sb.nodes[i]);
            linkXray.add(sb.xrays[i]);
            linkXrayOnly.add(false);
          }
          report.warnings.addAll(sb.warnings);
        case ImportKind.xrayJson:
          sourceFormat = 'xray_json';
          final x = it.xrayJson!;
          for (final n in x.nodes) {
            linkNodes.add(n.mihomo ?? xraySummary(n.outbound, name: n.name));
            linkXray.add(n.outbound);
            linkXrayOnly.add(n.mihomo == null);
          }
        case ImportKind.node:
          linkNodes.add(it.node!);
          linkXray.add(it.xray);
          linkXrayOnly.add(it.xrayOnly);
        case ImportKind.invalid:
        case ImportKind.unsupported:
          report.warnings.add(tr('第 {0} 行：{1}', [it.line, it.error]));
        default:
          break;
      }
    }
    if (clash == null && linkNodes.isEmpty) {
      throw ProfileRejected([items.isNotEmpty && items.first.kind == ImportKind.invalid ? items.first.error! : tr('订阅内容里没有可用的节点')]);
    }
    report.warnings.addAll(clash?.warnings ?? const []);
    final incoming = clash?.proxies ?? linkNodes;
    // Xray outbounds come with share links / sing-box / Xray JSON (SPEC §3.10).
    final incomingXray = clash == null ? linkXray : List<XrayOutbound?>.filled(incoming.length, null);
    final incomingXrayOnly = clash == null ? linkXrayOnly : List<bool>.filled(incoming.length, false);
    final ClashProfile? cp = clash; // final, so it stays promoted inside the closure

    // Stage an immutable raw copy before committing the DB so nodes and raw
    // text never come from different updates (and a failed DB commit leaves
    // the previous raw file untouched).
    final rawRel = 'raw/$profileId-${DateTime.now().millisecondsSinceEpoch}-${_rawSeq++}.txt';
    final rawFile = File('${dataDir.path}/$rawRel');
    await rawFile.parent.create(recursive: true);
    final tmpRaw = File('${rawFile.path}.tmp');
    await tmpRaw.writeAsString(res.body, flush: true);
    await tmpRaw.rename(rawFile.path);

    String? prevRawRel;
    try {
      // M5 / DATA-01: preflight & slow core validation run OUTSIDE the SQLite
      // write transaction against a single read snapshot, capturing catalogRevision
      // so concurrent user edits during validation cannot be clobbered on commit.
      final snap = await db.transaction(() async {
        if (expectedGeneration != null && _generation != expectedGeneration) {
          throw const StaleRefreshException();
        }
        final meta = await db.ensureCatalogMeta();
        if (expectedEpoch != null && meta.catalogEpoch != expectedEpoch) {
          throw const StaleRefreshException();
        }
        if (expectedCatalogRevision != null && meta.catalogRevision != expectedCatalogRevision) {
          throw const StaleRefreshException();
        }
        final p0 = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingleOrNull();
        if (p0 == null ||
            (expectedUrl != null && (p0.kind != 'subscription' || p0.url != expectedUrl)) ||
            (expectedRefreshSeq != null && p0.refreshSeq != expectedRefreshSeq)) {
          throw const StaleRefreshException();
        }
        final oldRows = await (db.select(db.nodes)
              ..where((n) => n.ownerProfile.equals(profileId) & n.source.equals('subscription')))
            .get();
        final referenced = await _referencedNodeIds();
        final userRules = await (db.select(db.rules)
              ..where((r) => (r.profileId.equals(profileId) | r.profileId.isNull()) & r.source.equals('user') & r.enabled.equals(true))
              ..orderBy([(r) => OrderingTerm.asc(r.sortOrder)]))
            .get();
        final additionRows = await (db.select(db.groupAdditions)..where((a) => a.profileId.equals(profileId))).get();
        final extraNodeIds = <int>[];
        for (final a in additionRows) {
          final m = MemberRef.fromJson(Map<String, Object?>.from(jsonDecode(a.member) as Map));
          if (m is NodeRef) extraNodeIds.add(m.nodeId);
        }
        final extraNodes = extraNodeIds.isEmpty
            ? const <Node>[]
            : await (db.select(db.nodes)..where((n) => n.id.isIn(extraNodeIds))).get();
        LenderSkeleton? borrowedSkel;
        Map<String, BorrowEntry>? borrowedMap;
        final effRuleSource = cp != null ? null : (p0.ruleSource ?? 'template:bypass_cn');
        if (effRuleSource != null && effRuleSource.startsWith('borrow:')) {
          final lid = int.tryParse(effRuleSource.substring(7));
          if (lid != null && await _lender(lid) != null) {
            borrowedSkel = await lenderSkeleton(lid);
            borrowedMap = syncMap(borrowedSkel, await borrowMap(profileId)).map;
          }
        }
        return (
          meta: meta,
          p0: p0,
          oldRows: oldRows,
          referenced: referenced,
          userRules: userRules,
          additionRows: additionRows,
          extraNodes: extraNodes,
          borrowedSkel: borrowedSkel,
          borrowedMap: borrowedMap,
        );
      });

      final v = validator;
      if (v != null) {
        // Pre-validate candidate YAML completely outside the DB write transaction!
        final prePlan = planUpdate([
          for (final o in snap.oldRows)
            StoredNode(
              id: o.id,
              type: o.type,
              upstreamName: o.upstreamName,
              upstreamId: o.upstreamId,
              fp: NodeFingerprint(o.fpCore, o.fpFull),
              hasUserData: o.userPatch != null || o.remark != null || o.favorite || snap.referenced.contains(o.id),
            ),
        ], incoming);
        final oldById = {for (final o in snap.oldRows) o.id: o};
        final candNodes = <gen.GenNode>[];
        final candIdByName = <String, int>{};
        var synthId = -1;
        for (final e in prePlan.matched.entries) {
          final p = incoming[e.key];
          final xo = incomingXrayOnly[e.key];
          final old = oldById[e.value.$1]!;
          final effSpec = xo
              ? xraySummary(incomingXray[e.key]!, name: p['name'] as String)
              : mergePatch(
                  p,
                  old.userPatch == null ? null : Map<String, Object?>.from(jsonDecode(old.userPatch!) as Map),
                );
          final eng = xo ? engineAutoXray : old.engine;
          final xOut = (eng == 'xray' ||
                  eng == engineAutoXray ||
                  xo ||
                  (eng == engineAuto && incomingXray[e.key] != null && xrayPreferred(incomingXray[e.key]!)))
              ? incomingXray[e.key]
              : null;
          candNodes.add(gen.GenNode(
            id: old.id,
            spec: effSpec,
            displayName: old.remark ?? (p['name'] as String),
            stale: false,
            xray: xOut,
          ));
          candIdByName[p['name'] as String] = old.id;
        }
        for (final i in prePlan.inserts) {
          final p = incoming[i];
          final xo = incomingXrayOnly[i];
          final id = synthId--;
          candNodes.add(gen.GenNode(
            id: id,
            spec: p,
            displayName: p['name'] as String,
            stale: false,
            xray: xo ? incomingXray[i] : null,
          ));
          candIdByName[p['name'] as String] = id;
        }
        for (final id in prePlan.stale) {
          final old = oldById[id]!;
          if (old.mihomoSpec != null || old.xrayOutbound != null) {
            candNodes.add(_genNode(old));
          }
        }
        final candIds = {for (final n in candNodes) n.id};
        for (final ex in snap.extraNodes) {
          if (!candIds.contains(ex.id) && (ex.mihomoSpec != null || ex.xrayOutbound != null)) {
            candNodes.add(_genNode(ex));
          }
        }
        final prepend = [for (final r in snap.userRules) if (r.position == 'prepend') r.raw];
        final append = [for (final r in snap.userRules) if (r.position == 'append') r.raw];
        final additions = [
          for (final a in snap.additionRows)
            gen.GroupAddition(
              id: a.id,
              groupName: a.groupName,
              member: MemberRef.fromJson(Map<String, Object?>.from(jsonDecode(a.member) as Map)),
              head: a.position == 'head',
            ),
        ];

        gen.GenInput candInput;
        if (cp != null) {
          MemberRef ref(String s) => candIdByName.containsKey(s)
              ? NodeRef(candIdByName[s]!)
              : (builtinOutbounds.contains(s) ? BuiltinRef(s) : GroupRef(s));
          candInput = gen.GenInput(
            baseExtra: cp.extra,
            nodes: candNodes,
            groups: [
              for (final g in cp.groups)
                gen.GenGroup(
                  name: g['name'] as String,
                  spec: {for (final e in g.entries) if (e.key != 'name' && e.key != 'proxies') e.key: e.value},
                  members: [for (final m in (g['proxies'] as List?) ?? const []) ref(m.toString())],
                ),
            ],
            rules: cp.rules,
            prependRules: prepend,
            appendRules: append,
            proxyProviders: cp.proxyProviders,
            ruleProviders: cp.ruleProviders,
            additions: additions,
          );
        } else if (snap.borrowedSkel != null && snap.borrowedMap != null) {
          final out = borrow(snap.borrowedSkel!, candNodes, snap.borrowedMap!);
          candInput = gen.GenInput(
            baseExtra: out.extra,
            nodes: candNodes,
            groups: out.groups,
            rules: out.rules,
            prependRules: prepend,
            appendRules: append,
            ruleProviders: out.ruleProviders,
            additions: additions,
          );
        } else {
          final t = parseRuleTemplate(snap.p0.ruleSource ?? 'template:bypass_cn');
          final tpl = buildTemplate(t, candNodes);
          candInput = gen.GenInput(
            nodes: candNodes,
            groups: tpl.groups,
            rules: tpl.rules,
            prependRules: prepend,
            appendRules: append,
            ruleProviders: tpl.ruleProviders,
            additions: additions,
          );
        }

        final preCandidate = gen.generateConfig(candInput);
        if (!preCandidate.ok) {
          throw ProfileRejected([for (final e in preCandidate.errors) '$e']);
        }
        final err = await v(preCandidate.yaml!);
        if (err != null) throw ProfileRejected([tr('内核校验失败：{0}', [err])]);
      }

      // Short atomic commit transaction: verify epoch, refreshSeq, URL, AND that
      // no concurrent user edit bumped catalogRevision while slow validation ran!
      await db.transaction(() async {
        if (expectedGeneration != null && _generation != expectedGeneration) {
          throw const StaleRefreshException();
        }
        final meta = await db.ensureCatalogMeta();
        if (expectedEpoch != null && meta.catalogEpoch != expectedEpoch) {
          throw const StaleRefreshException();
        }
        if (expectedCatalogRevision != null && meta.catalogRevision != expectedCatalogRevision) {
          throw const StaleRefreshException();
        }
        if (v != null && meta.catalogRevision != snap.meta.catalogRevision) {
          throw const StaleRefreshException();
        }
        final p0 = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingleOrNull();
        if (p0 == null ||
            (expectedUrl != null && (p0.kind != 'subscription' || p0.url != expectedUrl)) ||
            (expectedRefreshSeq != null && p0.refreshSeq != expectedRefreshSeq)) {
          throw const StaleRefreshException();
        }
        prevRawRel = p0.rawRelPath;
      // ---- nodes (SPEC §3.5)
      final oldRows = await (db.select(db.nodes)
            ..where((n) => n.ownerProfile.equals(profileId) & n.source.equals('subscription')))
          .get();
      final referenced = await _referencedNodeIds();
      final plan = planUpdate([
        for (final o in oldRows)
          StoredNode(
            id: o.id,
            type: o.type,
            upstreamName: o.upstreamName,
            upstreamId: o.upstreamId,
            fp: NodeFingerprint(o.fpCore, o.fpFull),
            hasUserData: o.userPatch != null || o.remark != null || o.favorite || referenced.contains(o.id),
          ),
      ], incoming);

      final idByName = <String, int>{};
      for (final e in plan.matched.entries) {
        final p = incoming[e.key];
        final fp = fingerprint(p);
        final id = e.value.$1;
        final xo = incomingXrayOnly[e.key];
        final ni = NodeInput(p, xray: incomingXray[e.key], xrayOnly: xo);
        await (db.update(db.nodes)..where((n) => n.id.equals(id))).write(NodesCompanion(
          type: Value(p['type'] as String),
          upstreamName: Value(p['name'] as String),
          fpFull: Value(fp.full),
          fpCore: Value(fp.core),
          mihomoSpec: Value(xo ? null : jsonEncode(p)),
          xrayOutbound: Value(incomingXray[e.key] == null ? null : jsonEncode(incomingXray[e.key])),
          caps: Value(ni.caps),
          engine: xo ? const Value(engineAutoXray) : const Value.absent(),
          stale: const Value(false),
          needsReview: const Value(false),
          sortOrder: Value(e.key),
        ));
        idByName[p['name'] as String] = id;
      }
      for (final i in plan.inserts) {
        final p = incoming[i];
        final xo = incomingXrayOnly[i];
        final id = await db.into(db.nodes).insert(
            _nodeCompanion(
              profileId,
              'subscription',
              NodeInput(p, xray: incomingXray[i], xrayOnly: xo, engine: xo ? engineAutoXray : engineAuto),
            ).copyWith(sortOrder: Value(i)));
        idByName[p['name'] as String] = id;
      }
      if (plan.deletes.isNotEmpty) {
        await (db.delete(db.nodes)..where((n) => n.id.isIn(plan.deletes))).go();
      }
      for (final id in plan.stale) {
        await (db.update(db.nodes)..where((n) => n.id.equals(id))).write(NodesCompanion(
          stale: const Value(true),
          needsReview: Value(plan.needsReview.contains(id)),
        ));
      }
      report
        ..matched = plan.matched.length
        ..inserted = plan.inserts.length
        ..deleted = plan.deletes.length
        ..stale = plan.stale.length
        ..needsReview = plan.needsReview.length
        ..duplicates = plan.duplicates.length;

      // ---- groups / rules / providers from the subscription: replaced wholesale
      await (db.delete(db.groups)..where((g) => g.profileId.equals(profileId) & g.source.equals('subscription'))).go();
      await (db.delete(db.rules)..where((r) => r.profileId.equals(profileId) & r.source.equals('subscription'))).go();
      await (db.delete(db.providers)
            ..where((r) => r.profileId.equals(profileId) & r.source.equals('subscription')))
          .go();
      if (cp != null) {
        final groupNames = {for (final g in cp.groups) g['name'] as String};
        MemberRef ref(String s) => idByName.containsKey(s)
            ? NodeRef(idByName[s]!)
            : (builtinOutbounds.contains(s) ? BuiltinRef(s) : GroupRef(s));
        for (final (i, g) in cp.groups.indexed) {
          final members = [for (final m in (g['proxies'] as List?) ?? const []) ref(m.toString())];
          final unknown = members.whereType<GroupRef>().where((r) => !groupNames.contains(r.name));
          for (final u in unknown) {
            report.warnings.add(tr('策略组「{0}」引用了不存在的「{1}」', [g['name'], u.name]));
          }
          await db.into(db.groups).insert(GroupsCompanion.insert(
                profileId: profileId,
                source: 'subscription',
                name: g['name'] as String,
                specJson: jsonEncode({for (final e in g.entries) if (e.key != 'name' && e.key != 'proxies') e.key: e.value}),
                membersJson: MemberRef.listToJson(members),
                sortOrder: Value(i),
              ));
        }
        for (final (i, r) in cp.rules.indexed) {
          await db.into(db.rules).insert(
              RulesCompanion.insert(profileId: Value(profileId), source: 'subscription', position: 'base', sortOrder: i, raw: r));
        }
        for (final (kind, map) in [('proxy', cp.proxyProviders), ('rule', cp.ruleProviders)]) {
          for (final e in map.entries) {
            await db.into(db.providers).insert(ProvidersCompanion.insert(
                  profileId: Value(profileId),
                  kind: kind,
                  name: e.key,
                  specJson: jsonEncode(e.value),
                  source: 'subscription',
                ));
          }
        }
      }

      final info = res.info;
      // A name the user never chose (the default from the URL, or the bare
      // host older versions used) follows the server's title.
      final autoNames = {if (p0.url != null) ...{subscriptionNameFromUrl(p0.url!), Uri.tryParse(p0.url!)?.host}};
      final serverName = res.fileName?.trim();
      final newName = serverName != null && serverName.isNotEmpty
          ? serverName
          : (p0.url == null ? p0.name : subscriptionNameFromUrl(p0.url!));
      final rename = autoNames.contains(p0.name) && newName != p0.name;
      await (db.update(db.profiles)..where((x) => x.id.equals(profileId))).write(ProfilesCompanion(
        name: rename ? Value(newName) : const Value.absent(),
        sourceFormat: Value(sourceFormat),
        // A pure-node subscription keeps the rule source the user chose.
        ruleSource: Value(cp != null ? null : (p0.ruleSource ?? 'template:bypass_cn')),
        baseExtraJson: Value(jsonEncode(cp?.extra ?? const {})),
        infoUpload: Value(info?.upload),
        infoDownload: Value(info?.download),
        infoTotal: Value(info?.total),
        infoExpire: Value(info?.expire),
        updateIntervalMin: Value(res.intervalHours == null ? null : res.intervalHours! * 60),
        webPageUrl: Value(res.webPageUrl),
        lastUpdatedAt: Value(DateTime.now().millisecondsSinceEpoch),
        lastError: const Value(null),
        rawRelPath: Value(rawRel),
      ));

      // ---- SPEC §3.5: final static integrity check on real committed IDs
      // (slow core validator already ran outside the write transaction above).
      final candidate = gen.generateConfig(await buildGenInput(profileId));
      if (!candidate.ok) {
        throw ProfileRejected([for (final e in candidate.errors) '$e']);
      }
      report.warnings.addAll(candidate.warnings.map((w) => '$w'));
      await bumpCatalogRevision();
      });
    } catch (_) {
      try {
        if (await rawFile.exists()) await rawFile.delete();
      } catch (_) {}
      rethrow;
    }

    if (prevRawRel != null && prevRawRel != rawRel) {
      if ((_pinnedRawFiles[prevRawRel!] ?? 0) > 0) {
        // Export holds a read pin on this file: defer GC until export finishes (DATA-07).
        _deferredRawDeletes.add(prevRawRel!);
      } else {
        try {
          final oldRaw = File('${dataDir.path}/$prevRawRel');
          if (await oldRaw.exists()) await oldRaw.delete();
        } catch (_) {}
      }
    }
    return report;
  }

  /// Node ids referenced by any selection, group addition, library pick, or
  /// `dialer-proxy` chain (= "user data", protected from deletion on refresh).
  Future<Set<int>> _referencedNodeIds() async {
    final ids = <int>{};
    for (final s in await db.select(db.selections).get()) {
      final m = jsonDecode(s.member);
      if (m is Map && m['node'] is int) ids.add(m['node'] as int);
    }
    for (final a in await db.select(db.groupAdditions).get()) {
      final m = jsonDecode(a.member);
      if (m is Map && m['node'] is int) ids.add(m['node'] as int);
    }
    // Picked into the library: keep it (as stale) if the subscription drops it.
    for (final p in await db.select(db.libraryPicks).get()) {
      ids.add(p.nodeId);
    }
    // Referenced as a chained front proxy (`dialer-proxy`): protect from refresh deletion.
    final allNodes = await db.select(db.nodes).get();
    final dialTargets = <String>{};
    for (final n in allNodes) {
      if (n.mihomoSpec == null) continue;
      final dp = '${effectiveSpec(n)['dialer-proxy'] ?? ''}'.trim();
      if (dp.isNotEmpty && !builtinOutbounds.contains(dp)) dialTargets.add(dp);
    }
    if (dialTargets.isNotEmpty) {
      for (final n in allNodes) {
        final name = (n.remark ?? n.upstreamName).trim();
        if (dialTargets.contains(name) || dialTargets.contains(n.upstreamName.trim())) {
          ids.add(n.id);
        }
      }
    }
    return ids;
  }

  // ================================================================ library picks (docs/M3.2.md R7)

  Future<List<int>> libraryPickIds() async => [
        for (final p in await (db.select(db.libraryPicks)..orderBy([(p) => OrderingTerm.asc(p.sortOrder)])).get()) p.nodeId,
      ];

  Future<int> _nextPickOrder() async {
    final max = db.libraryPicks.sortOrder.max();
    final row = await (db.selectOnly(db.libraryPicks)..addColumns([max])).getSingle();
    return (row.read(max) ?? -1) + 1;
  }

  /// Appends one node (own or from a subscription) to the library.
  Future<void> addLibraryPick(int nodeId) async {
    final ids = await libraryPickIds();
    if (ids.contains(nodeId)) return;
    await setLibraryPicks([...ids, nodeId]);
  }

  /// Takes one node out of the library; an own node itself is kept.
  Future<void> removeLibraryPick(int nodeId) => db.transaction(() async {
        final deleted = await (db.delete(db.libraryPicks)..where((p) => p.nodeId.equals(nodeId))).go();
        if (deleted > 0) await bumpCatalogRevision();
      });

  /// docs/M3.3.md R6: run the library with one own node only (null = all).
  Future<void> setSolo(int libraryId, int? nodeId) => db.transaction(() async {
        final cur = await (db.select(db.profiles)..where((p) => p.id.equals(libraryId))).getSingleOrNull();
        if (cur?.soloNode == nodeId) return;
        await (db.update(db.profiles)..where((p) => p.id.equals(libraryId)))
            .write(ProfilesCompanion(soloNode: Value(nodeId)));
        await bumpCatalogRevision();
      });

  /// New order of nodes within one list (a subscription or the own nodes).
  Future<void> reorderNodes(List<int> ids) => db.transaction(() async {
        for (final (i, id) in ids.indexed) {
          await (db.update(db.nodes)..where((n) => n.id.equals(id))).write(NodesCompanion(sortOrder: Value(i)));
        }
        if (ids.isNotEmpty) await bumpCatalogRevision();
      });

  /// Replaces the library's members, in order (M3.4: own nodes included).
  Future<void> setLibraryPicks(List<int> nodeIds) => db.transaction(() async {
        await db.delete(db.libraryPicks).go();
        for (final (i, id) in nodeIds.indexed) {
          await db.into(db.libraryPicks).insert(LibraryPicksCompanion.insert(nodeId: Value(id), sortOrder: Value(i)));
        }
        await bumpCatalogRevision();
      });

  // ================================================================ generation input

  gen.GenNode _genNode(Node n) => gen.GenNode(
        id: n.id,
        spec: effectiveSpec(n),
        displayName: n.remark ?? n.upstreamName,
        stale: n.stale,
        xray: xrayToRun(n),
      );

  /// The outbound the Xray plugin runs for [n], or null when mihomo runs it.
  /// The user's edits to a subscription node apply to Xray too: its outbound
  /// is rebuilt from the edited spec when that fits Xray without loss;
  /// otherwise the subscription's outbound runs as it is.
  XrayOutbound? xrayToRun(Node n) => runsOnXray(n) ? _xrayForEdits(n) : null;

  /// Assembles layers ① ② ③ of SPEC §3.9 for a profile.
  Future<gen.GenInput> buildGenInput(int profileId, {gen.ManagedSettings managed = const gen.ManagedSettings()}) async {
    final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingle();
    var own = await (db.select(db.nodes)
          ..where((n) => n.ownerProfile.equals(profileId) & (n.mihomoSpec.isNotNull() | n.xrayOutbound.isNotNull()))
          ..orderBy([(n) => OrderingTerm.asc(n.sortOrder), (n) => OrderingTerm.asc(n.id)]))
        .get();
    final solo = p.kind == 'library' && p.soloNode != null ? own.where((n) => n.id == p.soloNode).toList() : const <Node>[];
    if (solo.isNotEmpty) {
      // One own node (自建节点) runs on its own with the built-in 绕过大陆
      // rules, never with the rules the library borrows (an airport's rules
      // and groups are for the library's whole set of nodes).
      own = solo;
    } else if (p.kind == 'library') {
      // docs/M3.2.md R7 + M3.4: the library runs exactly its members, own
      // nodes and subscription picks alike, in the library's order.
      final pickIds = await libraryPickIds();
      final rows = pickIds.isEmpty
          ? const <Node>[]
          : await (db.select(db.nodes)..where((n) => n.id.isIn(pickIds) & (n.mihomoSpec.isNotNull() | n.xrayOutbound.isNotNull()))).get();
      final byId = {for (final r in rows) r.id: r};
      own = [for (final id in pickIds) ?byId[id]];
    }

    // The library's group additions belong to the library, not to one own node.
    final additionRows = solo.isNotEmpty
        ? const <GroupAddition>[]
        : await (db.select(db.groupAdditions)..where((a) => a.profileId.equals(profileId))).get();
    final additions = [
      for (final a in additionRows)
        gen.GroupAddition(
          id: a.id,
          groupName: a.groupName,
          member: MemberRef.fromJson(Map<String, Object?>.from(jsonDecode(a.member) as Map)),
          head: a.position == 'head',
        ),
    ];
    // Library nodes referenced by additions are written into this profile too.
    final ownIds = {for (final n in own) n.id};
    final extraIds = [
      for (final a in additions)
        if (a.member is NodeRef && !ownIds.contains((a.member as NodeRef).nodeId)) (a.member as NodeRef).nodeId,
    ];
    final extra = extraIds.isEmpty
        ? <Node>[]
        : await (db.select(db.nodes)..where((n) => n.id.isIn(extraIds) & (n.mihomoSpec.isNotNull() | n.xrayOutbound.isNotNull()))).get();
    // Chained nodes (`dialer-proxy`): also bring in any referenced node from
    // the database (library or another subscription) so solo nodes and cross-
    // profile chains resolve automatically without polluting proxy groups.
    final included = <Node>[...own, ...extra];
    final includedIds = {for (final n in included) n.id};
    final includedNames = {for (final n in included) n.remark ?? n.upstreamName};
    var frontier = [for (final n in included) _genNode(n)];
    List<Node>? allCandidateNodes;
    while (frontier.isNotEmpty) {
      final wanted = <String>[];
      for (final gn in frontier) {
        final dp = '${gn.spec['dialer-proxy'] ?? ''}'.trim();
        if (dp.isEmpty || builtinOutbounds.contains(dp) || includedNames.contains(dp)) {
          continue;
        }
        wanted.add(dp);
      }
      if (wanted.isEmpty) break;
      allCandidateNodes ??= await (db.select(db.nodes)
            ..where((n) => n.mihomoSpec.isNotNull() | n.xrayOutbound.isNotNull()))
          .get();
      final next = <gen.GenNode>[];
      for (final targetName in wanted.toSet()) {
        // Prefer nodes in the current profile, then library/user nodes, then any profile.
        Node? match;
        for (final c in allCandidateNodes) {
          if (includedIds.contains(c.id)) continue;
          final cName = c.remark ?? c.upstreamName;
          if (cName != targetName && c.upstreamName != targetName) continue;
          if (c.ownerProfile == profileId) {
            match = c;
            break;
          }
          match ??= c;
          if (c.source == 'user' && match.source != 'user') match = c;
        }
        if (match != null) {
          includedIds.add(match.id);
          includedNames.add(match.remark ?? match.upstreamName);
          included.add(match);
          next.add(_genNode(match));
        }
      }
      frontier = next;
    }
    final nodes = [for (final n in included) _genNode(n)];

    final userRules = await (db.select(db.rules)
          ..where((r) => (r.profileId.equals(profileId) | r.profileId.isNull()) & r.source.equals('user') & r.enabled.equals(true))
          ..orderBy([(r) => OrderingTerm.asc(r.sortOrder)]))
        .get();
    final prepend = [for (final r in userRules) if (r.position == 'prepend') r.raw];
    final append = [for (final r in userRules) if (r.position == 'append') r.raw];

    var ruleSource = solo.isNotEmpty
        ? ((p.ruleSource?.startsWith('template:') ?? false) ? p.ruleSource : 'template:bypass_cn')
        : p.ruleSource;
    final notes = <gen.GenIssue>[];
    if (ruleSource != null && ruleSource.startsWith('borrow:')) {
      final lenderId = int.tryParse(ruleSource.substring(7));
      final lender = lenderId == null ? null : await _lender(lenderId);
      if (lender != null) {
        final skel = await lenderSkeleton(lender.id);
        final map = syncMap(skel, await borrowMap(profileId)).map;
        final out = borrow(skel, [for (final n in own) _genNode(n)], map);
        return gen.GenInput(
          baseExtra: out.extra,
          nodes: nodes,
          groups: out.groups,
          rules: out.rules,
          prependRules: prepend,
          appendRules: append,
          ruleProviders: out.ruleProviders,
          additions: additions,
          managed: managed,
          notes: [gen.GenIssue(tr('借用'), tr('规则借用自「{0}」', [lender.name])), ...out.warnings],
        );
      }
      notes.add(gen.GenIssue(tr('借用'), tr('被借用的订阅已不存在，改用内置模板「绕过大陆」')));
      ruleSource = 'template:bypass_cn';
    }
    if (ruleSource != null && ruleSource.startsWith('template:')) {
      final t = parseRuleTemplate(ruleSource);
      // Template groups only cover this profile's own nodes; additions are layered on top.
      final tpl = buildTemplate(t, [for (final n in own) _genNode(n)]);
      return gen.GenInput(
        nodes: nodes,
        groups: tpl.groups,
        rules: tpl.rules,
        prependRules: prepend,
        appendRules: append,
        ruleProviders: tpl.ruleProviders,
        additions: additions,
        managed: managed,
        notes: notes,
      );
    }

    final groupRows = await (db.select(db.groups)
          ..where((g) => g.profileId.equals(profileId))
          ..orderBy([(g) => OrderingTerm.asc(g.sortOrder)]))
        .get();
    final baseRules = await (db.select(db.rules)
          ..where((r) => r.profileId.equals(profileId) & r.source.equals('subscription'))
          ..orderBy([(r) => OrderingTerm.asc(r.sortOrder)]))
        .get();
    final providerRows = await (db.select(db.providers)..where((r) => r.profileId.equals(profileId))).get();
    Map<String, Map<String, Object?>> providers(String kind) => {
          for (final r in providerRows)
            if (r.kind == kind) r.name: Map<String, Object?>.from(jsonDecode(r.specJson) as Map),
        };

    return gen.GenInput(
      baseExtra: Map<String, Object?>.from(jsonDecode(p.baseExtraJson) as Map),
      nodes: nodes,
      groups: [
        for (final g in groupRows)
          gen.GenGroup(
            name: g.name,
            spec: Map<String, Object?>.from(jsonDecode(g.specJson) as Map),
            members: MemberRef.listFromJson(g.membersJson),
          ),
      ],
      rules: [for (final r in baseRules) r.raw],
      prependRules: prepend,
      appendRules: append,
      proxyProviders: providers('proxy'),
      ruleProviders: providers('rule'),
      additions: additions,
      managed: managed,
    );
  }

  // ================================================================ borrowing (SPEC §3.8.2)

  Future<Profile?> _lender(int id) => (db.select(db.profiles)
        ..where((x) => x.id.equals(id) & x.kind.isIn(const ['subscription', 'local_yaml']) & x.ruleSource.isNull()))
      .getSingleOrNull();

  /// Subscriptions with their own rules, which a pure-node source can borrow.
  Future<List<Profile>> lenders() => (db.select(db.profiles)
        ..where((x) => x.kind.isIn(const ['subscription', 'local_yaml']) & x.ruleSource.isNull())
        ..orderBy([(x) => OrderingTerm.asc(x.sortOrder), (x) => OrderingTerm.asc(x.id)]))
      .get();

  /// Rules, rule providers and the group skeleton of a lender: its
  /// subscription layer plus its own user rules, without its overrides.
  Future<LenderSkeleton> lenderSkeleton(int lenderId) async {
    final p = await (db.select(db.profiles)..where((x) => x.id.equals(lenderId))).getSingle();
    final groupRows = await (db.select(db.groups)
          ..where((g) => g.profileId.equals(lenderId))
          ..orderBy([(g) => OrderingTerm.asc(g.sortOrder)]))
        .get();
    final ruleRows = await (db.select(db.rules)
          ..where((r) => r.profileId.equals(lenderId) & r.enabled.equals(true))
          ..orderBy([(r) => OrderingTerm.asc(r.sortOrder)]))
        .get();
    final base = [for (final r in ruleRows) if (r.source == 'subscription') r.raw];
    final prepend = [for (final r in ruleRows) if (r.source == 'user' && r.position == 'prepend') r.raw];
    final append = [for (final r in ruleRows) if (r.source == 'user' && r.position == 'append') r.raw];
    final rules = [...prepend, ...base];
    final terminal = rules.indexWhere((r) => r.trim().toUpperCase().startsWith('MATCH,'));
    rules.insertAll(terminal < 0 ? rules.length : terminal, append);
    final providerRows =
        await (db.select(db.providers)..where((r) => r.profileId.equals(lenderId) & r.kind.equals('rule'))).get();
    final extra = Map<String, Object?>.from(jsonDecode(p.baseExtraJson) as Map);
    return LenderSkeleton(
      groups: [
        for (final g in groupRows)
          gen.GenGroup(
            name: g.name,
            spec: Map<String, Object?>.from(jsonDecode(g.specJson) as Map),
            members: MemberRef.listFromJson(g.membersJson),
          ),
      ],
      rules: rules,
      ruleProviders: {for (final r in providerRows) r.name: Map<String, Object?>.from(jsonDecode(r.specJson) as Map)},
      extra: {if (extra['sub-rules'] != null) 'sub-rules': extra['sub-rules']},
    );
  }

  Future<Map<String, BorrowEntry>> borrowMap(int profileId) async {
    final rows = await (db.select(db.borrowGroupMap)..where((m) => m.profileId.equals(profileId))).get();
    return {
      for (final r in rows)
        r.groupName: BorrowEntry(
          BorrowMode.parse(r.mode),
          nodeIds: r.memberIdsJson == null ? const [] : (jsonDecode(r.memberIdsJson!) as List).cast<int>(),
          userSet: r.userSet,
        ),
    };
  }

  Future<void> _writeMap(int profileId, int lenderId, Map<String, BorrowEntry> map) async {
    await (db.delete(db.borrowGroupMap)..where((m) => m.profileId.equals(profileId))).go();
    for (final e in map.entries) {
      await db.into(db.borrowGroupMap).insert(BorrowGroupMapCompanion.insert(
            profileId: profileId,
            sourceProfileId: lenderId,
            groupName: e.key,
            mode: e.value.mode.id,
            memberIdsJson: Value(e.value.nodeIds.isEmpty ? null : jsonEncode(e.value.nodeIds)),
            userSet: Value(e.value.userSet),
          ));
    }
  }

  /// Sets where a pure-node source gets its rules: 'template:bypass_cn',
  /// 'template:global' or `borrow:ID`. Switching lender starts a fresh map.
  Future<void> setRuleSource(int profileId, String source) => db.transaction(() async {
        final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingle();
        if (p.ruleSource == null) throw StateError(tr('完整的 Clash 订阅使用自己的规则'));
        if (source.startsWith('borrow:') && await _lender(int.parse(source.substring(7))) == null) {
          throw StateError(tr('只能借用带规则的 Clash 订阅'));
        }
        await (db.update(db.profiles)..where((x) => x.id.equals(profileId)))
            .write(ProfilesCompanion(ruleSource: Value(source)));
        if (source != p.ruleSource) {
          await (db.delete(db.borrowGroupMap)..where((m) => m.profileId.equals(profileId))).go();
        }
        if (source.startsWith('borrow:')) {
          final lenderId = int.parse(source.substring(7));
          final sync = syncMap(await lenderSkeleton(lenderId), await borrowMap(profileId));
          await _writeMap(profileId, lenderId, sync.map);
        }
        await bumpCatalogRevision();
      });

  /// Changes one group of the map (the "组映射" page). `pick` needs nodes.
  Future<void> setBorrowEntry(int profileId, String groupName, BorrowMode mode, {List<int> nodeIds = const []}) async {
    if (mode == BorrowMode.pick && nodeIds.isEmpty) throw StateError(tr('「{0}」至少要选一个节点', [groupName]));
    await db.transaction(() async {
      await (db.update(db.borrowGroupMap)
            ..where((m) => m.profileId.equals(profileId) & m.groupName.equals(groupName)))
          .write(BorrowGroupMapCompanion(
        mode: Value(mode.id),
        memberIdsJson: Value(mode == BorrowMode.pick ? jsonEncode(nodeIds) : null),
        userSet: const Value(true),
      ));
      await bumpCatalogRevision();
    });
  }

  /// Puts one group back to automatic inference.
  Future<void> resetBorrowEntry(int profileId, String groupName) async {
    final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingle();
    final lenderId = int.parse(p.ruleSource!.substring(7));
    final inferred = inferModes(await lenderSkeleton(lenderId));
    await db.transaction(() async {
      await (db.update(db.borrowGroupMap)
            ..where((m) => m.profileId.equals(profileId) & m.groupName.equals(groupName)))
          .write(BorrowGroupMapCompanion(
        mode: Value((inferred[groupName] ?? BorrowMode.followMain).id),
        memberIdsJson: const Value(null),
        userSet: const Value(false),
      ));
      await bumpCatalogRevision();
    });
  }

  /// Profiles borrowing from [lenderId].
  Future<List<Profile>> borrowersOf(int lenderId) =>
      (db.select(db.profiles)..where((x) => x.ruleSource.equals('borrow:$lenderId'))).get();

  /// After a lender update: re-sync every borrower's map, return report lines.
  Future<List<String>> syncBorrowers(int lenderId) async {
    final lines = <String>[];
    final borrowers = await borrowersOf(lenderId);
    if (borrowers.isEmpty) return lines;
    final skel = await lenderSkeleton(lenderId);
    await db.transaction(() async {
      for (final b in borrowers) {
        final sync = syncMap(skel, await borrowMap(b.id));
        await _writeMap(b.id, lenderId, sync.map);
        if (sync.added.isNotEmpty) lines.add(tr('「{0}」借用的规则新增组：{1}', [b.name, sync.added.join(tr('、'))]));
        if (sync.removed.isNotEmpty) lines.add(tr('「{0}」借用的规则删除组：{1}', [b.name, sync.removed.join(tr('、'))]));
      }
      await bumpCatalogRevision();
    });
    return lines;
  }

  /// Deletes a profile. Borrowers of a deleted lender fall back to the
  /// built-in template (SPEC §3.8.2); their names are returned.
  Future<List<String>> deleteProfile(int id) => db.transaction(() async {
        final borrowers = await borrowersOf(id);
        for (final b in borrowers) {
          await (db.update(db.profiles)..where((x) => x.id.equals(b.id)))
              .write(const ProfilesCompanion(ruleSource: Value('template:bypass_cn')));
        }
        final owned = await (db.select(db.nodes)..where((n) => n.ownerProfile.equals(id))).get();
        if (owned.isNotEmpty) {
          final refs = {for (final n in owned) jsonEncode(NodeRef(n.id).toJson())};
          await (db.delete(db.groupAdditions)..where((a) => a.member.isIn(refs))).go();
          await (db.delete(db.selections)..where((s) => s.member.isIn(refs))).go();
        }
        await (db.delete(db.profiles)..where((p) => p.id.equals(id))).go();
        await bumpCatalogRevision();
        return [for (final b in borrowers) b.name];
      });

  // ================================================================ nodes (SPEC §6.3, F-PRX-6/7/11)

  Future<List<Node>> nodesOf(int profileId) => (db.select(db.nodes)
        ..where((n) => n.ownerProfile.equals(profileId))
        ..orderBy([(n) => OrderingTerm.asc(n.sortOrder), (n) => OrderingTerm.asc(n.id)]))
      .get();

  Future<Node?> node(int id) => (db.select(db.nodes)..where((n) => n.id.equals(id))).getSingleOrNull();

  /// The node as mihomo will see it (user patch applied). For an Xray-only
  /// node: a summary of its outbound (type, server, port), for display.
  ProxyMap effectiveSpec(Node n) => n.mihomoSpec == null
      ? xraySummary(xrayOf(n)!, name: n.upstreamName)
      : mergePatch(Map<String, Object?>.from(jsonDecode(n.mihomoSpec!) as Map),
          n.userPatch == null ? null : Map<String, Object?>.from(jsonDecode(n.userPatch!) as Map));

  /// F-PRX-12: which engine runs the node ([engineAuto], 'mihomo', 'xray').
  /// A new or regenerated Xray outbound leaves the choice as it is.
  Future<void> setEngine(int id, String engine) => db.transaction(() async {
        await (db.update(db.nodes)..where((n) => n.id.equals(id))).write(NodesCompanion(engine: Value(engine)));
        await bumpCatalogRevision();
      });

  /// SPEC §3.10: an Xray-only library node is edited as its outbound JSON.
  /// A node mihomo can also run keeps its mihomo spec; this replaces only
  /// what the plugin runs.
  Future<void> saveXrayOutbound(int id, XrayOutbound o) => db.transaction(() async {
        final n = (await node(id))!;
        final clean = Map<String, Object?>.of(o)..remove('tag');
        final xrayOnly = n.mihomoSpec == null;
        final input = NodeInput(xrayOnly ? xraySummary(clean, name: n.upstreamName) : effectiveSpec(n), xray: clean, xrayOnly: xrayOnly);
        await (db.update(db.nodes)..where((x) => x.id.equals(id))).write(NodesCompanion(
          xrayOutbound: Value(jsonEncode(clean)),
          caps: Value(input.caps),
          type: xrayOnly ? Value(input.spec['type'] as String) : const Value.absent(),
          fpFull: xrayOnly ? Value(input.fingerprint.full) : const Value.absent(),
          fpCore: xrayOnly ? Value(input.fingerprint.core) : const Value.absent(),
        ));
        await bumpCatalogRevision();
      });

  Future<void> setRemark(int id, String? remark) => db.transaction(() async {
        final existing = await node(id);
        final nextRemark = (remark == null || remark.trim().isEmpty) ? null : remark.trim();
        await (db.update(db.nodes)..where((n) => n.id.equals(id)))
            .write(NodesCompanion(remark: Value(nextRemark)));
        await bumpCatalogRevision();
        if (existing == null) return;
        final oldName = (existing.remark ?? existing.upstreamName).trim();
        final newName = (nextRemark ?? existing.upstreamName).trim();
        if (oldName.isEmpty || newName.isEmpty || oldName == newName) return;
        // Keep any `dialer-proxy` references pointing at this node intact.
        for (final other in await db.select(db.nodes).get()) {
          if (other.id == id || other.mihomoSpec == null) continue;
          final eff = effectiveSpec(other);
          if ('${eff['dialer-proxy'] ?? ''}'.trim() != oldName) continue;
          final updated = Map<String, Object?>.from(eff)..['dialer-proxy'] = newName;
          await saveNodeSpec(other.id, updated);
        }
      });

  /// Hidden from the 代理 page's node lists (F-PRX-6); still in the config.
  Future<void> setHidden(int id, bool v) =>
      (db.update(db.nodes)..where((n) => n.id.equals(id))).write(NodesCompanion(hidden: Value(v)));

  Future<void> setFavorite(int id, bool v) =>
      (db.update(db.nodes)..where((n) => n.id.equals(id))).write(NodesCompanion(favorite: Value(v)));

  /// All existing policy groups (of the active profile) and node names across
  /// the database that can serve as a `dialer-proxy` chain front.
  /// When [requireUdp] is true (e.g. WireGuard or OpenVPN over UDP), plain HTTP
  /// proxies and nodes with `udp: false` are excluded because UDP handshakes
  /// require a UDP-capable front proxy.
  Future<({List<String> groups, List<String> nodes})> availableDialerTargets({
    int? excludeNodeId,
    bool requireUdp = false,
  }) async {
    final active = await activeProfile();
    final groupNames = <String>[];
    if (active != null) {
      final rows = await (db.select(db.groups)
            ..where((g) => g.profileId.equals(active.id))
            ..orderBy([(g) => OrderingTerm.asc(g.sortOrder)]))
          .get();
      for (final g in rows) {
        if (!groupNames.contains(g.name)) groupNames.add(g.name);
      }
    }
    final allNodes = await (db.select(db.nodes)
          ..where((n) => n.mihomoSpec.isNotNull() | n.xrayOutbound.isNotNull())
          ..orderBy([(n) => OrderingTerm.asc(n.sortOrder)]))
        .get();
    final nodeNames = <String>[];
    final seen = <String>{...groupNames};
    // Put active profile / user nodes first for quick picking.
    final sorted = [
      for (final n in allNodes)
        if (n.ownerProfile == active?.id || n.source == 'user') n,
      for (final n in allNodes)
        if (n.ownerProfile != active?.id && n.source != 'user') n,
    ];
    for (final n in sorted) {
      if (excludeNodeId != null && n.id == excludeNodeId) continue;
      if (requireUdp) {
        if (n.type.toLowerCase() == 'http') continue;
        if (n.mihomoSpec != null && effectiveSpec(n)['udp'] == false) continue;
      }
      final name = (n.remark ?? n.upstreamName).trim();
      if (name.isEmpty || builtinOutbounds.contains(name)) continue;
      if (seen.add(name)) nodeNames.add(name);
    }
    return (groups: groupNames, nodes: nodeNames);
  }

  /// Saves an edited node. Library nodes are rewritten; subscription nodes
  /// keep the upstream spec and store the difference as user_patch.
  Future<void> saveNodeSpec(int id, ProxyMap edited) => db.transaction(() async {
        final n = (await node(id))!;
        if (n.source == 'user') {
          final fp = fingerprint(edited);
          // The Xray outbound follows the edit, so both engines run the same node
          // (and removing a mihomo-only option such as a front proxy restores Xray).
          final xray = n.mihomoSpec == null
              ? xrayOf(n)
              : n.xrayOutbound == null
                  ? xrayOutboundFromMihomo(edited)
                  : xrayAfterEdit(Map<String, Object?>.from(jsonDecode(n.mihomoSpec!) as Map), edited, xrayOf(n)!);
          await (db.update(db.nodes)..where((x) => x.id.equals(id))).write(NodesCompanion(
            type: Value(edited['type'] as String),
            upstreamName: Value((edited['name'] as String?) ?? n.upstreamName),
            mihomoSpec: Value(jsonEncode(edited)),
            fpFull: Value(fp.full),
            fpCore: Value(fp.core),
            xrayOutbound: Value(xray == null ? null : jsonEncode(xray)),
            caps: Value(NodeInput(edited, xray: xray).caps),
          ));
        } else {
          final base = Map<String, Object?>.from(jsonDecode(n.mihomoSpec!) as Map);
          final patch = diffPatch(base, edited);
          await (db.update(db.nodes)..where((x) => x.id.equals(id)))
              .write(NodesCompanion(userPatch: Value(patch.isEmpty ? null : jsonEncode(patch))));
        }
        await bumpCatalogRevision();
      });

  /// "还原为订阅原始值".
  Future<void> clearPatch(int id) => db.transaction(() async {
        await (db.update(db.nodes)..where((n) => n.id.equals(id))).write(const NodesCompanion(userPatch: Value(null)));
        await bumpCatalogRevision();
      });

  /// Deletes nodes and every reference to them (selections, additions, picks).
  Future<void> deleteNodes(List<int> ids) => db.transaction(() async {
        if (ids.isEmpty) return;
        final refs = {for (final id in ids) jsonEncode(NodeRef(id).toJson())};
        await (db.delete(db.groupAdditions)..where((a) => a.member.isIn(refs))).go();
        await (db.delete(db.selections)..where((s) => s.member.isIn(refs))).go();
        await (db.delete(db.nodes)..where((n) => n.id.isIn(ids))).go();
        await bumpCatalogRevision();
      });

  /// F-PRX-11 "一键清理": removes the stale nodes of a profile.
  Future<int> purgeStale(int profileId) async {
    final ids = [
      for (final n in await (db.select(db.nodes)..where((n) => n.ownerProfile.equals(profileId) & n.stale.equals(true))).get())
        n.id,
    ];
    await deleteNodes(ids);
    return ids.length;
  }

  /// Resolves a needs_review node (SPEC §3.5): the user says it is [toId]
  /// now. Remark, favourite, patch and every reference move over.
  Future<void> transferNode(int fromId, int toId) => db.transaction(() async {
        final from = (await node(fromId))!;
        final to = (await node(toId))!;
        await (db.update(db.nodes)..where((n) => n.id.equals(toId))).write(NodesCompanion(
          remark: Value(to.remark ?? from.remark),
          favorite: Value(to.favorite || from.favorite),
          userPatch: Value(to.userPatch ?? from.userPatch),
        ));
        final f = jsonEncode(NodeRef(fromId).toJson());
        final t = jsonEncode(NodeRef(toId).toJson());
        await (db.update(db.groupAdditions)..where((a) => a.member.equals(f))).write(GroupAdditionsCompanion(member: Value(t)));
        await (db.update(db.selections)..where((s) => s.member.equals(f))).write(SelectionsCompanion(member: Value(t)));
        // Preserve library_picks, soloNode and borrow_group_map references before
        // ON DELETE CASCADE removes fromId.
        final fromPick = await (db.select(db.libraryPicks)..where((p) => p.nodeId.equals(fromId))).getSingleOrNull();
        if (fromPick != null) {
          final toPick = await (db.select(db.libraryPicks)..where((p) => p.nodeId.equals(toId))).getSingleOrNull();
          await (db.delete(db.libraryPicks)..where((p) => p.nodeId.equals(fromId))).go();
          if (toPick == null) {
            await db.into(db.libraryPicks).insert(LibraryPicksCompanion.insert(nodeId: Value(toId), sortOrder: Value(fromPick.sortOrder)));
          }
        }
        await (db.update(db.profiles)..where((p) => p.soloNode.equals(fromId))).write(ProfilesCompanion(soloNode: Value(toId)));
        for (final row in await db.select(db.borrowGroupMap).get()) {
          if (row.memberIdsJson == null) continue;
          final ids = [for (final x in (jsonDecode(row.memberIdsJson!) as List)) (x as num).toInt()];
          if (!ids.contains(fromId)) continue;
          final next = <int>[];
          for (final id in ids) {
            final mapped = id == fromId ? toId : id;
            if (!next.contains(mapped)) next.add(mapped);
          }
          await (db.update(db.borrowGroupMap)
                ..where((b) => b.profileId.equals(row.profileId) & b.groupName.equals(row.groupName)))
              .write(BorrowGroupMapCompanion(memberIdsJson: Value(jsonEncode(next))));
        }
        await (db.delete(db.nodes)..where((n) => n.id.equals(fromId))).go();
        await bumpCatalogRevision();
      });

  /// Keeps a needs_review node as it is (stays stale, no longer flagged).
  Future<void> keepNode(int id) =>
      (db.update(db.nodes)..where((n) => n.id.equals(id))).write(const NodesCompanion(needsReview: Value(false)));

  // ================================================================ subscription settings (F-PRO-2/3/4)

  Future<void> updateProfileSettings(int id,
          {String? name, String? url, String? userAgent, bool? autoUpdate, int? intervalMin, bool? useProxy}) =>
      db.transaction(() async {
        await (db.update(db.profiles)..where((x) => x.id.equals(id))).write(ProfilesCompanion(
          name: name == null ? const Value.absent() : Value(name),
          url: url == null ? const Value.absent() : Value(url),
          userAgent: userAgent == null ? const Value.absent() : Value(userAgent),
          autoUpdate: autoUpdate == null ? const Value.absent() : Value(autoUpdate),
          updateIntervalMin: intervalMin == null ? const Value.absent() : Value(intervalMin),
          useProxyUpdate: useProxy == null ? const Value.absent() : Value(useProxy),
        ));
        // Only compile-affecting profile identity fields (`name` passed to scripts,
        // or subscription `url`) bump catalogRevision; fetch schedule metadata does not (P2-01).
        if (name != null || url != null) {
          await bumpCatalogRevision();
        }
      });

  /// Subscriptions whose automatic update is due (default every 24 h).
  Future<List<Profile>> dueSubscriptions(DateTime now) async {
    final subs = await (db.select(db.profiles)
          ..where((x) => x.kind.equals('subscription') & x.autoUpdate.equals(true)))
        .get();
    return [
      for (final p in subs)
        if (p.lastUpdatedAt == null ||
            now.millisecondsSinceEpoch - p.lastUpdatedAt! >= (p.updateIntervalMin ?? 24 * 60) * 60000)
          p,
    ];
  }

  // ================================================================ selections (SPEC §3.6)

  Future<void> saveSelection(int profileId, String groupName, MemberRef member, {bool fixed = false}) {
    return db.into(db.selections).insertOnConflictUpdate(SelectionsCompanion.insert(
          profileId: profileId,
          groupName: groupName,
          member: jsonEncode(member.toJson()),
          fixed: Value(fixed),
        ));
  }

  Future<Map<String, MemberRef>> selections(int profileId) async {
    final rows = await (db.select(db.selections)..where((s) => s.profileId.equals(profileId))).get();
    return {
      for (final r in rows) r.groupName: MemberRef.fromJson(Map<String, Object?>.from(jsonDecode(r.member) as Map)),
    };
  }

  // ================================================================ active profile

  Future<void> setActive(int profileId) => db.transaction(() async {
        await db.update(db.profiles).write(const ProfilesCompanion(isActive: Value(false)));
        await (db.update(db.profiles)..where((p) => p.id.equals(profileId)))
            .write(const ProfilesCompanion(isActive: Value(true)));
      });

  Future<Profile?> activeProfile() =>
      (db.select(db.profiles)..where((p) => p.isActive.equals(true))).getSingleOrNull();
}

/// Capability bits (SPEC §3.10).
NodeFingerprint _fingerprintOf(ProxyMap p) => fingerprint(p);

/// The stored Xray outbound of a node, or null.
XrayOutbound? xrayOf(Node n) =>
    n.xrayOutbound == null ? null : Map<String, Object?>.from(jsonDecode(n.xrayOutbound!) as Map);

/// F-PRX-12 engine of a node (`nodes.engine`):
/// - `auto` (default): MimoX picks. Xray when mihomo cannot run the node or
///   the node uses a transport Xray runs better ([xrayPreferred]); else mihomo.
/// - `auto:xray`: auto, and MimoX found that mihomo cannot reach the node
///   while Xray can (AppState auto fallback).
/// - `mihomo` / `xray`: the user chose.
const engineAuto = 'auto', engineAutoXray = 'auto:xray';

bool isAutoEngine(Node n) => n.engine.startsWith('auto');

/// True when the Xray plugin runs this node (SPEC §6.4).
bool runsOnXray(Node n) {
  if (n.xrayOutbound == null) return false;
  if (n.mihomoSpec == null) return true;
  final byEngine = switch (n.engine) {
    'xray' || engineAutoXray => true,
    engineAuto => xrayPreferred(xrayOf(n)!),
    _ => false,
  };
  return byEngine && _xrayForEdits(n) != null;
}

/// Fields Xray has no counterpart for, so changing them keeps an outbound
/// that carries more than mihomo's map can (xhttp extra, ...).
const _xrayNeutralKeys = {'name', 'udp'};

/// True when [n] currently has a valid Xray outbound (including after any user edits).
bool canRunOnXray(Node n) => _xrayForEdits(n) != null;

/// The Xray outbound that matches [edited] (the node's mihomo map after the
/// user's change to [before]), or null when Xray cannot run it as edited —
/// mihomo runs it then. Never the old outbound for a changed node: the plugin
/// would run something other than what the user saved.
XrayOutbound? xrayAfterEdit(ProxyMap before, ProxyMap edited, XrayOutbound stored) {
  // A dialer-proxy chain only exists in mihomo.
  if (hasDialerProxy(edited)) return null;
  final changed = {
    for (final k in {...before.keys, ...edited.keys})
      if (canonicalJson(before[k]) != canonicalJson(edited[k])) k,
  }..removeAll(_xrayNeutralKeys);
  if (changed.isEmpty) return stored;
  final rebuilt = xrayOutboundFromMihomo(edited);
  if (rebuilt == null) return null;
  // Preserve Xray-only REALITY parameters (`spiderX`, `mldsa65Verify`) that
  // mihomo's map does not store, when the edited node keeps the same REALITY key.
  final oldReality = (stored['streamSettings'] as Map?)?['realitySettings'] as Map?;
  final newReality = (rebuilt['streamSettings'] as Map?)?['realitySettings'] as Map?;
  if (oldReality != null &&
      newReality != null &&
      oldReality['publicKey'] == newReality['publicKey']) {
    if (oldReality['spiderX'] != null && newReality['spiderX'] == null) {
      newReality['spiderX'] = oldReality['spiderX'];
    }
    if (oldReality['mldsa65Verify'] != null && newReality['mldsa65Verify'] == null) {
      newReality['mldsa65Verify'] = oldReality['mldsa65Verify'];
    }
  }
  return rebuilt;
}

/// The outbound the plugin would run for [n] with the user's patch applied.
XrayOutbound? _xrayForEdits(Node n) {
  final stored = xrayOf(n);
  if (stored == null || n.mihomoSpec == null) return stored;
  final base = Map<String, Object?>.from(jsonDecode(n.mihomoSpec!) as Map);
  if (n.userPatch == null) return hasDialerProxy(base) ? null : stored;
  final edited = mergePatch(base, Map<String, Object?>.from(jsonDecode(n.userPatch!) as Map));
  return xrayAfterEdit(base, edited, stored);
}

/// A node about to be stored: its mihomo map (a summary when [xrayOnly]),
/// its Xray outbound, and where it came from.
class NodeInput {
  NodeInput(this.spec, {this.xray, this.xrayOnly = false, this.raw, String? engine})
      : engine = engine ?? engineAuto;
  final ProxyMap spec;
  final XrayOutbound? xray;
  final bool xrayOnly;
  final String? raw;
  final String engine;

  late final NodeFingerprint fingerprint = () {
    final fp = _fingerprintOf(spec);
    // An Xray-only node is identified by its whole outbound.
    return xrayOnly && xray != null ? NodeFingerprint(fp.core, xrayHash(xray!)) : fp;
  }();

  int get caps =>
      NodeCaps.imported |
      (xrayOnly ? 0 : NodeCaps.editable | NodeCaps.runMihomo) |
      (xray != null ? NodeCaps.runXray : 0) |
      (!xrayOnly && exportShareLink(spec).link != null ? NodeCaps.exportLink : 0);
}

abstract final class NodeCaps {
  static const imported = 1;
  static const editable = 2;
  static const runMihomo = 4;
  static const runXray = 8;
  static const exportLink = 16;
}
