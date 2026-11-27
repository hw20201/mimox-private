import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/node_identity.dart';
import 'package:mimox/domain/share_link.dart';

ProxyMap vless(String name, {String server = 'a.example.com', String path = '/a', String uuid = 'U1'}) => {
      'name': name,
      'type': 'vless',
      'server': server,
      'port': 443,
      'uuid': uuid,
      'network': 'ws',
      'ws-opts': {'path': path},
    };

/// Simulates what the DB holds after a previous import.
List<StoredNode> stored(List<ProxyMap> nodes, {Set<int> withUserData = const {}}) => [
      for (var i = 0; i < nodes.length; i++)
        StoredNode(
          id: 100 + i,
          type: nodes[i]['type'] as String,
          upstreamName: nodes[i]['name'] as String,
          fp: fingerprint(nodes[i]),
          hasUserData: withUserData.contains(100 + i),
        ),
    ];

/// Resolves which stored id each incoming node ended up with.
Map<String, int?> idsByName(UpdatePlan plan, List<ProxyMap> incoming) => {
      for (var i = 0; i < incoming.length; i++) incoming[i]['name'] as String: plan.matched[i]?.$1,
    };

void main() {
  test('fingerprints: transport changes full but not core; name changes neither', () {
    final a = fingerprint(vless('x', path: '/a'));
    final b = fingerprint(vless('x', path: '/b'));
    final renamed = fingerprint(vless('renamed', path: '/a'));
    expect(a.core, b.core);
    expect(a.full, isNot(b.full));
    expect(renamed.full, a.full);
  });

  test('SPEC ✅: same server/port/UUID, only WS path differs; reordered → data stays on the right node', () {
    final before = [vless('A', path: '/a'), vless('B', path: '/b')];
    final old = stored(before, withUserData: {100, 101});
    final after = [vless('B', path: '/b'), vless('A', path: '/a')]; // order swapped
    final plan = planUpdate(old, after);
    expect(idsByName(plan, after), {'A': 100, 'B': 101});
    expect(plan.matched.values.map((e) => e.$2).toSet(), {MatchStep.fullFingerprint});
    expect([plan.inserts, plan.deletes, plan.stale], [isEmpty, isEmpty, isEmpty]);
  });

  test('SPEC ✅: provider only renamed → matched by full fingerprint', () {
    final old = stored([vless('香港 01')], withUserData: {100});
    final after = [vless('🇭🇰 香港 01 | 1x')];
    final plan = planUpdate(old, after);
    expect(plan.matched[0], (100, MatchStep.fullFingerprint));
  });

  test('SPEC ✅: server changed IP but kept its name → matched by name', () {
    final old = stored([vless('JP', server: '1.1.1.1')], withUserData: {100});
    final after = [vless('JP', server: '2.2.2.2')];
    expect(planUpdate(old, after).matched[0], (100, MatchStep.name));
  });

  test('name and transport both changed, same machine → matched by core fingerprint', () {
    final old = stored([vless('old', path: '/a')], withUserData: {100});
    final after = [vless('new', path: '/z')];
    expect(planUpdate(old, after).matched[0], (100, MatchStep.coreFingerprint));
  });

  test('SPEC ✅: two same-named nodes both changed → needs review, user data is not moved', () {
    final before = [vless('同名', path: '/a'), vless('同名', path: '/b')];
    final old = stored(before, withUserData: {100, 101});
    final after = [vless('同名', path: '/c'), vless('同名', path: '/d')];
    final plan = planUpdate(old, after);
    expect(plan.matched, isEmpty);
    expect(plan.stale..sort(), [100, 101]);
    expect(plan.needsReview, {100, 101});
    expect(plan.inserts, [0, 1]);
  });

  test('SPEC ✅: exact duplicate in the subscription is dropped and reported', () {
    final after = [vless('A'), vless('A')];
    final plan = planUpdate(const [], after);
    expect(plan.inserts, [0]);
    expect(plan.duplicates, [1]);
  });

  test('removed nodes: deleted without user data, kept as stale with it', () {
    final old = stored([vless('keep-me', path: '/k'), vless('drop-me', path: '/d')], withUserData: {100});
    final plan = planUpdate(old, const []);
    expect(plan.stale, [100]);
    expect(plan.deletes, [101]);
    expect(plan.needsReview, isEmpty, reason: 'simply gone, not ambiguous');
  });

  test('upstream id wins when the subscription provides one', () {
    final old = [
      StoredNode(id: 7, type: 'vless', upstreamName: 'x', fp: fingerprint(vless('x')), hasUserData: true, upstreamId: 'node-42'),
    ];
    final after = [vless('totally different', server: 'z.example.com', uuid: 'U9')..['x-id'] = 'node-42'];
    final plan = planUpdate(old, after, upstreamIdOf: (p) => p['x-id'] as String?);
    expect(plan.matched[0], (7, MatchStep.upstreamId));
  });

  test('canonicalJson ignores key order', () {
    expect(canonicalJson({'b': 1, 'a': {'d': 2, 'c': [1, 2]}}), canonicalJson({'a': {'c': [1, 2], 'd': 2}, 'b': 1}));
  });
}
