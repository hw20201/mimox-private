import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/desktop_core.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/rule_template.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/subscription_nodes.dart';

const _subscription = '''
mixed-port: 4321
dns: {enable: true, nameserver: [192.0.2.53]}
hosts: {google.com: 192.0.2.99}
proxies:
  - {name: '剩余流量：20 GB', type: trojan, server: info.example, port: 443, password: info}
  - {name: '套餐到期：长期有效', type: trojan, server: expire.example, port: 443, password: info}
  - {name: '香港 01', type: trojan, server: hk.example, port: 443, password: hk, future-option: {nested: [one, two]}}
  - {name: '日本 01', type: trojan, server: jp.example, port: 443, password: jp}
proxy-groups:
  - {name: 机场默认, type: select, proxies: [香港 01, 日本 01]}
  - {name: 机场媒体, type: select, proxies: [日本 01]}
rule-providers:
  airport: {type: http, behavior: domain, format: text, url: https://airport.example/rules.txt}
rules:
  - DOMAIN-SUFFIX,airport.example,机场媒体
  - MATCH,机场默认
''';

void main() {
  late Directory tmp;
  late AppDb db;
  late ProfileRepo repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('mimox-map-subscription-');
    db = AppDb(NativeDatabase(File('${tmp.path}/profiles.sqlite')));
    repo = ProfileRepo(db, tmp);
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<Map<String, Object?>> generated(int id, {ManagedSettings managed = const ManagedSettings()}) async {
    final out = generateConfig(await repo.buildGenInput(id, managed: managed));
    expect(out.ok, isTrue, reason: '${out.errors}');
    return tryLoadYamlMap(out.yaml!)!;
  }

  test('subscription uses app rules and DNS, preserving opaque node fields', () async {
    final id = await repo.createSubscription(url: 'https://airport.example/sub');
    await repo.applySubscriptionContent(id, const FetchResult(body: _subscription));
    final y = await generated(id);
    final nodes = (y['proxies'] as List).cast<Map>();
    expect(nodes.map((n) => n['name']), ['香港 01', '日本 01']);
    expect(nodes.first['future-option'], {
      'nested': ['one', 'two'],
    });
    final groups = (y['proxy-groups'] as List).cast<Map>();
    expect(groups.map((g) => g['name']), [mainGroup]);
    expect(groups.single['proxies'], ['香港 01', '日本 01']);
    expect(y['rule-providers'], isNull);
    expect(y['mixed-port'], 7890);
    expect((y['hosts'] as Map)['google.com'], isNull);
    expect((y['dns'] as Map)['nameserver'], everyElement(endsWith('#$mainGroup')));
    expect(await db.select(db.groups).get(), isEmpty);
    expect(await db.select(db.rules).get(), isEmpty);
    final rules = (y['rules'] as List).cast<String>();
    expect(rules, contains('GEOSITE,category-ads-all,REJECT'));
    expect(rules.indexOf('GEOSITE,google,$mainGroup'), lessThan(rules.indexOf('GEOSITE,cn,DIRECT')));
    expect(rules.last, 'MATCH,$mainGroup');
    expect(rules.map(ruleTarget).toSet(), {'DIRECT', 'REJECT', mainGroup});
  });

  test('subscription ignores broken airport relay before it can synthesize nodes', () async {
    final badRelay = _subscription.replaceFirst(
      'type: select, proxies: [香港 01, 日本 01]',
      'type: relay, proxies: [香港 01, Missing]',
    );
    final id = await repo.createSubscription(url: 'https://airport.example/sub');
    await repo.applySubscriptionContent(id, FetchResult(body: badRelay));
    expect((await repo.nodesOf(id)).map((n) => n.upstreamName), ['香港 01', '日本 01']);
    expect(analyzeImport(badRelay).single.kind, ImportKind.invalid);
  });

  test('updates keep stable IDs, patches, remarks and selected leaf through reordering', () async {
    final id = await repo.createSubscription(url: 'https://airport.example/sub');
    await repo.applySubscriptionContent(id, const FetchResult(body: _subscription));
    final before = await repo.nodesOf(id);
    final hk = before.first;
    await repo.saveSelection(id, mainGroup, NodeRef(hk.id));
    await (db.update(db.nodes)..where((n) => n.id.equals(hk.id))).write(
      const NodesCompanion(remark: Value('常用'), favorite: Value(true), userPatch: Value('{"udp":false}')),
    );
    const next = '''
proxies:
  - {name: 日本新名, type: trojan, server: jp.example, port: 443, password: jp}
  - {name: 香港新名, type: trojan, server: hk.example, port: 443, password: hk, future-option: {nested: [one, two]}}
''';
    final report = await repo.applySubscriptionContent(id, const FetchResult(body: next));
    expect(report.inserted, 0);
    final after = await repo.nodesOf(id);
    expect(after.map((n) => n.id), [before.last.id, hk.id]);
    expect(after.last.remark, '常用');
    expect(after.last.favorite, isTrue);
    expect(repo.effectiveSpec(after.last)['udp'], isFalse);
    expect((await repo.selections(id))[mainGroup], NodeRef(hk.id));
    expect((await generated(id))['proxy-groups'], [
      {
        'name': mainGroup,
        'type': 'select',
        'proxies': ['日本新名', '常用'],
      },
    ]);
  });

  test('empty filtered update and core rejection roll back SQLite and raw pointer', () async {
    var reject = false;
    repo = ProfileRepo(db, tmp, validator: (_) async => reject ? 'synthetic rejection' : null);
    final id = await repo.createSubscription(url: 'https://airport.example/sub');
    await repo.applySubscriptionContent(id, const FetchResult(body: _subscription));
    final before = await (db.select(db.profiles)..where((p) => p.id.equals(id))).getSingle();
    final nodes = await repo.nodesOf(id);
    await expectLater(
      repo.applySubscriptionContent(
        id,
        const FetchResult(
          body: '''
proxies:
  - {name: 剩余流量, type: trojan, server: info.example, port: 443, password: info}
''',
        ),
      ),
      throwsA(isA<ProfileRejected>()),
    );
    reject = true;
    await expectLater(
      repo.applySubscriptionContent(
        id,
        const FetchResult(
          body: '''
proxies:
  - {name: New, type: trojan, server: new.example, port: 443, password: p}
''',
        ),
      ),
      throwsA(isA<ProfileRejected>()),
    );
    final after = await (db.select(db.profiles)..where((p) => p.id.equals(id))).getSingle();
    expect(after.rawRelPath, before.rawRelPath);
    expect(await File('${tmp.path}/${after.rawRelPath}').readAsString(), _subscription);
    expect((await repo.nodesOf(id)).map((n) => n.id), nodes.map((n) => n.id));
    expect(await Directory('${tmp.path}/raw').list().length, 1);
  });

  test('legacy subscription switches without refresh and preserves old group leaf', () async {
    final local = await repo.createLocalProfile('legacy', _subscription);
    final rows = await repo.nodesOf(local);
    final hk = rows.singleWhere((n) => n.upstreamName == '香港 01');
    await repo.saveSelection(local, '机场默认', const GroupRef('机场媒体'));
    await repo.saveSelection(local, '机场媒体', NodeRef(hk.id));
    await (db.update(db.profiles)..where((p) => p.id.equals(local))).write(
      const ProfilesCompanion(kind: Value('subscription'), url: Value('https://airport.example/sub')),
    );
    for (final source in [null, 'template:fine', 'borrow:999']) {
      await (db.update(
        db.profiles,
      )..where((p) => p.id.equals(local))).write(ProfilesCompanion(ruleSource: Value(source)));
      final y = await generated(local);
      expect((y['proxy-groups'] as List).map((g) => (g as Map)['name']), [mainGroup]);
      expect((y['proxies'] as List).map((p) => (p as Map)['name']), ['香港 01', '日本 01']);
      expect((await repo.selections(local))[mainGroup], NodeRef(hk.id));
    }
    await repo.applySubscriptionContent(local, const FetchResult(body: _subscription));
    expect((await repo.selections(local))[mainGroup], NodeRef(hk.id));
  });

  test('local YAML keeps original rules, DNS, unknown fields and relay conversion', () async {
    final local = await repo.createLocalProfile('own config', _subscription);
    final y = await generated(local);
    expect((y['proxy-groups'] as List).map((g) => (g as Map)['name']), ['机场默认', '机场媒体']);
    expect((y['dns'] as Map)['nameserver'], ['192.0.2.53']);
    expect(y['rules'], ['DOMAIN-SUFFIX,airport.example,机场媒体', 'MATCH,机场默认']);
    expect(y['rule-providers'], contains('airport'));
    expect((await repo.nodesOf(local)).length, 4);
    final relay = _subscription.replaceFirst(
      'type: select, proxies: [香港 01, 日本 01]',
      'type: relay, proxies: [香港 01, 日本 01]',
    );
    await repo.saveLocalYaml(local, relay);
    expect((await repo.nodesOf(local)).map((n) => n.upstreamName), contains('机场默认 » 日本 01'));
  });

  test('provider-only retains only node sources and uses the same app exit', () async {
    final id = await repo.createSubscription(url: 'https://airport.example/providers');
    await repo.applySubscriptionContent(
      id,
      const FetchResult(
        body: '''
proxy-providers:
  air: {type: http, url: https://airport.example/nodes.yaml, interval: 3600}
proxy-groups: [{name: Airport, type: select, use: [air]}]
rules: [MATCH,Airport]
''',
      ),
    );
    final y = await generated(id);
    expect(y['proxy-providers'], contains('air'));
    final g = (y['proxy-groups'] as List).single as Map;
    expect(g['name'], mainGroup);
    expect(g['use'], ['air']);
    expect(g['exclude-filter'], contains('剩余流量'));
    expect((y['rules'] as List).last, 'MATCH,$mainGroup');
  });

  test('old borrowed airport rules cannot leak through the node library', () async {
    final sub = await repo.createLocalProfile('old airport', _subscription);
    await (db.update(
      db.profiles,
    )..where((p) => p.id.equals(sub))).write(const ProfilesCompanion(kind: Value('subscription')));
    final lib = await repo.libraryId();
    await repo.addToLibrary([parseShareLink('trojan://pw@own.example:443#own')]);
    await (db.update(
      db.profiles,
    )..where((p) => p.id.equals(lib))).write(ProfilesCompanion(ruleSource: Value('borrow:$sub')));
    final y = await generated(lib);
    expect(y['rules'], isNot(contains('DOMAIN-SUFFIX,airport.example,机场媒体')));
    expect((y['proxy-groups'] as List).length, 1);
    expect(await repo.lenders(), isEmpty);
  });

  test('local direct-only YAML remains legal', () async {
    final id = await repo.createLocalProfile('direct', 'proxies: []\nrules: ["MATCH,DIRECT"]\n');
    expect((await generated(id))['rules'], ['MATCH,DIRECT']);
  });

  test('retired legacy relay nodes never return after refresh or library picks', () async {
    final relay = _subscription.replaceFirst(
      'type: select, proxies: [香港 01, 日本 01]',
      'type: relay, proxies: [香港 01, 日本 01]',
    );
    final id = await repo.createLocalProfile('old relay', relay);
    final synthetic = (await repo.nodesOf(id)).singleWhere((n) => n.upstreamName == '机场默认 » 日本 01');
    await (db.update(db.nodes)..where((n) => n.id.equals(synthetic.id))).write(
      const NodesCompanion(favorite: Value(true), userPatch: Value('{"udp":false}')),
    );
    await repo.addLibraryPick(synthetic.id);
    await (db.update(
      db.profiles,
    )..where((p) => p.id.equals(id))).write(const ProfilesCompanion(kind: Value('subscription')));
    expect((await repo.nodesOf(id)).map((n) => n.id), isNot(contains(synthetic.id)));
    for (var i = 0; i < 2; i++) {
      await repo.applySubscriptionContent(id, const FetchResult(body: _subscription));
      expect((await repo.nodesOf(id)).map((n) => n.id), isNot(contains(synthetic.id)));
      expect((await generated(id))['proxies'].toString(), isNot(contains('机场默认 »')));
      final lib = await repo.libraryId();
      final own = (await repo.addToLibrary([parseShareLink('trojan://pw@own.example:443#own')])).single;
      await repo.setLibraryPicks([synthetic.id, own]);
      expect((await generated(lib))['proxies'].toString(), isNot(contains('机场默认 »')));
    }
    final archived = await repo.node(synthetic.id);
    expect(archived!.favorite, isTrue);
    expect(archived.userPatch, '{"udp":false}');
    expect(archived.source, 'retired_subscription');
  });

  test('old invalid primary group falls back to its MATCH group selection', () async {
    final id = await repo.createLocalProfile('old', _subscription);
    final jp = (await repo.nodesOf(id)).singleWhere((n) => n.upstreamName == '日本 01');
    await repo.saveSelection(id, '机场默认', NodeRef(jp.id));
    await (db.update(db.profiles)..where((p) => p.id.equals(id))).write(
      const ProfilesCompanion(kind: Value('subscription'), primaryGroup: Value('deleted group')),
    );
    expect((await repo.selections(id))[mainGroup], NodeRef(jp.id));
    await repo.applySubscriptionContent(id, const FetchResult(body: _subscription));
    expect((await repo.selections(id))[mainGroup], NodeRef(jp.id));
  });

  test('old provider leaf and mixed provider choice travel with cold-start config', () async {
    const body = '''
proxies:
  - {name: Static, type: trojan, server: static.example, port: 443, password: pw}
proxy-providers:
  air: {type: http, url: https://airport.example/nodes.yaml, interval: 3600, proxy: Airport}
proxy-groups:
  - {name: Airport, type: select, proxies: [Static], use: [air]}
rules: ["MATCH,Airport"]
''';
    final id = await repo.createLocalProfile('old providers', body);
    await repo.saveSelection(id, 'Airport', const GroupRef('Dynamic HK'));
    await (db.update(
      db.profiles,
    )..where((p) => p.id.equals(id))).write(const ProfilesCompanion(kind: Value('subscription')));
    final applier = ConfigApplier(repo, DesktopCore(), tmp);
    for (var i = 0; i < 2; i++) {
      final gen = generateConfig(await repo.buildGenInput(id));
      expect(gen.ok, isTrue, reason: '${gen.errors}');
      expect((await repo.selections(id))[mainGroup], const GroupRef('Dynamic HK'));
      expect(await applier.selectionsFor(id, gen), {mainGroup: 'Dynamic HK', 'GLOBAL': mainGroup});
      final selected = withSelections(gen.yaml!, await applier.selectionsFor(id, gen));
      expect(tryLoadYamlMap(selected)![selectKey], {mainGroup: 'Dynamic HK', 'GLOBAL': mainGroup});
      expect(((gen.config['proxy-providers'] as Map)['air'] as Map)['proxy'], 'DIRECT');
      await repo.applySubscriptionContent(id, const FetchResult(body: body));
    }
  });

  test('metadata matching is narrow and explicit custom DNS/IPv6 still wins', () async {
    expect(isSubscriptionInfoName('📢 剩余流量：200 GB'), isTrue);
    expect(isSubscriptionInfoName('Remaining traffic: 200 GB'), isTrue);
    expect(isSubscriptionInfoName('香港低流量节点'), isFalse);
    expect(isSubscriptionInfoName('官网高速香港'), isFalse);
    final id = await repo.createSubscription(url: 'https://airport.example/sub');
    await repo.applySubscriptionContent(id, const FetchResult(body: _subscription));
    final y = await generated(id, managed: const ManagedSettings(ipv6: false));
    expect((y['dns'] as Map)['ipv6'], isFalse);
    final forced = await generated(id, managed: const ManagedSettings(dnsForce: true));
    expect(forced['dns'], mapDns());
    final system = await generated(id, managed: ManagedSettings(dns: defaultDns()));
    expect(system['dns'], defaultDns());
    final custom = {
      'enable': true,
      'nameserver': ['192.0.2.80'],
    };
    final edited = await generated(id, managed: ManagedSettings(dns: custom));
    expect(edited['dns'], custom);
    expect(jsonEncode(edited), isNot(contains('192.0.2.53')));
  });
}
