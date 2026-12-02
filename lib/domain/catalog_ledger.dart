/// M2-CAT-01 (data contract §2, concurrent refresh; D1: DATA-01, DATA-02):
/// the commit rule a subscription refresh will follow, judged next to the
/// existing refresh transaction without changing it.
///
/// A refresh reserves its sequence number the moment it is accepted, then
/// reads one snapshot of its source and the catalog and activates its
/// ticket from it: the catalog epoch, a keyed digest of the request
/// (never the URL itself, including the proxy the request goes through)
/// and the catalog revision. At commit time the
/// ticket is judged against the catalog as it is then. The existing
/// transaction still decides what is written; a [RefreshShadow] records
/// where the two differ.
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'node_identity.dart';

/// What a refresh saw when it started. Holds no request data: the source
/// is a keyed digest that cannot be turned back into the URL.
class RefreshTicket {
  const RefreshTicket({
    required this.source,
    required this.seq,
    required this.epoch,
    required this.sourceKey,
    required this.revision,
  });

  /// Profile id of the subscription.
  final int source;

  /// The refresh sequence number, in the order refreshes were accepted
  /// (later is newer; numbers may skip).
  final int seq;

  /// Catalog epoch when the refresh was accepted (bumped by a backup restore).
  final int epoch;

  /// [CatalogLedger.sourceKey] of the request.
  final String sourceKey;

  /// Catalog revision of the snapshot the request was read from.
  final String revision;
}

enum RefreshVerdict {
  /// Nothing moved: commit the prepared result.
  commit,

  /// The catalog changed (an edit, another source's refresh): commit only
  /// after matching again from the new snapshot.
  revalidate,

  /// A newer refresh of the same source was accepted: never commit.
  superseded,

  /// The source was deleted, changed kind, or its URL, request options or
  /// proxy target changed: never commit.
  sourceChanged,

  /// A backup restore replaced the catalog: never commit.
  staleEpoch;

  /// Whether a refresh may commit (after revalidating for [revalidate]).
  bool get mayCommit => this == commit || this == revalidate;
}

/// Refresh sequence numbers per source, and the commit rule.
class CatalogLedger {
  /// A key that lives as long as the process: source keys compare within
  /// one run and mean nothing outside it.
  final _key = Hmac(sha256, [
    for (var i = 0; i < 32; i++) Random.secure().nextInt(256),
  ]);
  final _reserved = <int, int>{};
  final _latest = <int, int>{};

  /// The keyed digest of what a refresh of a source requests: its
  /// settings and [viaProxy], the proxy the request goes through (null:
  /// direct). Tickets and the source at commit time use this one rule.
  String sourceKey({
    required String kind,
    required String? url,
    required String userAgent,
    required bool useProxyUpdate,
    required String? viaProxy,
  }) => _key
      .convert(
        utf8.encode(
          jsonEncode([kind, url, userAgent, useProxyUpdate, viaProxy]),
        ),
      )
      .toString();

  /// The newest active sequence number of [source] (0: none yet).
  int latest(int source) => _latest[source] ?? 0;

  /// Reserves the next sequence number of [source] when a refresh is
  /// accepted, before anything asynchronous. It supersedes nothing until
  /// [activate]d: a refresh whose snapshot failed never displaces another.
  int reserve(int source) => _reserved[source] = (_reserved[source] ?? 0) + 1;

  /// Activates the ticket of a reserved [seq]; from now on every ticket of
  /// [source] with a lower number is superseded.
  RefreshTicket activate(
    int source,
    int seq, {
    required int epoch,
    required String sourceKey,
    required String revision,
  }) {
    _latest[source] = max(latest(source), seq);
    return RefreshTicket(
      source: source,
      seq: seq,
      epoch: epoch,
      sourceKey: sourceKey,
      revision: revision,
    );
  }

  /// The commit rule, checked in this order: epoch, source, sequence,
  /// revision. [sourceKey] is null when the source no longer exists.
  RefreshVerdict judge(
    RefreshTicket t, {
    required int epoch,
    required String? sourceKey,
    required String revision,
  }) {
    if (epoch != t.epoch) return RefreshVerdict.staleEpoch;
    if (sourceKey != t.sourceKey) return RefreshVerdict.sourceChanged;
    if (t.seq != latest(t.source)) return RefreshVerdict.superseded;
    if (revision != t.revision) return RefreshVerdict.revalidate;
    return RefreshVerdict.commit;
  }
}

/// What the existing refresh transaction did.
enum OldRefreshOutcome {
  /// Wrote the new nodes, groups, rules and raw file pointer.
  committed,

  /// Refused as stale (epoch or URL) before writing.
  stale,

  /// Refused the content (parse, static checks, core validation).
  rejected,

  /// The download failed.
  fetchFailed,

  /// Failed otherwise (database error, ...).
  failed,
}

/// Node identities a refresh assigns: incoming index → node id for matched
/// and inserted entries, and the stored ids it deletes, keeps stale or
/// marks for review. Immutable: it holds unmodifiable copies of what it was
/// built from, so a recorded plan never changes afterwards.
class IdentityPlan {
  IdentityPlan({
    required Map<int, int> matched,
    required Map<int, int> inserted,
    required Iterable<int> deleted,
    required Iterable<int> stale,
    required Iterable<int> needsReview,
  }) : matched = Map.unmodifiable(matched),
       inserted = Map.unmodifiable(inserted),
       deleted = List.unmodifiable(deleted),
       stale = List.unmodifiable(stale),
       needsReview = List.unmodifiable(needsReview);

  /// The identities of [plan], with the ids its inserts got (or would get).
  IdentityPlan.of(UpdatePlan plan, Map<int, int> inserted)
    : this(
        matched: {for (final e in plan.matched.entries) e.key: e.value.$1},
        inserted: inserted,
        deleted: plan.deletes,
        stale: plan.stale,
        needsReview: plan.needsReview,
      );

  final Map<int, int> matched;
  final Map<int, int> inserted;
  final List<int> deleted;
  final List<int> stale;
  final List<int> needsReview;

  /// Where [other] differs (names of parts and indices; no node data).
  List<String> diff(IdentityPlan other) {
    final out = <String>[];
    void map(String name, Map<int, int> a, Map<int, int> b) {
      for (final k in {...a.keys, ...b.keys}.toList()..sort()) {
        if (a[k] != b[k]) out.add('$name[$k]');
      }
    }

    void set(String name, List<int> a, List<int> b) {
      final sa = a.toSet(), sb = b.toSet();
      if (sa.length != sb.length || !sa.containsAll(sb)) out.add(name);
    }

    map('matched', matched, other.matched);
    map('inserted', inserted, other.inserted);
    set('deleted', deleted, other.deleted);
    set('stale', stale, other.stale);
    set('needsReview', needsReview, other.needsReview);
    return out;
  }
}

/// How far a shadow record got.
enum ShadowStatus {
  /// Judged, and the old path did what the rule says.
  agreed,

  /// Judged, and the old path did something else.
  differed,

  /// The refresh ended before the rule was judged (e.g. the download
  /// failed): nothing was compared.
  notReached,

  /// A shadow stage failed: nothing can be concluded.
  failed,
}

/// One refresh, judged by the new rule next to what the old transaction did.
class RefreshShadow {
  RefreshShadow({
    required this.ticket,
    required this.verdict,
    required this.old,
    this.preflight,
    this.actual,
    this.error,
  });

  final RefreshTicket ticket;

  /// The new rule at the moment the old transaction started (null: not
  /// reached).
  final RefreshVerdict? verdict;
  final OldRefreshOutcome old;

  /// Identities predicted from a read snapshot outside the write
  /// transaction, and the ones the old transaction assigned.
  final IdentityPlan? preflight;
  final IdentityPlan? actual;

  /// The shadow stage that failed (never affects the refresh).
  final String? error;

  /// Differences between the predicted and the assigned identities.
  List<String> get identityDifferences =>
      preflight == null || actual == null ? const [] : preflight!.diff(actual!);

  /// The old transaction committed what the new rule refuses.
  bool get staleCommitted =>
      old == OldRefreshOutcome.committed &&
      verdict != null &&
      !verdict!.mayCommit;

  /// The old transaction refused as stale what the new rule would commit.
  bool get validRefused =>
      old == OldRefreshOutcome.stale && verdict != null && verdict!.mayCommit;

  /// Nothing moved, yet the prediction from the snapshot missed.
  bool get preflightMissed =>
      verdict == RefreshVerdict.commit &&
      old == OldRefreshOutcome.committed &&
      identityDifferences.isNotEmpty;

  ShadowStatus get status {
    if (error != null) return ShadowStatus.failed;
    if (verdict == null) return ShadowStatus.notReached;
    if (staleCommitted || validRefused || preflightMissed) {
      return ShadowStatus.differed;
    }
    return ShadowStatus.agreed;
  }

  @override
  String toString() {
    final head =
        'refresh ${ticket.source}#${ticket.seq}: old ${old.name}, rule ${verdict?.name ?? 'not reached'}';
    return switch (status) {
      ShadowStatus.agreed => '$head (agreed)',
      ShadowStatus.notReached => '$head (not compared)',
      ShadowStatus.failed => '$head (shadow failed: $error)',
      ShadowStatus.differed =>
        '$head; differs: ${[if (staleCommitted) 'the old path committed a refresh the rule refuses', if (validRefused) 'the old path refused a refresh the rule accepts', if (preflightMissed) 'identities predicted from the snapshot: ${identityDifferences.join(', ')}'].join('; ')}',
    };
  }
}
