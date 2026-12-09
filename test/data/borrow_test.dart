import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/borrow.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/share_link.dart';

/// A full local config: nested groups, region groups using `filter`,
/// built-in-only groups, a rule aimed at a node, MATCH pointing at a group
/// that only follows the main one.
const localConfig = '''
proxies:
  - {name: 香港 01, type: trojan, server: hk1.air.example, port: 443, password: p}
  - {name: 香港 02, type: trojan, server: hk2.air.example, port: 443, password: p}
  - {name: 日本 01, type: trojan, server: jp1.air.example, port: 443, password: p}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [自动选择, 香港节点, DIRECT, 香港 01, 香港 02, 日本 01]}
  - {name: 自动选择, type: url-test, url: 'https://www.gstatic.com/generate_204', interval: 300, proxies: [香港 01, 香港 02, 日本 01]}
  - {name: 香港节点, type: url-test, url: 'https://www.gstatic.com/generate_204', interval: 300, filter: 港, proxies: [香港 01, 香港 02]}
  - {name: 流媒体, type: select, proxies: [香港 01, 日本 01, DIRECT]}
  - {name: OpenAI, type: fallback, url: 'https://www.gstatic.com/generate_204', interval: 300, proxies: [日本 01]}
  - {name: 广告拦截, type: select, proxies: [REJECT, DIRECT]}
  - {name: 国内网站, type: select, proxies: [DIRECT, 节点选择]}
  - {name: 漏网之鱼, type: select, proxies: [节点选择, DIRECT]}
rule-providers:
  ads: {type: http, behavior: domain, format: mrs, url: 'https://rules.example.com/ads.mrs', path: ./ruleset/ads.mrs, interval: 86400}
rules:
  - RULE-SET,ads,广告拦截
  - DOMAIN-SUFFIX,netflix.com,流媒体
  - DOMAIN-SUFFIX,openai.com,OpenAI
  - DOMAIN-SUFFIX,hk-only.example,香港 02
  - GEOSITE,cn,国内网站
  - GEOIP,CN,国内网站
  - MATCH,漏网之鱼
''';

/// The same local config later: 流媒体 gone, 游戏 added.
const localConfigV2 = '''
proxies:
  - {name: 香港 01, type: trojan, server: hk1.air.example, port: 443, password: p}
  - {name: 日本 01, type: trojan, server: jp1.air.example, port: 443, password: p}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [自动选择, 香港节点, DIRECT, 香港 01, 日本 01]}
  - {name: 自动选择, type: url-test, url: 'https://www.gstatic.com/generate_204', interval: 300, proxies: [香港 01, 日本 01]}
  - {name: 香港节点, type: url-test, url: 'https://www.gstatic.com/generate_204', interval: 300, proxies: [香港 01]}
  - {name: 游戏, type: select, proxies: [日本 01, DIRECT]}
  - {name: OpenAI, type: fallback, url: 'https://www.gstatic.com/generate_204', interval: 300, proxies: [日本 01]}
  - {name: 广告拦截, type: select, proxies: [REJECT, DIRECT]}
  - {name: 国内网站, type: select, proxies: [DIRECT, 节点选择]}
  - {name: 漏网之鱼, type: select, proxies: [节点选择, DIRECT]}
rules:
  - DOMAIN-SUFFIX,steam.com,游戏
  - DOMAIN-SUFFIX,openai.com,OpenAI
  - GEOSITE,cn,国内网站
  - MATCH,漏网之鱼
''';

const mine = 'trojan://secret@my.self.example:443?sni=my.self.example#我的自建';
const mine2 = 'trojan://secret@my2.self.example:443?sni=my2.self.example#自建二号';

void main() {
  late AppDb db;
  late ProfileRepo repo;
  late Directory tmp;
  late int lib;
  late int sub;

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('mimox-borrow-');
    repo = ProfileRepo(db, tmp);
    lib = await repo.libraryId();
    sub = await repo.createLocalProfile('本地完整配置', localConfig);
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<GenResult> gen() async {
    final r = generateConfig(await repo.buildGenInput(lib));
    expect(r.errors, isEmpty, reason: '${r.errors}');
    return r;
  }

  Map<String, Map> groupsOf(GenResult r) => {
    for (final g in tryLoadYamlMap(r.yaml!)!['proxy-groups'] as List)
      (g as Map)['name'] as String: g,
  };

  test('mode inference follows the SPEC §3.8.2 table', () async {
    final skel = await repo.lenderSkeleton(sub);
    expect(
      mainGroupOf(skel),
      '节点选择',
      reason: 'MATCH → 漏网之鱼 has no nodes, so follow it to 节点选择',
    );
    final modes = inferModes(skel);
    expect(modes['节点选择'], BorrowMode.allNodes);
    expect(
      modes['自动选择'],
      BorrowMode.allNodes,
      reason: 'reachable from the main group: following it would loop',
    );
    expect(modes['香港节点'], BorrowMode.allNodes);
    expect(modes['流媒体'], BorrowMode.followMain);
    expect(modes['OpenAI'], BorrowMode.followMain);
    expect(modes['广告拦截'], BorrowMode.asIs);
    expect(modes['国内网站'], BorrowMode.asIs);
    expect(modes['漏网之鱼'], BorrowMode.asIs);
  });

  test(
    'an own node used on its own runs app map rules, not the borrowed ones',
    () async {
      final id = (await repo.addToLibrary([parseShareLink(mine)])).single;
      await repo.setRuleSource(lib, 'borrow:$sub');
      await repo.setSolo(lib, id);
      final r = await gen();
      final y = tryLoadYamlMap(r.yaml!)!;
      expect(
        [for (final p in y['proxies'] as List) (p as Map)['name']],
        ['我的自建'],
      );
      final g = groupsOf(r);
      expect(g.keys, isNot(contains('流媒体')));
      expect(g.keys, isNot(contains('广告拦截')));
      expect(y['rules'], isNot(contains('DOMAIN-SUFFIX,netflix.com,流媒体')));
      expect(
        y['rules'],
        containsAll(['GEOSITE,cn,DIRECT', 'GEOIP,cn,DIRECT,no-resolve']),
      );

      // The whole library still uses the borrowed rules.
      await repo.setSolo(lib, null);
      expect(groupsOf(await gen()).keys, contains('流媒体'));
    },
  );

  test('a single self-built node gets the local rules, with no lender node anywhere', () async {
    await repo.addToLibrary([parseShareLink(mine)]);
    await repo.setRuleSource(lib, 'borrow:$sub');
    final r = await gen();
    final y = tryLoadYamlMap(r.yaml!)!;

    final names = [for (final p in y['proxies'] as List) (p as Map)['name']];
    expect(names, ['我的自建']);
    expect(r.yaml, isNot(contains('air.example')));

    final g = groupsOf(r);
    expect(g['节点选择']!['proxies'], ['自动选择', '香港节点', 'DIRECT', '我的自建']);
    expect(g['自动选择']!['proxies'], ['我的自建']);
    expect(g['香港节点']!.containsKey('filter'), isFalse);
    expect(g['流媒体']!['proxies'], ['节点选择', 'DIRECT']);
    expect(
      g['OpenAI']!['type'],
      'select',
      reason: 'a follow_main group becomes a select',
    );
    expect(g['OpenAI']!.containsKey('url'), isFalse);
    expect(g['广告拦截']!['proxies'], ['REJECT', 'DIRECT']);

    expect(y['rules'], [
      'RULE-SET,ads,广告拦截',
      'DOMAIN-SUFFIX,netflix.com,流媒体',
      'DOMAIN-SUFFIX,openai.com,OpenAI',
      'DOMAIN-SUFFIX,hk-only.example,节点选择',
      'GEOSITE,cn,国内网站',
      'GEOIP,CN,国内网站',
      'MATCH,漏网之鱼',
    ]);
    expect((y['rule-providers'] as Map).keys, ['ads']);
    expect(
      r.warnings.map((w) => w.message).join('\n'),
      allOf(contains('香港节点'), contains('借用自「本地完整配置」')),
    );
  });

  test('pick mode and user_set survive a lender update; new/removed groups are reported', () async {
    final ids = await repo.addToLibrary([
      parseShareLink(mine),
      parseShareLink(mine2),
    ]);
    await repo.setRuleSource(lib, 'borrow:$sub');
    await expectLater(
      repo.setBorrowEntry(lib, 'OpenAI', BorrowMode.pick),
      throwsStateError,
      reason: 'empty pick',
    );
    await repo.setBorrowEntry(
      lib,
      'OpenAI',
      BorrowMode.pick,
      nodeIds: [ids[1]],
    );
    expect(groupsOf(await gen())['OpenAI']!['proxies'], ['自建二号']);

    final report = await repo.saveLocalYaml(sub, localConfigV2);
    report.borrowerChanges.addAll(await repo.syncBorrowers(sub));
    expect(
      report.borrowerChanges.join('\n'),
      allOf(contains('新增组：游戏'), contains('删除组：流媒体')),
    );

    final map = await repo.borrowMap(lib);
    expect(map['OpenAI']!.mode, BorrowMode.pick);
    expect(map['OpenAI']!.userSet, isTrue);
    expect(map['游戏']!.mode, BorrowMode.followMain);
    expect(map.containsKey('流媒体'), isFalse);

    final g = groupsOf(await gen());
    expect(g['OpenAI']!['proxies'], [
      '自建二号',
    ], reason: 'fallback keeps its type in pick mode');
    expect(g['游戏']!['proxies'], ['节点选择', 'DIRECT']);
  });

  test('stale nodes stay out of automatic groups', () async {
    final ids = await repo.addToLibrary([
      parseShareLink(mine),
      parseShareLink(mine2),
    ]);
    await db.customStatement('UPDATE nodes SET stale = 1 WHERE id = ${ids[1]}');
    await repo.setRuleSource(lib, 'borrow:$sub');
    final g = groupsOf(await gen());
    expect(g['自动选择']!['proxies'], ['我的自建']);
    expect(g['节点选择']!['proxies'], contains('自建二号'));
  });

  test('deleting the lender falls back to the app map template', () async {
    await repo.addToLibrary([parseShareLink(mine)]);
    await repo.setRuleSource(lib, 'borrow:$sub');
    expect(await repo.deleteProfile(sub), ['节点库']);
    final p = await (db.select(
      db.profiles,
    )..where((x) => x.id.equals(lib))).getSingle();
    expect(p.ruleSource, 'template:map');
    final r = await gen();
    expect((tryLoadYamlMap(r.yaml!)!['rules'] as List).last, 'MATCH,节点选择');
  });

  test('a failed lender update keeps the borrower on the old rules', () async {
    await repo.addToLibrary([parseShareLink(mine)]);
    await repo.setRuleSource(lib, 'borrow:$sub');
    final before = (await gen()).yaml;
    await expectLater(
      repo.saveLocalYaml(sub, 'not: [a valid'),
      throwsA(anything),
    );
    expect((await gen()).yaml, before);
  });

  test(
    'only full local YAML can lend; every subscription keeps the map rules',
    () async {
      final full = await repo.createSubscription(
        url: 'https://air.example/sub',
      );
      await repo.applySubscriptionContent(
        full,
        const FetchResult(body: localConfig),
      );
      final b64 = await repo.createSubscription(url: 'https://b64.example/sub');
      await repo.applySubscriptionContent(b64, const FetchResult(body: mine));
      await expectLater(
        repo.setRuleSource(lib, 'borrow:$full'),
        throwsStateError,
      );
      await expectLater(
        repo.setRuleSource(lib, 'borrow:$b64'),
        throwsStateError,
      );
      await expectLater(
        repo.setRuleSource(sub, 'borrow:$sub'),
        throwsStateError,
      );
      for (final id in [full, b64]) {
        await expectLater(
          repo.setRuleSource(id, 'borrow:$sub'),
          throwsStateError,
        );
        await expectLater(
          repo.setRuleSource(id, 'template:bypass_cn'),
          throwsStateError,
        );
        final r = generateConfig(await repo.buildGenInput(id));
        expect(r.errors, isEmpty, reason: '${r.errors}');
        final y = tryLoadYamlMap(r.yaml!)!;
        expect(groupsOf(r).keys, ['节点选择']);
        expect(y['rules'], isNot(contains('DOMAIN-SUFFIX,netflix.com,流媒体')));
        expect((y['rules'] as List).last, 'MATCH,节点选择');
        final p = await (db.select(
          db.profiles,
        )..where((x) => x.id.equals(id))).getSingle();
        expect(p.ruleSource, 'template:map');
      }

      await repo.applySubscriptionContent(
        b64,
        const FetchResult(body: '$mine\n$mine2'),
      );
      final p = await (db.select(
        db.profiles,
      )..where((x) => x.id.equals(b64))).getSingle();
      expect(p.ruleSource, 'template:map');
      final updated = generateConfig(await repo.buildGenInput(b64));
      expect(updated.errors, isEmpty, reason: '${updated.errors}');
      expect(groupsOf(updated).keys, ['节点选择']);
      expect(
        (tryLoadYamlMap(updated.yaml!)!['rules'] as List).last,
        'MATCH,节点选择',
      );
    },
  );

  final core = File('build/core/mimox-core.exe');
  test('real mihomo accepts the borrowed config', () async {
    await repo.addToLibrary([parseShareLink(mine)]);
    await repo.setRuleSource(lib, 'borrow:$sub');
    final r = await gen();
    final dir = await Directory.systemTemp.createTemp('mimox-borrow-v-');
    // Bundled geodata (lib/app/geodata.dart), so validation never downloads.
    for (final f in ['GeoSite.dat', 'geoip.metadb']) {
      File('assets/geo/$f').copySync('${dir.path}/$f');
    }
    final cfg = File('${dir.path}/config.yaml')..writeAsStringSync(r.yaml!);
    final res = await Process.run(core.absolute.path, [
      'validate',
      '-home',
      dir.path,
      '-config',
      cfg.path,
    ]);
    await dir.delete(recursive: true);
    expect(
      '${res.stdout}'.trim(),
      'OK',
      reason: '${res.stdout}${res.stderr}\n${r.yaml}',
    );
  }, skip: core.existsSync() ? false : 'build/core/mimox-core.exe not built');
}
