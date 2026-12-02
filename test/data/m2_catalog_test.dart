// M2-CAT-01 (data contract §2; D1: DATA-01, DATA-02). Refreshes run
// through the real entries (ProfileRepo.refreshSubscription against a
// local HTTP server, AppState.updateSubscription / runAutoUpdate); the new
// commit rule is judged next to the existing transaction, which still
// decides what is written. Identity fixtures assert ids, patches, order,
// fixed selections and the user's engine. Synthetic data only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/catalog_revision.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/catalog_ledger.dart';
import 'package:mimox/domain/member_ref.dart';

import '../app/support/m1_fakes.dart';

/// A subscription server whose every request waits until the test answers.
class SubServer {
  SubServer._(this.server);
  final HttpServer server;
  final _waiting = StreamController<(HttpRequest, Completer<String>)>();
  late final _queue = StreamIterator(_waiting.stream);
  final userAgents = <String>[];

  static Future<SubServer> start() async {
    final s = SubServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    s.server.listen((req) async {
      s.userAgents.add(req.headers.value(HttpHeaders.userAgentHeader) ?? '');
      final answer = Completer<String>();
      s._waiting.add((req, answer));
      final body = await answer.future;
      req.response.write(body);
      await req.response.close();
    });
    addTearDown(() => s.server.close(force: true));
    return s;
  }

  String get url => 'http://127.0.0.1:${server.port}/sub';

  /// The next request that arrives; answer it with its completer.
  Future<Completer<String>> next() async {
    expect(
      await _queue.moveNext().timeout(const Duration(seconds: 10)),
      isTrue,
    );
    return _queue.current.$2;
  }
}

String sub(List<String> proxies, {List<String> group = const []}) =>
    '''
proxies:
${proxies.map((p) => '  - $p').join('\n')}
proxy-groups:
  - {name: Proxy, type: select, proxies: [${group.join(', ')}]}
rules:
  - MATCH,Proxy
''';

String trojan(String name, String server, {String password = 'p'}) =>
    '{name: $name, type: trojan, server: $server, port: 443, password: $password}';

Future<(AppDb, ProfileRepo)> openRepo() async {
  HttpOverrides.global = null;
  final dir = await Directory.systemTemp.createTemp('mimox-m2cat-');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
  final db = AppDb(NativeDatabase.memory());
  addTearDown(db.close);
  return (db, ProfileRepo(db, dir));
}

Future<Profile> profile(AppDb db, int id) =>
    (db.select(db.profiles)..where((p) => p.id.equals(id))).getSingle();

RefreshShadow shadowOf(ProfileRepo repo, int source, int seq) => repo
    .refreshShadows
    .singleWhere((s) => s.ticket.source == source && s.ticket.seq == seq);

final a1 = trojan('A1', 'a1.example.com');
final a2 = trojan('A2', 'a2.example.com');
final b1 = trojan('B1', 'b1.example.com');

void main() {
  group('DATA-01: concurrent refreshes of one source', () {
    test('B commits first, the older A returns last: the old path commits A, the rule refuses it', () async {
      final (db, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');

      final refreshA = repo.refreshSubscription(id);
      final answerA = await server.next();
      final refreshB = repo.refreshSubscription(id);
      (await server.next()).complete(sub([b1], group: ['B1']));
      await refreshB;
      expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['B1']);
      final rawB = (await profile(db, id)).rawRelPath!;

      answerA.complete(sub([a1], group: ['A1']));
      await refreshA;

      final b = shadowOf(repo, id, 2);
      expect(
        b.verdict,
        RefreshVerdict.commit,
        reason: 'A had not committed yet: nothing moved under B',
      );
      expect(b.old, OldRefreshOutcome.committed);
      expect(b.agrees, isTrue, reason: '$b');

      final a = shadowOf(repo, id, 1);
      expect(a.verdict, RefreshVerdict.superseded);
      expect(
        a.old,
        OldRefreshOutcome.committed,
        reason: 'what the existing transaction does today',
      );
      expect(a.staleCommitted, isTrue);
      expect(a.agrees, isFalse);
      expect(
        '$a',
        contains('the old path committed a refresh the rule refuses'),
      );
      expect(
        '$a',
        isNot(contains('127.0.0.1')),
        reason: 'no source URL in the record',
      );

      // The raw file pointer follows the commit: the nodes and the raw text
      // come from the same refresh, and the replaced file is gone.
      final p = await profile(db, id);
      expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
      expect(
        await File('${repo.dataDir.path}/${p.rawRelPath}').readAsString(),
        contains('A1'),
      );
      expect(await File('${repo.dataDir.path}/$rawB').exists(), isFalse);
      expect(await Directory('${repo.dataDir.path}/raw').list().length, 1);
    });

    test(
      'the URL changes during the download: both refuse; nothing written',
      () async {
        final (db, repo) = await openRepo();
        final server = await SubServer.start();
        final id = await repo.createSubscription(url: server.url, name: 'S');
        final first = repo.refreshSubscription(id);
        (await server.next()).complete(sub([a1], group: ['A1']));
        await first;
        final before = (await profile(db, id)).rawRelPath;

        final refresh = repo.refreshSubscription(id);
        final answer = await server.next();
        await repo.updateProfileSettings(id, url: '${server.url}?moved');
        answer.complete(sub([b1], group: ['B1']));
        await expectLater(refresh, throwsA(isA<StaleRefreshException>()));

        final s = shadowOf(repo, id, 2);
        expect(s.verdict, RefreshVerdict.sourceChanged);
        expect(s.old, OldRefreshOutcome.stale);
        expect(s.agrees, isTrue, reason: '$s');
        expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
        expect((await profile(db, id)).rawRelPath, before);
      },
    );

    test('the request options change during the download: the old path commits, the rule refuses', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      final refresh = repo.refreshSubscription(id);
      final answer = await server.next();
      await repo.updateProfileSettings(id, userAgent: 'other-agent/1.0');
      answer.complete(sub([a1], group: ['A1']));
      await refresh;
      final s = shadowOf(repo, id, 1);
      expect(s.verdict, RefreshVerdict.sourceChanged);
      expect(
        s.staleCommitted,
        isTrue,
        reason: 'fetched with the old user agent',
      );
    });

    test('a backup restore during the download: both refuse', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      final refresh = repo.refreshSubscription(id);
      final answer = await server.next();
      repo.invalidateInFlight();
      answer.complete(sub([a1], group: ['A1']));
      await expectLater(refresh, throwsA(isA<StaleRefreshException>()));
      final s = shadowOf(repo, id, 1);
      expect(s.old, OldRefreshOutcome.stale);
      expect(s.agrees, isTrue);
      expect(await repo.nodesOf(id), isEmpty);
    });

    test('a user edit during the download: revalidated from the new snapshot; the edit survives', () async {
      final (db, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      final first = repo.refreshSubscription(id);
      (await server.next()).complete(sub([a1, a2], group: ['A1', 'A2']));
      await first;
      final ids = {
        for (final n in await repo.nodesOf(id)) n.upstreamName: n.id,
      };

      final refresh = repo.refreshSubscription(id);
      final answer = await server.next();
      await repo.setRemark(ids['A1']!, 'mine');
      await repo.saveNodeSpec(ids['A2']!, {
        'name': 'A2',
        'type': 'trojan',
        'server': 'a2.example.com',
        'port': 8443,
        'password': 'p',
      });
      answer.complete(sub([a1, a2, b1], group: ['A1', 'A2', 'B1']));
      await refresh;

      final s = shadowOf(repo, id, 2);
      expect(s.verdict, RefreshVerdict.revalidate);
      expect(s.old, OldRefreshOutcome.committed);
      expect(s.agrees, isTrue, reason: '$s');
      final after = {for (final n in await repo.nodesOf(id)) n.upstreamName: n};
      expect(after['A1']!.id, ids['A1']);
      expect(after['A1']!.remark, 'mine');
      expect(after['A2']!.id, ids['A2']);
      expect(
        after['A2']!.userPatch,
        isNotNull,
        reason: 'the edit is not overwritten',
      );
      expect(after.keys, containsAll(['A1', 'A2', 'B1']));
    });

    test('nothing moved: commit, and the identities predicted outside the transaction are the ones assigned', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      final first = repo.refreshSubscription(id);
      (await server.next()).complete(sub([a1], group: ['A1']));
      await first;
      final s1 = shadowOf(repo, id, 1);
      expect(s1.verdict, RefreshVerdict.commit);
      expect(s1.preflight!.inserted, s1.actual!.inserted);
      expect(s1.identityDifferences, isEmpty);

      final second = repo.refreshSubscription(id);
      (await server.next()).complete(
        sub([a1, b1, a2], group: ['A1', 'B1', 'A2']),
      );
      await second;
      final s2 = shadowOf(repo, id, 2);
      expect(s2.verdict, RefreshVerdict.commit);
      expect(s2.actual!.inserted.length, 2);
      expect(
        s2.preflight!.inserted,
        s2.actual!.inserted,
        reason: 'the real ids, from the allocator',
      );
      expect(s2.preflight!.matched, s2.actual!.matched);
      expect(s2.agrees, isTrue, reason: '$s2');
    });

    test(
      'telemetry does not move the revision; a business edit does',
      () async {
        final (db, repo) = await openRepo();
        final id = await repo.createSubscription(
          url: 'https://sub.example.com/x',
          name: 'S',
        );
        await repo.applySubscriptionContent(
          id,
          FetchResult(body: sub([a1], group: ['A1'])),
        );
        final r0 = await catalogRevision(db);
        final nodeId = (await repo.nodesOf(id)).single.id;
        await (db.update(db.nodes)..where((n) => n.id.equals(nodeId))).write(
          const NodesCompanion(lastDelayMs: Value(42), lastTestedAt: Value(1)),
        );
        await (db.update(db.profiles)..where((p) => p.id.equals(id))).write(
          const ProfilesCompanion(
            lastError: Value('x'),
            lastUpdatedAt: Value(5),
          ),
        );
        expect(await catalogRevision(db), r0);
        await repo.setRemark(nodeId, 'r');
        expect(await catalogRevision(db), isNot(r0));
      },
    );

    test('the shadow off: no tickets, no records, the same writes', () async {
      final (_, repo) = await openRepo();
      repo.shadowCatalog = false;
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      final r = repo.refreshSubscription(id);
      (await server.next()).complete(sub([a1], group: ['A1']));
      await r;
      expect(repo.refreshShadows, isEmpty);
      expect(repo.catalogLedger.latest(id), 0);
      expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
    });

    test(
      'a failed download is recorded as such, not as rejected content',
      () async {
        final (_, repo) = await openRepo();
        final server = await SubServer.start();
        final id = await repo.createSubscription(url: server.url, name: 'S');
        final r = repo.refreshSubscription(id);
        (await server.next()).complete('');
        await expectLater(r, throwsA(isA<FetchException>()));
        final s = repo.refreshShadows.single;
        expect(s.old, OldRefreshOutcome.fetchFailed);
        expect(s.verdict, isNull, reason: 'ended before the apply');
        expect(s.agrees, isTrue);
      },
    );

    for (final stage in const ['ticket', 'preflight', 'judge']) {
      test('a failing shadow ($stage) never fails the refresh', () async {
        final (_, repo) = await openRepo();
        final server = await SubServer.start();
        final id = await repo.createSubscription(url: server.url, name: 'S');
        repo.debugShadowFault = (s) {
          if (s == stage) throw StateError('injected: $stage');
        };
        final r = repo.refreshSubscription(id);
        (await server.next()).complete(sub([a1], group: ['A1']));
        final report = await r;
        expect(report.inserted, 1);
        expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
        switch (stage) {
          case 'ticket':
            expect(
              repo.refreshShadows,
              isEmpty,
              reason: 'no ticket, no record',
            );
          case 'preflight':
            final s = repo.refreshShadows.single;
            expect(s.preflight, isNull);
            expect(s.verdict, RefreshVerdict.commit);
            expect(s.error, contains('injected: preflight'));
            expect(
              s.agrees,
              isFalse,
              reason: 'a shadow that could not predict is not a pass',
            );
          case 'judge':
            final s = repo.refreshShadows.single;
            expect(s.error, contains('injected: judge'));
            expect(s.agrees, isFalse);
        }
      });
    }
  });

  test('DATA-01 from the app: a background and a manual refresh of one subscription', () async {
    final server = await SubServer.start();
    final f = await openM1();
    f.state.settings.autoUpdate = true;
    final repo = f.state.repo;
    final id = await repo.createSubscription(url: server.url, name: 'S');

    final auto = f.state.runAutoUpdate();
    final answerAuto = await server.next();
    final manual = f.state.updateSubscription(id);
    (await server.next()).complete(sub([b1], group: ['B1']));
    await manual;
    answerAuto.complete(sub([a1], group: ['A1']));
    await auto;

    final s = shadowOf(repo, id, 1);
    expect(s.verdict, RefreshVerdict.superseded);
    expect(
      s.staleCommitted,
      isTrue,
      reason: 'the background result, older, lands last',
    );
    expect(shadowOf(repo, id, 2).agrees, isTrue);
    expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
  });

  group('DATA-02: identities across refreshes', () {
    Future<(AppDb, ProfileRepo, int)> seeded(String body) async {
      final (db, repo) = await openRepo();
      final id = await repo.createSubscription(
        url: 'https://sub.example.com/x',
        name: 'S',
      );
      await repo.applySubscriptionContent(id, FetchResult(body: body));
      return (db, repo, id);
    }

    Future<Map<String, Node>> byName(ProfileRepo repo, int id) async => {
      for (final n in await repo.nodesOf(id)) n.upstreamName: n,
    };

    test('upstream renames a node and reorders: same id, patch, engine and fixed selection', () async {
      final (db, repo, id) = await seeded(
        sub([a1, a2, b1], group: ['A1', 'A2', 'B1']),
      );
      final before = await byName(repo, id);
      final a2Id = before['A2']!.id;
      await repo.saveNodeSpec(a2Id, {
        'name': 'A2',
        'type': 'trojan',
        'server': 'a2.example.com',
        'port': 443,
        'password': 'p',
        'udp': true,
      });
      await repo.setEngine(a2Id, 'mihomo');
      await repo.saveSelection(id, 'Proxy', NodeRef(a2Id), fixed: true);

      // A2 renamed upstream (same server and credential), now listed first.
      final renamed = trojan('A2 renamed', 'a2.example.com');
      await repo.applySubscriptionContent(
        id,
        FetchResult(
          body: sub([renamed, a1, b1], group: ['A2 renamed', 'A1', 'B1']),
        ),
      );
      final after = await byName(repo, id);
      final n = after['A2 renamed']!;
      expect(n.id, a2Id);
      expect(jsonDecode(n.userPatch!), containsPair('udp', true));
      expect(n.engine, 'mihomo', reason: 'the user\'s engine is kept');
      expect(n.sortOrder, 0, reason: 'the new upstream order');
      expect(after['A1']!.id, before['A1']!.id);
      expect(after['B1']!.id, before['B1']!.id);
      final sel = await (db.select(
        db.selections,
      )..where((s) => s.profileId.equals(id))).getSingle();
      expect(sel.fixed, isTrue);
      expect(
        MemberRef.fromJson(
          Map<String, Object?>.from(jsonDecode(sel.member) as Map),
        ),
        NodeRef(a2Id),
      );
      expect(
        repo.refreshShadows.last.agrees,
        isTrue,
        reason: '${repo.refreshShadows.last}',
      );
    });

    test('the subscription title: a name the user chose stays; an automatic one follows the server', () async {
      final (db, repo) = await openRepo();
      final auto = await repo.createSubscription(
        url: 'https://sub.example.com/x',
      );
      final chosen = await repo.createSubscription(
        url: 'https://sub.example.com/y',
        name: 'Mine',
      );
      for (final id in [auto, chosen]) {
        await repo.applySubscriptionContent(
          id,
          FetchResult(
            body: sub([a1], group: ['A1']),
            fileName: 'Server Title',
          ),
        );
      }
      expect((await profile(db, auto)).name, 'Server Title');
      expect((await profile(db, chosen)).name, 'Mine');
    });

    test('similar nodes that cannot be told apart: kept for review, no user data moves', () async {
      // Two nodes on one server and password, differing only by name; both
      // carry user data. Upstream renames both: neither name nor fingerprint
      // is unique any more.
      final x1 = trojan('X1', 'x.example.com'),
          x2 = trojan('X2', 'x.example.com');
      final (_, repo, id) = await seeded(sub([x1, x2], group: ['X1', 'X2']));
      final before = await byName(repo, id);
      await repo.setRemark(before['X1']!.id, 'first');
      await repo.setRemark(before['X2']!.id, 'second');
      final y1 = trojan('Y1', 'x.example.com'),
          y2 = trojan('Y2', 'x.example.com');
      await repo.applySubscriptionContent(
        id,
        FetchResult(body: sub([y1, y2], group: ['Y1', 'Y2'])),
      );

      final after = await byName(repo, id);
      final x1Now = after['X1']!, x2Now = after['X2']!;
      expect(x1Now.id, before['X1']!.id);
      expect(x2Now.id, before['X2']!.id);
      expect([x1Now.stale, x1Now.needsReview], [true, true]);
      expect([x2Now.stale, x2Now.needsReview], [true, true]);
      expect(x1Now.remark, 'first');
      expect(x2Now.remark, 'second');
      expect(after['Y1']!.remark, isNull, reason: 'no one else\'s user data');
      expect(after['Y2']!.remark, isNull);
      final s = repo.refreshShadows.last;
      expect(s.actual!.needsReview.toSet(), {
        before['X1']!.id,
        before['X2']!.id,
      });
      expect(s.agrees, isTrue, reason: '$s');
    });

    test('a node another profile borrows is delisted: kept stale, its references intact', () async {
      final (db, repo, id) = await seeded(sub([a1, b1], group: ['A1', 'B1']));
      final b1Id = (await byName(repo, id))['B1']!.id;
      final other = await repo.createSubscription(
        url: 'https://sub.example.com/other',
        name: 'Other',
      );
      await repo.applySubscriptionContent(
        other,
        FetchResult(body: sub([a2], group: ['A2'])),
      );
      await repo.addToGroup(other, 'Proxy', b1Id);
      await repo.addLibraryPick(b1Id);

      await repo.applySubscriptionContent(
        id,
        FetchResult(body: sub([a1], group: ['A1'])),
      );
      final n = await repo.node(b1Id);
      expect(n, isNotNull);
      expect(n!.stale, isTrue);
      expect(n.needsReview, isFalse, reason: 'simply gone, not ambiguous');
      final additions = await (db.select(
        db.groupAdditions,
      )..where((a) => a.profileId.equals(other))).get();
      expect(additions.single.member, jsonEncode(NodeRef(b1Id).toJson()));
      expect(repo.refreshShadows.last.actual!.stale, [b1Id]);
      expect(repo.refreshShadows.last.agrees, isTrue);
    });

    test('the same names in two sources: separate ids; a refresh of one never touches the other', () async {
      final (_, repo, first) = await seeded(sub([a1, a2], group: ['A1', 'A2']));
      final second = await repo.createSubscription(
        url: 'https://sub.example.com/second',
        name: 'Second',
      );
      await repo.applySubscriptionContent(
        second,
        FetchResult(body: sub([a1, a2], group: ['A1', 'A2'])),
      );
      final one = await byName(repo, first), two = await byName(repo, second);
      expect(one['A1']!.id, isNot(two['A1']!.id));
      await repo.setRemark(two['A1']!.id, 'second source');

      await repo.applySubscriptionContent(
        first,
        FetchResult(body: sub([a2], group: ['A2'])),
      );
      final twoAfter = await byName(repo, second);
      expect(twoAfter['A1']!.id, two['A1']!.id);
      expect(twoAfter['A1']!.remark, 'second source');
      expect(twoAfter['A1']!.stale, isFalse);
      expect((await byName(repo, first)).keys, ['A2']);
      expect(repo.refreshShadows.last.agrees, isTrue);
    });
  });

  group('CatalogLedger: the rule on its own', () {
    SourceNow at(
      String url, {
      String kind = 'subscription',
      String options = 'o',
    }) => SourceNow(exists: true, kind: kind, url: url, options: options);

    test('checked in order: epoch, source, sequence, revision', () {
      final l = CatalogLedger();
      final t1 = l.request(
        1,
        epoch: 0,
        kind: 'subscription',
        url: 'u',
        options: 'o',
        revision: 'r',
      );
      expect(
        l.judge(t1, epoch: 0, source: at('u'), revision: 'r'),
        RefreshVerdict.commit,
      );
      expect(
        l.judge(t1, epoch: 0, source: at('u'), revision: 'r2'),
        RefreshVerdict.revalidate,
      );
      final t2 = l.request(
        1,
        epoch: 0,
        kind: 'subscription',
        url: 'u',
        options: 'o',
        revision: 'r',
      );
      expect(
        l.judge(t1, epoch: 0, source: at('u'), revision: 'r'),
        RefreshVerdict.superseded,
      );
      expect(
        l.judge(t2, epoch: 0, source: at('u'), revision: 'r'),
        RefreshVerdict.commit,
      );
      expect(
        l.judge(t2, epoch: 0, source: at('v'), revision: 'r'),
        RefreshVerdict.sourceChanged,
      );
      expect(
        l.judge(
          t2,
          epoch: 0,
          source: at('u', options: 'x'),
          revision: 'r',
        ),
        RefreshVerdict.sourceChanged,
      );
      expect(
        l.judge(
          t2,
          epoch: 0,
          source: at('u', kind: 'local'),
          revision: 'r',
        ),
        RefreshVerdict.sourceChanged,
      );
      expect(
        l.judge(
          t2,
          epoch: 0,
          source: const SourceNow(exists: false),
          revision: 'r',
        ),
        RefreshVerdict.sourceChanged,
      );
      expect(
        l.judge(t2, epoch: 1, source: at('v'), revision: 'x'),
        RefreshVerdict.staleEpoch,
      );
      // Sequences are per source.
      final other = l.request(
        2,
        epoch: 0,
        kind: 'subscription',
        url: 'w',
        options: 'o',
        revision: 'r',
      );
      expect(other.seq, 1);
      expect(
        l.judge(t2, epoch: 0, source: at('u'), revision: 'r'),
        RefreshVerdict.commit,
      );
    });

    test('a record agrees unless the two outcomes differ or a prediction missed with nothing moved', () {
      final l = CatalogLedger();
      final t = l.request(
        1,
        epoch: 0,
        kind: 'subscription',
        url: 'u',
        options: 'o',
        revision: 'r',
      );
      IdentityPlan plan(int insertedId) => IdentityPlan(
        matched: const {0: 7},
        inserted: {1: insertedId},
        deleted: const [],
        stale: const [],
        needsReview: const [],
      );
      RefreshShadow r(
        RefreshVerdict? v,
        OldRefreshOutcome o, {
        IdentityPlan? pre,
        IdentityPlan? act,
      }) => RefreshShadow(
        ticket: t,
        verdict: v,
        old: o,
        preflight: pre,
        actual: act,
      );

      expect(
        r(
          RefreshVerdict.commit,
          OldRefreshOutcome.committed,
          pre: plan(9),
          act: plan(9),
        ).agrees,
        isTrue,
      );
      final missed = r(
        RefreshVerdict.commit,
        OldRefreshOutcome.committed,
        pre: plan(9),
        act: plan(10),
      );
      expect(missed.agrees, isFalse);
      expect(missed.identityDifferences, ['inserted[1]']);
      expect(
        r(
          RefreshVerdict.revalidate,
          OldRefreshOutcome.committed,
          pre: plan(9),
          act: plan(10),
        ).agrees,
        isTrue,
        reason: 'the catalog moved: a new snapshot decides',
      );
      expect(
        r(
          RefreshVerdict.superseded,
          OldRefreshOutcome.committed,
        ).staleCommitted,
        isTrue,
      );
      expect(
        r(RefreshVerdict.commit, OldRefreshOutcome.stale).validRefused,
        isTrue,
      );
      expect(
        r(RefreshVerdict.superseded, OldRefreshOutcome.rejected).agrees,
        isTrue,
      );
      expect(r(null, OldRefreshOutcome.failed).agrees, isTrue);
    });
  });
}
