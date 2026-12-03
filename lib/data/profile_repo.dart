import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import '../domain/catalog_ledger.dart';

import '../domain/borrow.dart';
import '../domain/clash_profile.dart';
import '../domain/engine_capability.dart';
import '../domain/generator.dart' as gen;
import '../domain/import_analyzer.dart';
import '../domain/member_ref.dart';
import '../domain/merge_patch.dart';
import '../domain/node_identity.dart';
import '../domain/rule_template.dart';
import '../domain/share_link.dart';
import '../domain/xray.dart';
import 'catalog_revision.dart';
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

  /// Monotonic counter bumped whenever a backup restore replaces the database.
  int get generation => _generation;

  /// Invalidates any in-flight subscription refreshes so stale responses
  /// cannot overwrite newly restored profiles.
  void invalidateInFlight() => _generation++;

  // ================================================================ M2-CAT-01 shadow

  /// M2-CAT-01: every refresh takes a ticket and is judged by the new
  /// commit rule next to the existing transaction ([refreshShadows]). The
  /// existing transaction still decides what is written; turning this off
  /// is the slice's rollback.
  bool shadowCatalog = true;
  final _ledger = CatalogLedger();
  final _shadows = <RefreshShadow>[];
  int _unobserved = 0;

  /// The latest refreshes as the new rule saw them (newest last, at most 50).
  List<RefreshShadow> get refreshShadows => UnmodifiableListView(_shadows);

  /// Refreshes the shadow could not observe (their snapshot or ticket
  /// stage failed).
  int get unobservedRefreshes => _unobserved;

  /// The newest activated refresh of [source] (0: none).
  @visibleForTesting
  int latestRefresh(int source) => _ledger.latest(source);

  /// The source key of a request with these settings, in this process.
  @visibleForTesting
  String requestKey({
    required String kind,
    required String? url,
    required String userAgent,
    required bool useProxyUpdate,
    required String? viaProxy,
  }) =>
      _ledger.sourceKey(
          kind: kind, url: url, userAgent: userAgent, useProxyUpdate: useProxyUpdate, viaProxy: viaProxy);

  /// Called at each shadow stage: 'snapshot' (before the snapshot read;
  /// tests wait there to order concurrent refreshes), 'ticket', 'preflight'
  /// and 'judge'. Whatever it throws must never reach the refresh.
  @visibleForTesting
  FutureOr<void> Function(String stage)? debugShadowStage;

  /// The proxy a refresh of [p] goes through: [currentProxy] (the app's
  /// proxy now; null, or returning null: direct) when the profile updates
  /// through the proxy, otherwise none. The request, its ticket and the
  /// judgement all use this one rule.
  static String? _viaProxyOf(Profile p, String? Function()? currentProxy) =>
      p.useProxyUpdate ? currentProxy?.call() : null;

  String _sourceKey(Profile p, String? viaProxy) => _ledger.sourceKey(
      kind: p.kind,
      url: p.url,
      userAgent: p.userAgent ?? uaClashMeta,
      useProxyUpdate: p.useProxyUpdate,
      viaProxy: viaProxy);

  /// Reads [profileId] once for one refresh or apply: the request is made
  /// from this row and [viaProxy] (the proxy target, read in the same
  /// step), and the shadow ticket is activated from the same two in the
  /// same read transaction, with the catalog revision. [epoch] is the
  /// generation captured when the refresh was accepted. The run is null
  /// when the shadow is off or a shadow stage failed; the profile and the
  /// proxy target are read either way.
  Future<({Profile? profile, String? viaProxy, _ShadowRun? run})> _snapshot(
      int profileId, int epoch, String? Function()? currentProxy) async {
    // Reserved before anything asynchronous: the order refreshes were
    // accepted in, whatever order their snapshots finish in. A reservation
    // that is never activated supersedes nothing.
    var seq = shadowCatalog ? _ledger.reserve(profileId) : null;
    // Each shadow stage catches everything it throws: it is the boundary
    // between the observation and the production refresh, which must never
    // fail or change because of it.
    if (seq != null) {
      try {
        await debugShadowStage?.call('snapshot');
      } catch (_) {
        seq = null;
        _unobserved++;
      }
    }
    final reserved = seq;
    return db.transaction(() async {
      final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingleOrNull();
      if (p == null) return (profile: null, viaProxy: null, run: null);
      final via = _viaProxyOf(p, currentProxy);
      if (reserved == null) return (profile: p, viaProxy: via, run: null);
      try {
        await debugShadowStage?.call('ticket');
        final ticket = _ledger.activate(profileId, reserved,
            epoch: epoch, sourceKey: _sourceKey(p, via), revision: await catalogRevision(db));
        return (profile: p, viaProxy: via, run: _ShadowRun(ticket, currentProxy));
      } catch (_) {
        _unobserved++;
        return (profile: p, viaProxy: via, run: null);
      }
    });
  }

  /// Identities predicted from one read snapshot, outside the write
  /// transaction: the same match as the transaction does, and the ids the
  /// inserts would get from the allocator.
  Future<void> _shadowPreflight(_ShadowRun run, int profileId, List<ProxyMap> incoming) async {
    try {
      await debugShadowStage?.call('preflight');
      run.preflight = await db.transaction(() async {
        final plan = await _planRefresh(profileId, incoming);
        var next = await nextNodeId(db);
        return IdentityPlan.of(plan, {for (final i in plan.inserts) i: next++});
      });
    } catch (e) {
      run.error ??= 'preflight: ${e.runtimeType}'; // the type only: a message may quote request data
    }
  }

  /// The new rule, judged inside the write transaction where the existing
  /// checks run (reads only).
  Future<void> _shadowJudge(_ShadowRun run, int profileId) async {
    try {
      await debugShadowStage?.call('judge');
      final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingleOrNull();
      run.verdict = _ledger.judge(run.ticket,
          epoch: _generation,
          sourceKey: p == null ? null : _sourceKey(p, _viaProxyOf(p, run.currentProxy)),
          revision: await catalogRevision(db));
    } catch (e) {
      run.error ??= 'judge: ${e.runtimeType}';
    }
  }

  void _recordShadow(_ShadowRun run, Object? error) {
    _shadows.add(run.finish(switch (error) {
      null => OldRefreshOutcome.committed,
      StaleRefreshException() => OldRefreshOutcome.stale,
      ProfileRejected() => OldRefreshOutcome.rejected,
      FetchException() => OldRefreshOutcome.fetchFailed,
      _ => OldRefreshOutcome.failed,
    }));
    if (_shadows.length > 50) _shadows.removeAt(0);
  }

  /// Matches [incoming] against the stored subscription nodes of
  /// [profileId] (SPEC §3.5).
  Future<UpdatePlan> _planRefresh(int profileId, List<ProxyMap> incoming) async {
    final oldRows = await (db.select(db.nodes)
          ..where((n) => n.ownerProfile.equals(profileId) & n.source.equals('subscription')))
        .get();
    final referenced = await _referencedNodeIds();
    return planUpdate([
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
  Future<void> addToGroup(int profileId, String groupName, int nodeId, {bool head = false}) async {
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
  }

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
  /// [currentProxy] gives the app's proxy ("host:port") as it is now, or
  /// null while there is none; a profile that updates through the proxy
  /// is downloaded through it.
  Future<UpdateReport> refreshSubscription(int profileId, {String? Function()? currentProxy}) async {
    final gen = _generation;
    final snap = await _snapshot(profileId, gen, currentProxy);
    final p = snap.profile ?? (throw StateError('No profile $profileId'));
    final run = snap.run;
    final expectedUrl = p.url;
    try {
      final FetchResult res;
      try {
        res = await fetchSubscription(Uri.parse(expectedUrl!),
            userAgent: p.userAgent ?? uaClashMeta, viaProxy: snap.viaProxy);
        if (_generation != gen) throw const StaleRefreshException();
      } catch (e) {
        if (run != null) _recordShadow(run, e); // ended before the apply
        rethrow;
      }
      final report = await _applyObserved(
        profileId,
        res,
        run,
        expectedGeneration: gen,
        expectedUrl: expectedUrl,
      );
      if (_generation != gen) throw const StaleRefreshException();
      report.borrowerChanges.addAll(await syncBorrowers(profileId));
      return report;
    } on StaleRefreshException {
      rethrow;
    } catch (e) {
      if (_generation != gen) throw const StaleRefreshException();
      final cur = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingleOrNull();
      if (cur == null || cur.kind != 'subscription' || cur.url != expectedUrl) {
        throw const StaleRefreshException();
      }
      final msg = e is FetchException || e is ProfileRejected ? '$e' : redact('$e');
      await (db.update(db.profiles)..where((x) => x.id.equals(profileId)))
          .write(ProfilesCompanion(lastError: Value(msg)));
      rethrow;
    }
  }

  /// Applies downloaded content (SPEC §5.3 + §3.5) in one transaction.
  Future<UpdateReport> applySubscriptionContent(
    int profileId,
    FetchResult res, {
    int? expectedGeneration,
    String? expectedUrl,
  }) async =>
      // M2-CAT-01: a direct apply (a local YAML edit, an import) takes its
      // own ticket here, with no proxy target: nothing is downloaded. A
      // refresh brings the one it took when it started.
      _applyObserved(
          profileId, res, shadowCatalog ? (await _snapshot(profileId, expectedGeneration ?? _generation, null)).run : null,
          expectedGeneration: expectedGeneration, expectedUrl: expectedUrl);

  /// [applySubscriptionContent], recording what the shadow [run] observed.
  Future<UpdateReport> _applyObserved(
    int profileId,
    FetchResult res,
    _ShadowRun? run, {
    int? expectedGeneration,
    String? expectedUrl,
  }) async {
    try {
      final report = await _applySubscriptionContent(profileId, res,
          expectedGeneration: expectedGeneration, expectedUrl: expectedUrl, shadow: run);
      if (run != null) _recordShadow(run, null);
      return report;
    } catch (e) {
      if (run != null) _recordShadow(run, e);
      rethrow;
    }
  }

  Future<UpdateReport> _applySubscriptionContent(
    int profileId,
    FetchResult res, {
    int? expectedGeneration,
    String? expectedUrl,
    _ShadowRun? shadow,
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
    if (shadow != null) await _shadowPreflight(shadow, profileId, incoming);

    String? prevRawRel;
    try {
      await db.transaction(() async {
        if (shadow != null) await _shadowJudge(shadow, profileId);
        if (expectedGeneration != null && _generation != expectedGeneration) {
          throw const StaleRefreshException();
        }
        final p0 = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingleOrNull();
        if (p0 == null ||
            (expectedUrl != null && (p0.kind != 'subscription' || p0.url != expectedUrl))) {
          throw const StaleRefreshException();
        }
        prevRawRel = p0.rawRelPath;
      // ---- nodes (SPEC §3.5)
      final plan = await _planRefresh(profileId, incoming);

      final idByName = <String, int>{};
      // M2-ENG-01: a node now only Xray can run moves to Xray only when the
      // user left the engine to MimoX; a manual choice stays, and engineRun
      // says why it cannot run.
      final matchedIds = [for (final m in plan.matched.values) m.$1];
      final engineOf = {
        for (final n in await (db.select(db.nodes)..where((n) => n.id.isIn(matchedIds))).get()) n.id: n.engine,
      };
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
          engine: xo && isAutoChoice(engineOf[id]!) ? const Value(engineAutoXray) : const Value.absent(),
          stale: const Value(false),
          needsReview: const Value(false),
          sortOrder: Value(e.key),
        ));
        idByName[p['name'] as String] = id;
      }
      final insertedIds = <int, int>{};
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
        insertedIds[i] = id;
      }
      shadow?.actual = IdentityPlan.of(plan, insertedIds);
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

      // ---- SPEC §3.5: the new data must still produce a usable config.
      // A content check (M2-ENG-01): the user's engine choices and whether
      // the Xray plugin is installed decide the deployment, not the data.
      final candidate = gen.generateConfig(await buildGenInput(profileId, engineChoice: false));
      if (!candidate.ok) {
        throw ProfileRejected([for (final e in candidate.errors) '$e']);
      }
      final v = validator;
      if (v != null) {
        final err = await v(candidate.yaml!);
        // The core reports a missing plugin only after the config passed.
        if (err != null && CoreFailure.parse(err)?.code != EngineIssueCode.pluginMissing) {
          throw ProfileRejected([tr('内核校验失败：{0}', [err])]);
        }
      }
      report.warnings.addAll(candidate.warnings.map((w) => '$w'));
      });
    } catch (_) {
      try {
        if (await rawFile.exists()) await rawFile.delete();
      } catch (_) {}
      rethrow;
    }

    if (prevRawRel != null && prevRawRel != rawRel) {
      try {
        final oldRaw = File('${dataDir.path}/$prevRawRel');
        if (await oldRaw.exists()) await oldRaw.delete();
      } catch (_) {}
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
  Future<void> removeLibraryPick(int nodeId) =>
      (db.delete(db.libraryPicks)..where((p) => p.nodeId.equals(nodeId))).go();

  /// docs/M3.3.md R6: run the library with one own node only (null = all).
  Future<void> setSolo(int libraryId, int? nodeId) => (db.update(db.profiles)..where((p) => p.id.equals(libraryId)))
      .write(ProfilesCompanion(soloNode: Value(nodeId)));

  /// New order of nodes within one list (a subscription or the own nodes).
  Future<void> reorderNodes(List<int> ids) => db.transaction(() async {
        for (final (i, id) in ids.indexed) {
          await (db.update(db.nodes)..where((n) => n.id.equals(id))).write(NodesCompanion(sortOrder: Value(i)));
        }
      });

  /// Replaces the library's members, in order (M3.4: own nodes included).
  Future<void> setLibraryPicks(List<int> nodeIds) => db.transaction(() async {
        await db.delete(db.libraryPicks).go();
        for (final (i, id) in nodeIds.indexed) {
          await db.into(db.libraryPicks).insert(LibraryPicksCompanion.insert(nodeId: Value(id), sortOrder: Value(i)));
        }
      });

  // ================================================================ generation input

  /// [n] as the generator gets it: on mihomo, on the Xray plugin, or
  /// refused with the reason (M2-ENG-01). [engineChoice] false places it
  /// where it can run regardless of the user's choice: the content check of
  /// a subscription refresh asks whether the new data is usable, and an
  /// engine the user locked is a deployment question.
  gen.GenNode _genNode(Node n, {required bool xrayPlugin, required bool engineChoice}) {
    final run = engineRun(engineChoice ? n : n.copyWith(engine: engineAuto), xrayPlugin: xrayPlugin);
    return gen.GenNode(
      id: n.id,
      spec: effectiveSpec(n),
      displayName: n.remark ?? n.upstreamName,
      stale: n.stale,
      xray: run is OnXray ? run.outbound : null,
      unavailable: run is EngineBlocked ? run.issue : null,
      configKey: nodeConfigKey(n),
    );
  }

  /// The outbound the Xray plugin runs for [n], or null when it does not.
  /// The user's edits to a subscription node apply to Xray too: its outbound
  /// is rebuilt from the edited spec when that fits Xray without loss;
  /// otherwise the subscription's outbound runs as it is.
  XrayOutbound? xrayToRun(Node n) => switch (engineRun(n)) {
        OnXray(:final outbound) => outbound,
        _ => null,
      };

  /// Assembles layers ① ② ③ of SPEC §3.9 for a profile. [xrayPlugin] false:
  /// the core reported the plugin missing, so no node is placed on it
  /// ([engineRun]); [engineChoice] see [_genNode].
  Future<gen.GenInput> buildGenInput(int profileId,
      {gen.ManagedSettings managed = const gen.ManagedSettings(),
      bool xrayPlugin = true,
      bool engineChoice = true}) async {
    gen.GenNode genNode(Node n) => _genNode(n, xrayPlugin: xrayPlugin, engineChoice: engineChoice);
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
    var frontier = [for (final n in included) genNode(n)];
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
          next.add(genNode(match));
        }
      }
      frontier = next;
    }
    final nodes = [for (final n in included) genNode(n)];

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
        final out = borrow(skel, [for (final n in own) genNode(n)], map);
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
      final tpl = buildTemplate(t, [for (final n in own) genNode(n)]);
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
      });

  /// Changes one group of the map (the "组映射" page). `pick` needs nodes.
  Future<void> setBorrowEntry(int profileId, String groupName, BorrowMode mode, {List<int> nodeIds = const []}) async {
    if (mode == BorrowMode.pick && nodeIds.isEmpty) throw StateError(tr('「{0}」至少要选一个节点', [groupName]));
    await (db.update(db.borrowGroupMap)
          ..where((m) => m.profileId.equals(profileId) & m.groupName.equals(groupName)))
        .write(BorrowGroupMapCompanion(
      mode: Value(mode.id),
      memberIdsJson: Value(mode == BorrowMode.pick ? jsonEncode(nodeIds) : null),
      userSet: const Value(true),
    ));
  }

  /// Puts one group back to automatic inference.
  Future<void> resetBorrowEntry(int profileId, String groupName) async {
    final p = await (db.select(db.profiles)..where((x) => x.id.equals(profileId))).getSingle();
    final lenderId = int.parse(p.ruleSource!.substring(7));
    final inferred = inferModes(await lenderSkeleton(lenderId));
    await (db.update(db.borrowGroupMap)
          ..where((m) => m.profileId.equals(profileId) & m.groupName.equals(groupName)))
        .write(BorrowGroupMapCompanion(
      mode: Value((inferred[groupName] ?? BorrowMode.followMain).id),
      memberIdsJson: const Value(null),
      userSet: const Value(false),
    ));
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
  Future<void> setEngine(int id, String engine) =>
      (db.update(db.nodes)..where((n) => n.id.equals(id))).write(NodesCompanion(engine: Value(engine)));

  /// SPEC §3.10: an Xray-only library node is edited as its outbound JSON.
  /// A node mihomo can also run keeps its mihomo spec; this replaces only
  /// what the plugin runs.
  Future<void> saveXrayOutbound(int id, XrayOutbound o) async {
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
  }

  Future<void> setRemark(int id, String? remark) => db.transaction(() async {
        final existing = await node(id);
        final nextRemark = (remark == null || remark.trim().isEmpty) ? null : remark.trim();
        await (db.update(db.nodes)..where((n) => n.id.equals(id)))
            .write(NodesCompanion(remark: Value(nextRemark)));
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
  Future<void> saveNodeSpec(int id, ProxyMap edited) async {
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
  }

  /// "还原为订阅原始值".
  Future<void> clearPatch(int id) =>
      (db.update(db.nodes)..where((n) => n.id.equals(id))).write(const NodesCompanion(userPatch: Value(null)));

  /// Deletes nodes and every reference to them (selections, additions, picks).
  Future<void> deleteNodes(List<int> ids) => db.transaction(() async {
        if (ids.isEmpty) return;
        final refs = {for (final id in ids) jsonEncode(NodeRef(id).toJson())};
        await (db.delete(db.groupAdditions)..where((a) => a.member.isIn(refs))).go();
        await (db.delete(db.selections)..where((s) => s.member.isIn(refs))).go();
        await (db.delete(db.nodes)..where((n) => n.id.isIn(ids))).go();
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
      });

  /// Keeps a needs_review node as it is (stays stale, no longer flagged).
  Future<void> keepNode(int id) =>
      (db.update(db.nodes)..where((n) => n.id.equals(id))).write(const NodesCompanion(needsReview: Value(false)));

  // ================================================================ subscription settings (F-PRO-2/3/4)

  Future<void> updateProfileSettings(int id,
      {String? name, String? url, String? userAgent, bool? autoUpdate, int? intervalMin, bool? useProxy}) {
    return (db.update(db.profiles)..where((x) => x.id.equals(id))).write(ProfilesCompanion(
      name: name == null ? const Value.absent() : Value(name),
      url: url == null ? const Value.absent() : Value(url),
      userAgent: userAgent == null ? const Value.absent() : Value(userAgent),
      autoUpdate: autoUpdate == null ? const Value.absent() : Value(autoUpdate),
      updateIntervalMin: intervalMin == null ? const Value.absent() : Value(intervalMin),
      useProxyUpdate: useProxy == null ? const Value.absent() : Value(useProxy),
    ));
  }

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

bool isAutoEngine(Node n) => isAutoChoice(n.engine);

/// An engine value that leaves the choice to MimoX (`auto`, `auto:xray`).
bool isAutoChoice(String engine) => engine.startsWith('auto');

/// True when the Xray plugin runs this node (SPEC §6.4).
bool runsOnXray(Node n) => engineRun(n) is OnXray;

/// How a node runs (M2-ENG-01): on mihomo, on the Xray plugin, or nowhere.
sealed class EngineRun {
  const EngineRun();
}

class OnMihomo extends EngineRun {
  const OnMihomo();
}

class OnXray extends EngineRun {
  const OnXray(this.outbound);
  final XrayOutbound outbound;
}

class EngineBlocked extends EngineRun {
  const EngineBlocked(this.issue);
  final EngineIssue issue;
}

/// Where [n] runs. Joins its static capability (a mihomo spec; an Xray
/// outbound that matches the user's edits, [_xrayForEdits]), the runtime
/// availability of the plugin ([xrayPlugin] false once the core reported it
/// missing) and the user's choice. Only the auto engines choose: `mihomo`
/// and `xray` run there or are refused, never moved to the other engine.
EngineRun engineRun(Node n, {bool xrayPlugin = true}) {
  final xray = _xrayForEdits(n);
  final mihomo = n.mihomoSpec != null;
  final usable = {if (mihomo) Backend.mihomo, if (xray != null && xrayPlugin) Backend.xray};
  EngineBlocked refused(Backend b, EngineIssueCode code, {EngineStage stage = EngineStage.static, String? field}) =>
      EngineBlocked(EngineIssue(backend: b, stage: stage, code: code, nodeId: n.id, field: field, usable: usable));
  EngineRun onXray(XrayOutbound x) =>
      xrayPlugin ? OnXray(x) : refused(Backend.xray, EngineIssueCode.pluginMissing, stage: EngineStage.preflight);
  switch (n.engine) {
    case 'mihomo':
      return mihomo ? const OnMihomo() : refused(Backend.mihomo, EngineIssueCode.engineUnsupported);
    case 'xray':
      return xray == null
          ? refused(Backend.xray, EngineIssueCode.engineUnsupported, field: _xrayRefusedField(n))
          : onXray(xray);
  }
  // auto, auto:xray (an unknown value prefers mihomo, as it always did).
  if (xray != null) {
    final prefersXray = switch (n.engine) {
      engineAutoXray => true,
      engineAuto => xrayPreferred(xrayOf(n)!),
      _ => false,
    };
    if (!mihomo) return onXray(xray);
    if (prefersXray && xrayPlugin) return OnXray(xray);
  }
  return const OnMihomo();
}

/// The fields of [n] that keep Xray from running it as edited (a front
/// proxy, or the edited keys Xray has no counterpart for); null when it
/// never had an Xray outbound. Field names only, never values.
String? _xrayRefusedField(Node n) {
  if (n.xrayOutbound == null || n.mihomoSpec == null) return null;
  final base = Map<String, Object?>.from(jsonDecode(n.mihomoSpec!) as Map);
  final edited = n.userPatch == null
      ? base
      : mergePatch(base, Map<String, Object?>.from(jsonDecode(n.userPatch!) as Map));
  if (hasDialerProxy(edited)) return 'dialer-proxy';
  final changed = [
    for (final k in {...base.keys, ...edited.keys})
      if (!_xrayNeutralKeys.contains(k) && canonicalJson(base[k]) != canonicalJson(edited[k])) k,
  ]..sort();
  return changed.isEmpty ? null : changed.join(', ');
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

/// M2-CAT-01: what the shadow observed during one refresh, filled in as the
/// refresh goes (observation only).
class _ShadowRun {
  _ShadowRun(this.ticket, this.currentProxy);
  final RefreshTicket ticket;

  /// Where the judgement reads the proxy target again.
  final String? Function()? currentProxy;
  RefreshVerdict? verdict;
  IdentityPlan? preflight, actual;
  String? error;

  RefreshShadow finish(OldRefreshOutcome old) => RefreshShadow(
      ticket: ticket, verdict: verdict, old: old, preflight: preflight, actual: actual, error: error);
}

/// What a deployment of node [n] runs: the stored fields its proxy and its
/// backend are generated from (not its favourite, hidden or order flags).
/// Equal keys, the same proxy on the same backend. Taken from the row the
/// generator input is built from ([gen.GenNode.configKey]), so a deployment
/// knows what it runs without reading the database again.
gen.NodeConfigKey nodeConfigKey(Node n) =>
    gen.NodeConfigKey((n.type, n.upstreamName, n.engine, n.mihomoSpec, n.xrayOutbound, n.userPatch));
