/// M2-CAT-01 (data contract §2, concurrent refresh; D1: DATA-01, DATA-02):
/// the commit rule a subscription refresh will follow, judged next to the
/// existing refresh transaction without changing it.
///
/// A refresh takes a ticket when it starts: the source's next refresh
/// sequence number, with the URL, the request options, the catalog epoch
/// and the catalog revision it saw. At commit time the ticket is judged
/// against the catalog as it is then. The existing transaction still
/// decides what is written; a [RefreshShadow] records where the two differ.
library;

import 'node_identity.dart';

/// What a refresh saw when it started.
class RefreshTicket {
  const RefreshTicket({
    required this.source,
    required this.seq,
    required this.epoch,
    required this.kind,
    required this.url,
    required this.options,
    required this.revision,
  });

  /// Profile id of the subscription.
  final int source;

  /// The source's refresh sequence number (1, 2, ...): later is newer.
  final int seq;

  /// Catalog epoch (bumped by a backup restore).
  final int epoch;

  /// The source's kind ('subscription', 'local', ...).
  final String kind;

  /// The URL it downloads (kept for the comparison, never reported).
  final String? url;

  /// Digest of the request options (user agent, update through the proxy).
  final String options;

  /// Catalog revision when it started.
  final String revision;
}

/// The source as it is when a refresh wants to commit.
class SourceNow {
  const SourceNow({
    required this.exists,
    this.kind = '',
    this.url,
    this.options = '',
  });
  final bool exists;
  final String kind;
  final String? url;
  final String options;
}

enum RefreshVerdict {
  /// Nothing moved: commit the prepared result.
  commit,

  /// The catalog changed (an edit, another source's refresh): commit only
  /// after matching again from the new snapshot.
  revalidate,

  /// A newer refresh of the same source was accepted: never commit.
  superseded,

  /// The source was deleted, changed kind, or its URL or request options
  /// changed: never commit.
  sourceChanged,

  /// A backup restore replaced the catalog: never commit.
  staleEpoch;

  /// Whether a refresh may commit (after revalidating for [revalidate]).
  bool get mayCommit => this == commit || this == revalidate;
}

/// Refresh sequence numbers per source, and the commit rule.
class CatalogLedger {
  final _latest = <int, int>{};

  /// The newest sequence number issued for [source] (0: none yet).
  int latest(int source) => _latest[source] ?? 0;

  /// Issues the next ticket of [source]; from now on every older ticket of
  /// [source] is superseded.
  RefreshTicket request(
    int source, {
    required int epoch,
    required String kind,
    required String? url,
    required String options,
    required String revision,
  }) {
    final seq = (_latest[source] ?? 0) + 1;
    _latest[source] = seq;
    return RefreshTicket(
      source: source,
      seq: seq,
      epoch: epoch,
      kind: kind,
      url: url,
      options: options,
      revision: revision,
    );
  }

  /// The commit rule, checked in this order: epoch, source, sequence,
  /// revision.
  RefreshVerdict judge(
    RefreshTicket t, {
    required int epoch,
    required SourceNow source,
    required String revision,
  }) {
    if (epoch != t.epoch) return RefreshVerdict.staleEpoch;
    if (!source.exists ||
        source.kind != t.kind ||
        source.url != t.url ||
        source.options != t.options) {
      return RefreshVerdict.sourceChanged;
    }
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
/// marks for review.
class IdentityPlan {
  IdentityPlan({
    required this.matched,
    required this.inserted,
    required this.deleted,
    required this.stale,
    required this.needsReview,
  });

  /// The identities of [plan], with the ids its inserts got (or would get).
  IdentityPlan.of(UpdatePlan plan, this.inserted)
    : matched = {for (final e in plan.matched.entries) e.key: e.value.$1},
      deleted = plan.deletes,
      stale = plan.stale,
      needsReview = plan.needsReview.toList();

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

  /// The new rule at the moment the old transaction started (null: the
  /// refresh ended before reaching it, e.g. the download failed).
  final RefreshVerdict? verdict;
  final OldRefreshOutcome old;

  /// Identities predicted from a read snapshot outside the write
  /// transaction, and the ones the old transaction assigned.
  final IdentityPlan? preflight;
  final IdentityPlan? actual;

  /// The shadow itself failed (never affects the refresh).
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

  bool get agrees =>
      error == null && !staleCommitted && !validRefused && !preflightMissed;

  @override
  String toString() {
    final head =
        'refresh ${ticket.source}#${ticket.seq}: old ${old.name}, rule ${verdict?.name ?? 'not reached'}';
    if (agrees) return '$head (agrees)';
    return '$head; differs: ${[if (error != null) error, if (staleCommitted) 'the old path committed a refresh the rule refuses', if (validRefused) 'the old path refused a refresh the rule accepts', if (preflightMissed) 'identities predicted from the snapshot: ${identityDifferences.join(', ')}'].join('; ')}';
  }
}
