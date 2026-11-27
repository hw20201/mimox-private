import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/share_link.dart';

/// SPEC §1 core experience, at the data layer (the UI part is checked in M2).
const subV1 = '''
proxies:
  - {name: 香港 01, type: vless, server: hk.example.com, port: 443, uuid: U1, network: ws, ws-opts: {path: /a}}
  - {name: 香港 02, type: vless, server: hk.example.com, port: 443, uuid: U1, network: ws, ws-opts: {path: /b}}
  - {name: 日本 01, type: trojan, server: jp.example.com, port: 443, password: p}
  - {name: 美国 01, type: trojan, server: us.example.com, port: 443, password: p}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [香港 01, 香港 02, 日本 01, 美国 01, DIRECT]}
  - {name: 流媒体, type: select, proxies: [日本 01, 美国 01]}
rules:
  - DOMAIN-SUFFIX,netflix.com,流媒体
  - MATCH,节点选择
''';

/// Same subscription a day later: reordered, renamed, one server moved IP.
const subV2 = '''
proxies:
  - {name: 🇺🇸 美国 01, type: trojan, server: us.example.com, port: 443, password: p}
  - {name: 🇭🇰 香港 02, type: vless, server: hk.example.com, port: 443, uuid: U1, network: ws, ws-opts: {path: /b}}
  - {name: 日本 01, type: trojan, server: 9.9.9.9, port: 443, password: p}
  - {name: 🇭🇰 香港 01, type: vless, server: hk.example.com, port: 443, uuid: U1, network: ws, ws-opts: {path: /a}}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [🇭🇰 香港 01, 🇭🇰 香港 02, 日本 01, 🇺🇸 美国 01, DIRECT]}
  - {name: 流媒体, type: select, proxies: [日本 01, 🇺🇸 美国 01]}
rules:
  - DOMAIN-SUFFIX,netflix.com,流媒体
  - MATCH,节点选择
''';

const selfBuilt =
    'vless://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0@my.example.com:443?security=reality&sni=www.apple.com&fp=chrome'
    '&pbk=Ae8PVRZ3Vfe4ZRY_cFl9n-SoLXdVt2_rAxW1cDLm_Rk&sid=ab&type=tcp&flow=xtls-rprx-vision#我的自建';

void main() {
  late AppDb db;
  late ProfileRepo repo;
  late Directory tmp;

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('mimox-repo-');
    repo = ProfileRepo(db, tmp);
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<Map<String, int>> idsByUpstreamName(int profile) async => {
        for (final n in await (db.select(db.nodes)..where((n) => n.ownerProfile.equals(profile))).get())
          n.upstreamName: n.id,
      };

  Future<Map<String, List<String>>> generatedGroups(int profile) async {
    final r = generateConfig(await repo.buildGenInput(profile));
    expect(r.errors, isEmpty);
    final y = tryLoadYamlMap(r.yaml!)!;
    return {
      for (final g in y['proxy-groups'] as List) (g as Map)['name'] as String: [...(g['proxies'] as List).cast<String>()],
    };
  }

  test('SPEC §1: subscription + self-built node + update keeps everything', () async {
    // 1. import a Clash subscription
    final sub = await repo.createSubscription(url: 'https://sub.example.com/x');
    await repo.applySubscriptionContent(sub, const FetchResult(body: subV1));
    final v1 = await idsByUpstreamName(sub);
    expect(v1.length, 4);

    // 2. scan a self-built node → library → "add to group 节点选择"
    final mine = (await repo.addToLibrary([parseShareLink(selfBuilt)], sourceRaw: [selfBuilt])).single;
    await repo.addToGroup(sub, '节点选择', mine, head: true);
    expect((await generatedGroups(sub))['节点选择']!.first, '我的自建');

    // 3. select it; remark + favourite a subscription node; select that one in 流媒体
    await repo.saveSelection(sub, '节点选择', NodeRef(mine));
    final hk01 = v1['香港 01']!;
    await (db.update(db.nodes)..where((n) => n.id.equals(hk01)))
        .write(const NodesCompanion(remark: Value('常用香港'), favorite: Value(true)));
    final us01 = v1['美国 01']!;
    await repo.saveSelection(sub, '流媒体', NodeRef(us01));

    // 4. update: reordered, renamed (incl. same-server pair), one IP changed
    final report = await repo.applySubscriptionContent(sub, const FetchResult(body: subV2));
    expect(report.inserted, 0, reason: '$report');
    expect(report.deleted, 0);
    final v2 = await idsByUpstreamName(sub);
    expect(v2['🇭🇰 香港 01'], hk01, reason: 'WS-path pair must not swap');
    expect(v2['🇭🇰 香港 02'], v1['香港 02']);
    expect(v2['日本 01'], v1['日本 01'], reason: 'IP changed, name kept');
    expect(v2['🇺🇸 美国 01'], us01);

    final hk = await (db.select(db.nodes)..where((n) => n.id.equals(hk01))).getSingle();
    expect([hk.remark, hk.favorite], ['常用香港', true], reason: 'remark stays on the right node');

    // 5. self-built node, its group membership, and both selections survive
    final groups = await generatedGroups(sub);
    expect(groups['节点选择']!.first, '我的自建');
    expect(groups['节点选择'], contains('常用香港'), reason: 'remark is the display name');
    final sel = await repo.selections(sub);
    expect(sel['节点选择'], NodeRef(mine));
    expect(sel['流媒体'], NodeRef(us01));
  });

  test('SPEC §1: provider-only subscription produces a usable config', () async {
    final sub = await repo.createSubscription(url: 'https://sub.example.com/p');
    await repo.applySubscriptionContent(sub, const FetchResult(body: '''
proxy-providers:
  air: {type: http, url: https://sub.example.com/nodes.yaml, interval: 3600}
proxy-groups:
  - {name: PROXY, type: select, use: [air]}
rules:
  - MATCH,PROXY
'''));
    final r = generateConfig(await repo.buildGenInput(sub));
    expect(r.ok, isTrue, reason: '${r.errors}');
    expect(tryLoadYamlMap(r.yaml!)!['proxy-providers'], contains('air'));
  });

  test('SPEC §1: failed update keeps the old data untouched', () async {
    final sub = await repo.createSubscription(url: 'https://sub.example.com/x');
    await repo.applySubscriptionContent(sub, const FetchResult(body: subV1));
    final before = await idsByUpstreamName(sub);

    // garbage content
    await expectLater(repo.applySubscriptionContent(sub, const FetchResult(body: '<html>502 Bad Gateway</html>')),
        throwsA(isA<ProfileRejected>()));
    // content that would leave 流媒体 empty → rejected, rolled back (SPEC §3.5)
    await expectLater(
      repo.applySubscriptionContent(sub, const FetchResult(body: '''
proxies:
  - {name: X, type: trojan, server: x.example.com, port: 443, password: p}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [X]}
  - {name: 流媒体, type: select, proxies: [Gone]}
rules:
  - MATCH,节点选择
''')),
      throwsA(isA<ProfileRejected>()),
    );
    expect(await idsByUpstreamName(sub), before);
    expect((await generatedGroups(sub))['流媒体'], ['日本 01', '美国 01']);
  });

  test('base64 subscription gets the bypass-cn template', () async {
    final sub = await repo.createSubscription(url: 'https://sub.example.com/b64');
    await repo.applySubscriptionContent(sub, FetchResult(body: [selfBuilt, 'trojan://p@t.example.com:443#t'].join('\n')));
    final groups = await generatedGroups(sub);
    expect(groups.keys, containsAll(['节点选择', '自动选择', '故障转移']));
  });

  test('library dedups identical nodes', () async {
    final a = await repo.addToLibrary([parseShareLink(selfBuilt)]);
    final b = await repo.addToLibrary([parseShareLink(selfBuilt)]);
    expect(a, b);
  });

  test('stale node with user data is kept and leaves automatic groups', () async {
    final sub = await repo.createSubscription(url: 'https://sub.example.com/b64');
    await repo.applySubscriptionContent(sub, FetchResult(body: [selfBuilt, 'trojan://p@t.example.com:443#t'].join('\n')));
    final t = (await idsByUpstreamName(sub))['t']!;
    await repo.saveSelection(sub, '节点选择', NodeRef(t));
    await repo.applySubscriptionContent(sub, const FetchResult(body: selfBuilt));
    final row = await (db.select(db.nodes)..where((n) => n.id.equals(t))).getSingle();
    expect(row.stale, isTrue);
    final groups = await generatedGroups(sub);
    expect(groups['节点选择'], contains('t'));
    expect(groups['自动选择'], isNot(contains('t')));
  });
}
