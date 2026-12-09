import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/borrow.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/rule_template.dart';
import 'package:mimox/domain/share_link.dart';

const _localYaml = '''
dns: {enable: true, nameserver: [192.0.2.53]}
custom-field: {keep: original}
proxies:
  - {name: 仅提供方节点, type: trojan, server: lender.example, port: 443, password: lender}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [仅提供方节点, DIRECT]}
  - {name: 媒体自定义, type: select, proxies: [仅提供方节点, DIRECT]}
rules:
  - DOMAIN-SUFFIX,media.example,媒体自定义
  - MATCH,节点选择
''';
const _subscriptionNode = 'trojan://pw@subscription.example:443#订阅节点';
const _globalPrepend = 'DOMAIN,global-first.example,DIRECT';
const _libraryPrepend = 'DOMAIN,library-first.example,REJECT';
const _globalAppend = 'DOMAIN,global-tail.example,DIRECT';
const _libraryAppend = 'DOMAIN,library-tail.example,节点选择';
const _disabledRule = 'DOMAIN,disabled.example,REJECT';

class _Fixture {
  const _Fixture(this.own, this.picks, this.lender, this.subscription);
  final List<int> own;
  final List<int> picks;
  final int lender;
  final int subscription;
}

void main() {
  late AppDb db;
  late ProfileRepo repo;
  late Directory tmp;
  late int lib;

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('mimox-library-map-');
    repo = ProfileRepo(db, tmp);
    lib = await repo.libraryId();
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<void> storedSource(String? source) async {
    // A direct write simulates an old database or a restored archive.
    await (db.update(db.profiles)..where((p) => p.id.equals(lib))).write(
      ProfilesCompanion(ruleSource: Value(source)),
    );
  }

  Future<_Fixture> seed() async {
    final lender = await repo.createLocalProfile('自定义规则', _localYaml);
    final own = await repo.addToLibrary([
      parseShareLink('trojan://pw@a.example:443#自建A'),
      parseShareLink('trojan://pw@b.example:443#自建B'),
      parseShareLink('trojan://pw@c.example:443#独立C'),
    ]);
    await (db.update(db.nodes)..where((n) => n.id.equals(own.first))).write(
      const NodesCompanion(
        remark: Value('自建A别名'),
        favorite: Value(true),
        userPatch: Value('{"udp":false}'),
      ),
    );
    final subscription = await repo.createSubscription(
      url: 'https://subscription.example/nodes',
    );
    await repo.applySubscriptionContent(
      subscription,
      const FetchResult(body: _subscriptionNode),
    );
    final remote = (await repo.nodesOf(subscription)).single;
    final picks = [own[1], remote.id, own[0]];
    await repo.setLibraryPicks(picks);
    await repo.setRuleSource(lib, 'borrow:$lender');
    await repo.setBorrowEntry(lib, '媒体自定义', BorrowMode.pick, nodeIds: [own[1]]);
    await repo.saveSelection(lib, mainGroup, NodeRef(own[1]), fixed: true);
    await repo.addUserRule(null, _globalPrepend, position: 'prepend');
    await repo.addUserRule(lib, _libraryPrepend, position: 'prepend');
    await repo.addUserRule(null, _globalAppend);
    await repo.addUserRule(lib, _libraryAppend);
    final disabled = await repo.addUserRule(lib, _disabledRule);
    await repo.updateUserRule(disabled, enabled: false);
    return _Fixture(own, picks, lender, subscription);
  }

  Map<String, Object?> successful(GenResult result) {
    expect(result.ok, isTrue, reason: '${result.errors}');
    return tryLoadYamlMap(result.yaml!)!;
  }

  Map<String, Object?> expectMap(GenResult result, List<int> nodeIds) {
    final y = successful(result);
    final names = [for (final id in nodeIds) result.nameByNodeId[id]!];
    expect((y['proxies'] as List).map((p) => (p as Map)['name']), names);
    final groups = (y['proxy-groups'] as List).cast<Map>();
    expect(groups.map((g) => g['name']), [mainGroup]);
    expect(groups.single['type'], 'select');
    expect(groups.single['proxies'], names);
    expect(y['dns'], mapDns());
    expect(y['rule-providers'], isNull);
    final rules = (y['rules'] as List).cast<String>();
    expect(rules, contains('GEOSITE,category-ads-all,REJECT'));
    expect(rules, contains('GEOIP,cn,DIRECT,no-resolve'));
    expect(rules.last, 'MATCH,$mainGroup');
    return y;
  }

  test(
    'a new library stores map and generates one exit with app DNS',
    () async {
      final own = await repo.addToLibrary([
        parseShareLink('trojan://pw@own.example:443#自建'),
      ]);
      final row = await (db.select(
        db.profiles,
      )..where((p) => p.id.equals(lib))).getSingle();
      expect(row.ruleSource, 'template:map');
      final input = await repo.buildGenInput(lib);
      expect(input.dnsDefaults, mapDns());
      expectMap(generateConfig(input), own);
    },
  );

  test('old library sources generate map without rewriting ordered picks, solo or user data', () async {
    final fixture = await seed();
    for (final source in <String?>[
      null,
      'template:bypass_cn',
      'template:fine',
      'template:global',
    ]) {
      await storedSource(source);
      final before = await dumpDb(db);
      expect(await repo.libraryId(), lib);
      expectMap(generateConfig(await repo.buildGenInput(lib)), fixture.picks);
      expect(await repo.libraryPickIds(), fixture.picks);
      expect(await dumpDb(db), before, reason: 'whole library: $source');

      // The solo node is deliberately absent from the ordered library picks.
      await repo.setSolo(lib, fixture.own.last);
      final soloBefore = await dumpDb(db);
      expectMap(generateConfig(await repo.buildGenInput(lib)), [
        fixture.own.last,
      ]);
      expect(await dumpDb(db), soloBefore, reason: 'solo: $source');
      await repo.setSolo(lib, null);
      expect(await dumpDb(db), before);
    }
  });

  test(
    'local borrowing and its user-set mapping survive a map solo round trip',
    () async {
      final fixture = await seed();
      final before = await dumpDb(db);
      final result = generateConfig(await repo.buildGenInput(lib));
      final borrowed = successful(result);
      final groups = (borrowed['proxy-groups'] as List).cast<Map>();
      final media = groups.singleWhere((g) => g['name'] == '媒体自定义');
      expect(media['proxies'], [result.nameByNodeId[fixture.own[1]], 'DIRECT']);
      expect(borrowed['rules'], contains('DOMAIN-SUFFIX,media.example,媒体自定义'));
      expect(borrowed['proxies'].toString(), isNot(contains('lender.example')));
      final mapping = (await repo.borrowMap(lib))['媒体自定义']!;
      expect(mapping.mode, BorrowMode.pick);
      expect(mapping.nodeIds, [fixture.own[1]]);
      expect(mapping.userSet, isTrue);
      expect(await dumpDb(db), before);

      await repo.setSolo(lib, fixture.own.last);
      final soloBefore = await dumpDb(db);
      expectMap(generateConfig(await repo.buildGenInput(lib)), [
        fixture.own.last,
      ]);
      expect(await dumpDb(db), soloBefore);
      await repo.setSolo(lib, null);
      expect(
        successful(generateConfig(await repo.buildGenInput(lib))),
        borrowed,
      );
      expect(await repo.rawText(fixture.lender), _localYaml);
      expect(await dumpDb(db), before);
    },
  );

  test(
    'rejected library templates leave the source and borrow map intact',
    () async {
      await seed();
      final before = await dumpDb(db);
      for (final source in [
        'template:bypass_cn',
        'template:fine',
        'template:global',
      ]) {
        await expectLater(repo.setRuleSource(lib, source), throwsStateError);
        expect(await dumpDb(db), before, reason: source);
      }
    },
  );

  test(
    'an invalid borrowed source falls back to map without changing raw data',
    () async {
      final fixture = await seed();
      await storedSource('borrow:999999');
      final before = await dumpDb(db);
      final result = generateConfig(await repo.buildGenInput(lib));
      expectMap(result, fixture.picks);
      expect(
        result.warnings.map((w) => w.message).join('\n'),
        contains('原规则来源已不可用'),
      );
      expect(await dumpDb(db), before);
    },
  );

  test(
    'global and library user rules keep prepend and pre-MATCH ordering',
    () async {
      final fixture = await seed();
      await storedSource('template:fine');
      final before = await dumpDb(db);
      final y = expectMap(
        generateConfig(await repo.buildGenInput(lib)),
        fixture.picks,
      );
      final rules = (y['rules'] as List).cast<String>();
      expect(rules.take(3), [
        _globalPrepend,
        _libraryPrepend,
        'GEOSITE,private,DIRECT',
      ]);
      expect(rules.skip(rules.length - 3), [
        _globalAppend,
        _libraryAppend,
        'MATCH,$mainGroup',
      ]);
      expect(rules, isNot(contains(_disabledRule)));
      expect(await dumpDb(db), before);
    },
  );

  test(
    'a rule aimed at a retired template group reports an error and survives',
    () async {
      await seed();
      await storedSource('template:fine');
      const raw = 'DOMAIN,ai-only.example,AI 服务';
      final id = await repo.addUserRule(lib, raw);
      final before = await dumpDb(db);
      final input = await repo.buildGenInput(lib);
      expect(input.groups.map((g) => g.name), [mainGroup]);
      expect(input.appendRules, contains(raw));
      final result = generateConfig(input);
      expect(result.ok, isFalse);
      expect(
        result.errors.map((e) => e.message).join('\n'),
        allOf(contains('AI 服务'), contains('不存在')),
      );
      final stored = await (db.select(
        db.rules,
      )..where((r) => r.id.equals(id))).getSingle();
      expect(stored.raw, raw);
      expect(stored.enabled, isTrue);
      expect(await dumpDb(db), before);
    },
  );

  test(
    'a legacy fine backup restores all raw data and still generates map',
    () async {
      final fixture = await seed();
      await storedSource('template:fine');
      await repo.setSolo(lib, fixture.own.last);
      final before = await dumpDb(db);
      final home = await Directory('${tmp.path}/mihomo').create();
      final bytes = await buildBackup(
        db: db,
        dataDir: tmp,
        mihomoHome: home,
        settings: {'ui.lang': 'zh'},
      );
      expect(await dumpDb(db), before);
      final contents = readBackup(bytes);
      expect(contents.tables, before);

      final restoredDb = AppDb(NativeDatabase.memory());
      final restoredDir = await Directory.systemTemp.createTemp(
        'mimox-library-restored-',
      );
      try {
        await restoreBackup(
          contents,
          db: restoredDb,
          dataDir: restoredDir,
          mihomoHome: Directory('${restoredDir.path}/mihomo'),
        );
        final restored = ProfileRepo(restoredDb, restoredDir);
        expect(await restored.libraryId(), lib);
        expect(await dumpDb(restoredDb), before);
        expect(await restored.libraryPickIds(), fixture.picks);
        expect(await restored.rawText(fixture.lender), _localYaml);
        expect(await restored.rawText(fixture.subscription), _subscriptionNode);
        expectMap(generateConfig(await restored.buildGenInput(lib)), [
          fixture.own.last,
        ]);
        expect(await dumpDb(restoredDb), before);
      } finally {
        await restoredDb.close();
        await restoredDir.delete(recursive: true);
      }
    },
  );
}
