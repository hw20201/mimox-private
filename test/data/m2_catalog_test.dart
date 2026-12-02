// M2-CAT-01 (data contract §2; D1: DATA-01, DATA-02). Refreshes run
// through the real entries (ProfileRepo.refreshSubscription against a
// local HTTP server, AppState.updateSubscription / runAutoUpdate); the new
// commit rule is judged next to the existing transaction, which still
// decides what is written. Concurrency is ordered with completers (the
// server answers when the test says; the snapshot stage waits when the test
// says), never with sleeps. Identity fixtures assert ids, patches, order,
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

  /// What each request carried, in arrival order.
  final userAgents = <String>[];
  final urls = <String>[];

  /// Whether each request came through a proxy (this server standing in
  /// for it: a proxied request names the absolute URL).
  final proxied = <bool>[];

  static Future<SubServer> start() async {
    final s = SubServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    s.server.listen((req) async {
      s.userAgents.add(req.headers.value(HttpHeaders.userAgentHeader) ?? '');
      final viaProxy = req.uri.hasScheme;
      s.proxied.add(viaProxy);
      s.urls.add(viaProxy ? '${req.uri}' : '${s.origin}${req.uri}');
      final answer = Completer<String>();
      s._waiting.add((req, answer));
      final body = await answer.future;
      req.response.write(body);
      await req.response.close();
    });
    addTearDown(() => s.server.close(force: true));
    return s;
  }

  String get origin => 'http://127.0.0.1:${server.port}';

  /// This server as a proxy target ("host:port").
  String get asProxy => '127.0.0.1:${server.port}';
  String get url => '$origin/sub';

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

/// The revision of one snapshot, as the shadow reads it.
Future<String> revisionOf(AppDb db) =>
    db.transaction(() => catalogRevision(db));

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
      expect(b.status, ShadowStatus.agreed, reason: '$b');

      final a = shadowOf(repo, id, 1);
      expect(a.verdict, RefreshVerdict.superseded);
      expect(
        a.old,
        OldRefreshOutcome.committed,
        reason: 'what the existing transaction does today',
      );
      expect(a.staleCommitted, isTrue);
      expect(a.status, ShadowStatus.differed);
      expect(
        '$a',
        contains('the old path committed a refresh the rule refuses'),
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

    test('A accepted first but its snapshot finishes after B\'s: A keeps the lower number and is superseded', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      final holdA = Completer<void>();
      var snapshots = 0;
      repo.debugShadowStage = (stage) async {
        if (stage == 'snapshot' && snapshots++ == 0) await holdA.future;
      };

      final refreshA = repo.refreshSubscription(id);
      final refreshB = repo.refreshSubscription(id);
      final answerB = await server.next();
      expect(
        repo.latestRefresh(id),
        2,
        reason: 'B activated while A still waits for its snapshot',
      );
      holdA.complete();
      final answerA = await server.next();
      expect(
        repo.latestRefresh(id),
        2,
        reason: 'A activating later never lowers it',
      );

      answerB.complete(sub([b1], group: ['B1']));
      await refreshB;
      answerA.complete(sub([a1], group: ['A1']));
      await refreshA;

      expect(shadowOf(repo, id, 2).status, ShadowStatus.agreed);
      final a = shadowOf(repo, id, 1);
      expect(a.verdict, RefreshVerdict.superseded);
      expect(a.staleCommitted, isTrue);
    });

    for (final failing in const ['snapshot', 'ticket']) {
      test(
        'a refresh whose $failing stage failed never supersedes the one already running',
        () async {
          final (_, repo) = await openRepo();
          final server = await SubServer.start();
          final id = await repo.createSubscription(url: server.url, name: 'S');
          final refreshA = repo.refreshSubscription(id);
          final answerA = await server.next();

          repo.debugShadowStage = (stage) {
            if (stage == failing) throw StateError('injected: $stage');
          };
          final refreshB = repo.refreshSubscription(id);
          (await server.next()).complete(sub([b1], group: ['B1']));
          expect(
            (await refreshB).inserted,
            1,
            reason: 'the refresh itself is unaffected',
          );
          expect(repo.unobservedRefreshes, 1);
          expect(repo.latestRefresh(id), 1);

          answerA.complete(sub([a1], group: ['A1']));
          await refreshA;
          final a = repo.refreshShadows.single;
          expect(a.ticket.seq, 1);
          expect(
            a.verdict,
            RefreshVerdict.revalidate,
            reason: 'B is unknown to the ledger; its commit moved the catalog',
          );
        },
      );
    }

    test('the ticket and the HTTP request come from one read: a later user-agent edit reaches neither', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      Future<void>? edit;
      repo.debugShadowStage = (stage) {
        // Right after the profile was read for the snapshot. Outside the
        // snapshot transaction, so the edit lands once it has ended.
        if (stage == 'ticket') {
          edit = Zone.root.run(
            () => repo.updateProfileSettings(id, userAgent: 'changed/2.0'),
          );
        }
      };
      final refresh = repo.refreshSubscription(id);
      final answer = await server.next();
      await edit;
      answer.complete(sub([a1], group: ['A1']));
      await refresh;

      expect(server.userAgents.single, uaClashMeta);
      final s = shadowOf(repo, id, 1);
      expect(
        s.ticket.sourceKey,
        repo.requestKey(
          kind: 'subscription',
          url: server.urls.single,
          userAgent: server.userAgents.single,
          useProxyUpdate: false,
          viaProxy: null,
        ),
        reason: 'the ticket describes exactly the request that was sent',
      );
      expect(s.verdict, RefreshVerdict.sourceChanged);
      expect(s.staleCommitted, isTrue);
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
        expect(s.status, ShadowStatus.agreed, reason: '$s');
        expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
        expect((await profile(db, id)).rawRelPath, before);
      },
    );

    for (final (option, edit) in [
      (
        'user agent',
        (ProfileRepo r, int id) =>
            r.updateProfileSettings(id, userAgent: 'other-agent/1.0'),
      ),
      (
        'update through the proxy',
        (ProfileRepo r, int id) => r.updateProfileSettings(id, useProxy: true),
      ),
    ]) {
      test(
        'the $option changes during the download: the old path commits, the rule refuses',
        () async {
          final (_, repo) = await openRepo();
          final server = await SubServer.start();
          final id = await repo.createSubscription(url: server.url, name: 'S');
          final refresh = repo.refreshSubscription(id);
          final answer = await server.next();
          await edit(repo, id);
          answer.complete(sub([a1], group: ['A1']));
          await refresh;
          final s = shadowOf(repo, id, 1);
          expect(s.verdict, RefreshVerdict.sourceChanged);
          expect(
            s.staleCommitted,
            isTrue,
            reason: 'fetched with the old $option',
          );
        },
      );
    }

    test('a backup restore during the download: both refuse; the old ticket is of the old epoch', () async {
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
      expect(
        s.status,
        ShadowStatus.notReached,
        reason: 'refused before the apply',
      );
      expect(s.ticket.epoch, 0);
      expect(repo.generation, 1, reason: 'judged now, the epoch moved');
      expect(await repo.nodesOf(id), isEmpty);
    });

    test('a backup restore between accepting a refresh and reading its snapshot: the ticket keeps the accepted epoch', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      final refresh = repo.refreshSubscription(id);
      // The refresh is accepted synchronously; its snapshot read has not run.
      repo.invalidateInFlight();
      (await server.next()).complete(sub([a1], group: ['A1']));
      await expectLater(refresh, throwsA(isA<StaleRefreshException>()));
      final s = repo.refreshShadows.single;
      expect(s.ticket.epoch, 0);
      expect(repo.generation, 1);
      expect(s.old, OldRefreshOutcome.stale);
    });

    test('a user edit during the download: revalidated from the new snapshot; the edit survives', () async {
      final (_, repo) = await openRepo();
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
      expect(s.status, ShadowStatus.agreed, reason: '$s');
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

    group(
      'what the node matching reads moves the revision; telemetry does not',
      () {
        for (final (what, expected) in const [
          ('a fixed selection', RefreshVerdict.revalidate),
          ('a group addition', RefreshVerdict.revalidate),
          ('a library pick', RefreshVerdict.revalidate),
          ('a dialer-proxy reference', RefreshVerdict.revalidate),
          ('a speed test', RefreshVerdict.commit),
        ]) {
          test('$what during the download: ${expected.name}', () async {
            final (db, repo) = await openRepo();
            final server = await SubServer.start();
            final id = await repo.createSubscription(
              url: server.url,
              name: 'S',
            );
            final first = repo.refreshSubscription(id);
            (await server.next()).complete(sub([a1, a2], group: ['A1', 'A2']));
            await first;
            final ids = {
              for (final n in await repo.nodesOf(id)) n.upstreamName: n.id,
            };

            final refresh = repo.refreshSubscription(id);
            final answer = await server.next();
            final r0 = await revisionOf(db);
            switch (what) {
              case 'a fixed selection':
                await repo.saveSelection(
                  id,
                  'Proxy',
                  NodeRef(ids['A1']!),
                  fixed: true,
                );
              case 'a group addition':
                await repo.addToGroup(id, 'Proxy', ids['A1']!);
              case 'a library pick':
                await repo.addLibraryPick(ids['A1']!);
              case 'a dialer-proxy reference':
                await repo.saveNodeSpec(ids['A1']!, {
                  'name': 'A1',
                  'type': 'trojan',
                  'server': 'a1.example.com',
                  'port': 443,
                  'password': 'p',
                  'dialer-proxy': 'A2',
                });
              case 'a speed test':
                await (db.update(
                  db.nodes,
                )..where((n) => n.id.equals(ids['A1']!))).write(
                  const NodesCompanion(
                    lastDelayMs: Value(42),
                    lastTestedAt: Value(1),
                  ),
                );
                await (db.update(
                  db.profiles,
                )..where((p) => p.id.equals(id))).write(
                  const ProfilesCompanion(
                    lastError: Value('x'),
                    lastUpdatedAt: Value(5),
                  ),
                );
            }
            expect(
              await revisionOf(db) != r0,
              expected == RefreshVerdict.revalidate,
            );
            answer.complete(sub([a1, a2], group: ['A1', 'A2']));
            await refresh;
            expect(shadowOf(repo, id, 2).verdict, expected);
          });
        }
      },
    );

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
      expect(s2.status, ShadowStatus.agreed, reason: '$s2');
    });

    test(
      'a subscription URL with a token never reaches the shadow records',
      () async {
        final (_, repo) = await openRepo();
        final server = await SubServer.start();
        final url = '${server.origin}/s/PATH-SECRET-7q?token=QUERY-SECRET-9f';
        final id = await repo.createSubscription(url: url, name: 'S');
        repo.debugShadowStage = (stage) {
          if (stage == 'judge') throw StateError('failed at $url');
        };
        final refresh = repo.refreshSubscription(id);
        (await server.next()).complete(sub([a1], group: ['A1']));
        await refresh;
        expect(
          server.urls.single,
          url,
          reason: 'the request itself carries it',
        );

        final s = repo.refreshShadows.single;
        final t = s.ticket;
        expect(s.error, 'judge: StateError');
        for (final v in [
          t.source,
          t.seq,
          t.epoch,
          t.sourceKey,
          t.revision,
          s.error,
          '$s',
        ]) {
          expect('$v', isNot(contains('SECRET')));
          expect('$v', isNot(contains('127.0.0.1')));
        }
        expect(
          t.sourceKey,
          isNot(
            CatalogLedger().sourceKey(
              kind: 'subscription',
              url: url,
              userAgent: uaClashMeta,
              useProxyUpdate: false,
              viaProxy: null,
            ),
          ),
          reason: 'keyed per process: not recomputable from a guessed URL',
        );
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
      await repo.applySubscriptionContent(
        id,
        FetchResult(body: sub([a2], group: ['A2'])),
      );
      expect(repo.refreshShadows, isEmpty);
      expect(repo.latestRefresh(id), 0);
      expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A2']);
    });

    test('a failed download and refused content are told apart; neither was compared', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      final failed = repo.refreshSubscription(id);
      (await server.next()).complete('');
      await expectLater(failed, throwsA(isA<FetchException>()));
      final refused = repo.refreshSubscription(id);
      (await server.next()).complete('<html>502 Bad Gateway</html>');
      await expectLater(refused, throwsA(isA<ProfileRejected>()));

      final f = shadowOf(repo, id, 1), r = shadowOf(repo, id, 2);
      expect(f.old, OldRefreshOutcome.fetchFailed);
      expect(r.old, OldRefreshOutcome.rejected);
      for (final s in [f, r]) {
        expect(s.verdict, isNull);
        expect(s.status, ShadowStatus.notReached, reason: 'not a pass');
      }
    });

    for (final stage in const ['snapshot', 'ticket', 'preflight', 'judge']) {
      test('a failing shadow ($stage) never fails the refresh', () async {
        final (_, repo) = await openRepo();
        final server = await SubServer.start();
        final id = await repo.createSubscription(url: server.url, name: 'S');
        repo.debugShadowStage = (s) {
          if (s == stage) throw StateError('injected: $stage');
        };
        final r = repo.refreshSubscription(id);
        (await server.next()).complete(sub([a1], group: ['A1']));
        final report = await r;
        expect(report.inserted, 1);
        expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
        expect(server.urls, [server.url], reason: 'the real request was sent');
        switch (stage) {
          case 'snapshot' || 'ticket':
            expect(
              repo.refreshShadows,
              isEmpty,
              reason: 'no ticket, no record',
            );
            expect(repo.unobservedRefreshes, 1);
          case 'preflight':
            final s = repo.refreshShadows.single;
            expect(s.preflight, isNull);
            expect(s.verdict, RefreshVerdict.commit);
            expect(s.error, 'preflight: StateError');
            expect(
              s.status,
              ShadowStatus.failed,
              reason: 'a shadow that could not predict is not a pass',
            );
          case 'judge':
            final s = repo.refreshShadows.single;
            expect(s.error, 'judge: StateError');
            expect(s.status, ShadowStatus.failed);
        }
      });
    }
  });

  group('DATA-01: the proxy target is part of the request', () {
    // The subscription server stands in for the app's proxy: a request
    // through it names the absolute URL, a direct one only the path.
    test('through the proxy while there is none (direct), then through it: two requests, two keys', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      await repo.updateProfileSettings(id, useProxy: true);
      String? proxy;

      final direct = repo.refreshSubscription(id, currentProxy: () => proxy);
      (await server.next()).complete(sub([a1], group: ['A1']));
      await direct;
      proxy = server.asProxy;
      final viaProxy = repo.refreshSubscription(id, currentProxy: () => proxy);
      (await server.next()).complete(sub([a1], group: ['A1']));
      await viaProxy;

      expect(server.proxied, [false, true]);
      expect(server.urls, [server.url, server.url]);
      final d = shadowOf(repo, id, 1), p = shadowOf(repo, id, 2);
      String key(String? via) => repo.requestKey(
        kind: 'subscription',
        url: server.url,
        userAgent: uaClashMeta,
        useProxyUpdate: true,
        viaProxy: via,
      );
      expect(d.ticket.sourceKey, key(null), reason: 'the direct request');
      expect(
        p.ticket.sourceKey,
        key(server.asProxy),
        reason: 'the proxied request',
      );
      expect(d.ticket.sourceKey, isNot(p.ticket.sourceKey));
      for (final s in [d, p]) {
        expect(s.verdict, RefreshVerdict.commit, reason: 'the target held');
        expect(s.status, ShadowStatus.agreed, reason: '$s');
        expect('$s', isNot(contains('127.0.0.1')));
      }
    });

    test('not updating through the proxy: the caller\'s proxy is neither used nor judged', () async {
      final (_, repo) = await openRepo();
      final server = await SubServer.start();
      final id = await repo.createSubscription(url: server.url, name: 'S');
      var proxy = server.asProxy;
      final refresh = repo.refreshSubscription(id, currentProxy: () => proxy);
      final answer = await server.next();
      proxy = '127.0.0.1:1';
      answer.complete(sub([a1], group: ['A1']));
      await refresh;

      expect(server.proxied, [false]);
      final s = shadowOf(repo, id, 1);
      expect(
        s.ticket.sourceKey,
        repo.requestKey(
          kind: 'subscription',
          url: server.url,
          userAgent: uaClashMeta,
          useProxyUpdate: false,
          viaProxy: null,
        ),
      );
      expect(s.verdict, RefreshVerdict.commit);
    });

    for (final (change, next) in [
      ('the proxy port changes', (SubServer other) => other.asProxy),
      ('the proxy stops', (SubServer other) => null),
    ]) {
      test(
        '$change during the download: the old path commits, the rule refuses',
        () async {
          final (_, repo) = await openRepo();
          final server = await SubServer.start();
          final other = await SubServer.start();
          final id = await repo.createSubscription(url: server.url, name: 'S');
          await repo.updateProfileSettings(id, useProxy: true);
          String? proxy = server.asProxy;
          final refresh = repo.refreshSubscription(
            id,
            currentProxy: () => proxy,
          );
          final answer = await server.next();
          proxy = next(other);
          answer.complete(sub([a1], group: ['A1']));
          await refresh;

          expect(server.proxied, [true]);
          final s = shadowOf(repo, id, 1);
          expect(s.verdict, RefreshVerdict.sourceChanged);
          expect(s.old, OldRefreshOutcome.committed);
          expect(
            s.staleCommitted,
            isTrue,
            reason: 'fetched through the old target',
          );
        },
      );
    }

    test('from the app: a background and a manual refresh both go through the running proxy', () async {
      final server = await SubServer.start();
      final f = await openM1();
      await f.state.setActive(f.ids['A']!);
      await f.state.connect();
      expect(f.state.running, isTrue);
      // The fixture's proxy port answers nothing; this server stands in.
      f.state.settings.mixedPort = server.server.port;
      f.state.settings.autoUpdate = true;
      final repo = f.state.repo;
      final id = await repo.createSubscription(url: server.url, name: 'S');
      await repo.updateProfileSettings(id, useProxy: true);

      final auto = f.state.runAutoUpdate();
      (await server.next()).complete(sub([a1], group: ['A1']));
      await auto;
      final manual = f.state.updateSubscription(id);
      (await server.next()).complete(sub([a1], group: ['A1']));
      await manual;

      expect(server.proxied, [true, true]);
      final expected = repo.requestKey(
        kind: 'subscription',
        url: server.url,
        userAgent: uaClashMeta,
        useProxyUpdate: true,
        viaProxy: server.asProxy,
      );
      for (final seq in [1, 2]) {
        final s = shadowOf(repo, id, seq);
        expect(s.ticket.sourceKey, expected, reason: 'refresh $seq');
        expect(s.verdict, RefreshVerdict.commit);
      }
    });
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
    expect(shadowOf(repo, id, 2).status, ShadowStatus.agreed);
    expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['A1']);
  });

  group('DATA-02: identities across refreshes (direct apply)', () {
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
      final s = repo.refreshShadows.last;
      expect(s.ticket.seq, 2, reason: 'a direct apply takes its own ticket');
      expect(s.status, ShadowStatus.agreed, reason: '$s');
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
      expect(s.status, ShadowStatus.agreed, reason: '$s');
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
      expect(repo.refreshShadows.last.status, ShadowStatus.agreed);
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
      expect(repo.refreshShadows.last.status, ShadowStatus.agreed);
    });
  });

  group('CatalogLedger: the rule on its own', () {
    test('checked in order: epoch, source, sequence, revision', () {
      final l = CatalogLedger();
      String key({
        String kind = 'subscription',
        String url = 'u',
        String ua = 'a',
        bool proxy = false,
        String? via,
      }) => l.sourceKey(
        kind: kind,
        url: url,
        userAgent: ua,
        useProxyUpdate: proxy,
        viaProxy: via,
      );
      RefreshTicket take(int source) => l.activate(
        source,
        l.reserve(source),
        epoch: 0,
        sourceKey: key(),
        revision: 'r',
      );

      final t1 = take(1);
      expect(
        l.judge(t1, epoch: 0, sourceKey: key(), revision: 'r'),
        RefreshVerdict.commit,
      );
      expect(
        l.judge(t1, epoch: 0, sourceKey: key(), revision: 'r2'),
        RefreshVerdict.revalidate,
      );
      final t2 = take(1);
      expect(
        l.judge(t1, epoch: 0, sourceKey: key(), revision: 'r'),
        RefreshVerdict.superseded,
      );
      expect(
        l.judge(t2, epoch: 0, sourceKey: key(), revision: 'r'),
        RefreshVerdict.commit,
      );
      for (final changed in [
        key(url: 'v'),
        key(ua: 'b'),
        key(proxy: true),
        key(proxy: true, via: '127.0.0.1:1'),
        key(kind: 'local'),
        null,
      ]) {
        expect(
          l.judge(t2, epoch: 0, sourceKey: changed, revision: 'r'),
          RefreshVerdict.sourceChanged,
        );
      }
      expect(
        l.judge(
          t2,
          epoch: 1,
          sourceKey: key(url: 'v'),
          revision: 'x',
        ),
        RefreshVerdict.staleEpoch,
      );
      // Sequences are per source.
      expect(take(2).seq, 1);
      expect(
        l.judge(t2, epoch: 0, sourceKey: key(), revision: 'r'),
        RefreshVerdict.commit,
      );
    });

    test('numbers follow acceptance; a reservation supersedes nothing until activated', () {
      final l = CatalogLedger();
      final a = l.reserve(1), b = l.reserve(1), c = l.reserve(1);
      expect([a, b, c], [1, 2, 3]);
      final tb = l.activate(1, b, epoch: 0, sourceKey: 'k', revision: 'r');
      final ta = l.activate(1, a, epoch: 0, sourceKey: 'k', revision: 'r');
      expect(l.latest(1), 2, reason: 'c never activated; a came late');
      expect(
        l.judge(ta, epoch: 0, sourceKey: 'k', revision: 'r'),
        RefreshVerdict.superseded,
      );
      expect(
        l.judge(tb, epoch: 0, sourceKey: 'k', revision: 'r'),
        RefreshVerdict.commit,
      );
    });

    test('the status separates agreed, differed, not reached and failed', () {
      final l = CatalogLedger();
      final t = l.activate(
        1,
        l.reserve(1),
        epoch: 0,
        sourceKey: 'k',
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
        String? error,
      }) => RefreshShadow(
        ticket: t,
        verdict: v,
        old: o,
        preflight: pre,
        actual: act,
        error: error,
      );

      expect(
        r(
          RefreshVerdict.commit,
          OldRefreshOutcome.committed,
          pre: plan(9),
          act: plan(9),
        ).status,
        ShadowStatus.agreed,
      );
      final missed = r(
        RefreshVerdict.commit,
        OldRefreshOutcome.committed,
        pre: plan(9),
        act: plan(10),
      );
      expect(missed.status, ShadowStatus.differed);
      expect(missed.identityDifferences, ['inserted[1]']);
      expect(
        r(
          RefreshVerdict.revalidate,
          OldRefreshOutcome.committed,
          pre: plan(9),
          act: plan(10),
        ).status,
        ShadowStatus.agreed,
        reason: 'the catalog moved: a new snapshot decides',
      );
      expect(
        r(RefreshVerdict.superseded, OldRefreshOutcome.committed).status,
        ShadowStatus.differed,
      );
      expect(
        r(RefreshVerdict.commit, OldRefreshOutcome.stale).validRefused,
        isTrue,
      );
      expect(
        r(RefreshVerdict.superseded, OldRefreshOutcome.rejected).status,
        ShadowStatus.agreed,
      );
      expect(
        r(null, OldRefreshOutcome.fetchFailed).status,
        ShadowStatus.notReached,
      );
      expect(
        r(
          RefreshVerdict.commit,
          OldRefreshOutcome.committed,
          error: 'judge: StateError',
        ).status,
        ShadowStatus.failed,
      );
    });

    test('an identity plan holds unmodifiable copies of its inputs', () {
      final matched = {0: 7}, inserted = {1: 9};
      final deleted = [3], stale = [4], needsReview = [5];
      final p = IdentityPlan(
        matched: matched,
        inserted: inserted,
        deleted: deleted,
        stale: stale,
        needsReview: needsReview,
      );
      matched[2] = 8;
      inserted.clear();
      deleted.add(6);
      stale.clear();
      needsReview[0] = 0;
      expect(p.matched, {0: 7});
      expect(p.inserted, {1: 9});
      expect(p.deleted, [3]);
      expect(p.stale, [4]);
      expect(p.needsReview, [5]);
    });
  });

  test('a recorded shadow cannot be changed: the list, its identity plans, its status', () async {
    final (_, repo) = await openRepo();
    final server = await SubServer.start();
    final id = await repo.createSubscription(url: server.url, name: 'S');
    final first = repo.refreshSubscription(id);
    (await server.next()).complete(sub([a1], group: ['A1']));
    await first;
    final nodeA1 = (await repo.nodesOf(id)).single.id;
    // A1 delisted (deleted), A2 inserted.
    final second = repo.refreshSubscription(id);
    (await server.next()).complete(sub([a2], group: ['A2']));
    await second;

    final shadows = repo.refreshShadows;
    final s = shadows.last;
    final before = (s.status, s.identityDifferences.join(','), '$s');
    expect(s.status, ShadowStatus.agreed, reason: '$s');
    expect(s.actual!.deleted, [nodeA1]);

    expect(() => shadows.removeLast(), throwsUnsupportedError);
    expect(() => shadows.add(s), throwsUnsupportedError);
    for (final plan in [s.preflight!, s.actual!]) {
      expect(() => plan.matched.clear(), throwsUnsupportedError);
      expect(() => plan.matched[0] = 99, throwsUnsupportedError);
      expect(() => plan.inserted.clear(), throwsUnsupportedError);
      expect(() => plan.inserted[0] = 99, throwsUnsupportedError);
      expect(() => plan.deleted.clear(), throwsUnsupportedError);
      expect(() => plan.deleted.add(99), throwsUnsupportedError);
      expect(() => plan.stale.add(99), throwsUnsupportedError);
      expect(() => plan.needsReview.add(99), throwsUnsupportedError);
    }
    expect(repo.refreshShadows.last, same(s));
    expect((s.status, s.identityDifferences.join(','), '$s'), before);
    expect(s.actual!.deleted, [nodeA1]);
  });
}
