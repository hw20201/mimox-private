import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/desktop_core.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/overrides.dart';
import 'package:mimox/domain/share_link.dart';

final coreExe = File('build/core/mimox-core.exe');
final hasCore = coreExe.existsSync();

/// Validation and tools through the real desktop core; no start / stop.
class TestCore extends CoreController {
  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  Future<bool> start(StartRequest req) async => false;
  @override
  Future<void> stop({String? traceId}) async {}
  @override
  bool get isRunning => false;
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  Future<String?> reload(String configYaml) async => 'not running';
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) => desktopCall(coreExe.absolute.path, request);

  @override
  Future<String?> validate(String configYaml) async {
    if (!hasCore) return null;
    final dir = await Directory.systemTemp.createTemp('mimox-m3-v-');
    try {
      for (final f in ['GeoSite.dat', 'geoip.metadb']) {
        File('assets/geo/$f').copySync('${dir.path}/$f');
      }
      final cfg = File('${dir.path}/config.yaml')..writeAsStringSync(configYaml);
      final r = await Process.run(coreExe.absolute.path, ['validate', '-home', dir.path, '-config', cfg.path]);
      final out = '${r.stdout}'.trim();
      return out == 'OK' ? null : '$out${r.stderr}';
    } finally {
      await dir.delete(recursive: true);
    }
  }
}

const airport = '''
mixed-port: 7777
log-level: info
dns:
  enable: true
  nameserver: [https://1.1.1.1/dns-query]
  fallback: [8.8.8.8]
hosts:
  a.example: 1.2.3.4
proxies:
  - {name: 香港 01, type: trojan, server: hk1.air.example, port: 443, password: p}
  - {name: 日本 01, type: trojan, server: jp1.air.example, port: 443, password: p}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [香港 01, 日本 01, DIRECT]}
  - {name: 国内, type: select, proxies: [DIRECT, 节点选择]}
rules:
  - DOMAIN-SUFFIX,cn,国内
  - MATCH,节点选择
''';

void main() {
  late AppDb db;
  late ProfileRepo repo;
  late ConfigApplier applier;
  late Directory tmp;
  late int sub;

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('mimox-m3-');
    final core = TestCore();
    repo = ProfileRepo(db, tmp, validator: core.validate);
    applier = ConfigApplier(repo, core, tmp);
    await repo.libraryId();
    sub = await repo.createSubscription(url: 'https://air.example/sub', name: '机场A');
    await repo.applySubscriptionContent(sub, const FetchResult(body: airport));
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Map<String, Object?> yamlOf(ApplyOutcome o) => plain(tryLoadYamlMap(o.gen!.yaml!)) as Map<String, Object?>;

  group('yaml_merge follows Clash Verge Rev', () {
    final base = <String, Object?>{
      'dns': {'enable': true, 'nameserver': ['a'], 'fallback-filter': {'geoip': true}},
      'hosts': {'x': '1.1.1.1'},
      'tun': {'stack': 'system', 'mtu': 1500},
      'rules': ['DOMAIN,a,DIRECT', 'MATCH,P'],
      'proxies': [{'name': 'p1'}],
    };

    test('maps merge, lists replace, dns one level, hosts replaced, keys lowercased', () {
      final out = applyMerge(base, {
        'DNS': {'nameserver': ['b'], 'fallback-filter': {'ipcidr': ['240.0.0.0/4']}},
        'hosts': {'y': '2.2.2.2'},
        'tun': {'mtu': 9000},
        'rules': ['MATCH,DIRECT'],
      });
      final dns = out['dns'] as Map;
      expect(dns['enable'], true);
      expect(dns['nameserver'], ['b']);
      expect(dns['fallback-filter'], {'ipcidr': ['240.0.0.0/4']}, reason: 'CVR extends dns one level only');
      expect(out['hosts'], {'y': '2.2.2.2'});
      expect(out['tun'], {'stack': 'system', 'mtu': 9000});
      expect(out['rules'], ['MATCH,DIRECT']);
    });

    test('prepend- / append- keys; append-rules lands before MATCH', () {
      final out = applyMerge(base, {
        'prepend-rules': ['DOMAIN,first,DIRECT'],
        'append-rules': ['DOMAIN,last,DIRECT'],
        'append-proxies': [{'name': 'p2'}],
        'prepend-proxy-groups': [{'name': 'G', 'type': 'select', 'proxies': ['p2']}],
      });
      expect(out['rules'], ['DOMAIN,first,DIRECT', 'DOMAIN,a,DIRECT', 'DOMAIN,last,DIRECT', 'MATCH,P']);
      expect(out['proxies'], [{'name': 'p1'}, {'name': 'p2'}]);
      expect((out['proxy-groups'] as List).single, {'name': 'G', 'type': 'select', 'proxies': ['p2']});
      expect(out.keys.any((k) => k.startsWith('prepend-') || k.startsWith('append-')), isFalse);
    });

    test('+key / key+ / key! operators', () {
      final out = applyMerge(base, {
        '+rules': ['DOMAIN,head,DIRECT'],
        'rules+': ['DOMAIN,tail,DIRECT'],
        'tun!': {'stack': 'gvisor'},
        'dns': {'nameserver+': ['c']},
      });
      expect(out['rules'], ['DOMAIN,head,DIRECT', 'DOMAIN,a,DIRECT', 'DOMAIN,tail,DIRECT', 'MATCH,P']);
      expect(out['tun'], {'stack': 'gvisor'});
      expect((out['dns'] as Map)['nameserver'], ['a', 'c']);
    });
  });

  test('visual override: rules, groups, proxies, dns; tun switch ignored', () {
    final notes = <String>[];
    final out = applyVisual({
      'proxies': [{'name': 'a'}, {'name': 'b'}],
      'proxy-groups': [
        {'name': 'S', 'type': 'select', 'proxies': ['a', 'b']},
        {'name': 'Old', 'type': 'select', 'proxies': ['a']},
      ],
      'rules': ['DOMAIN,x,Old', 'MATCH,S'],
    }, {
      'prependRules': ['DOMAIN,p,S'],
      'appendRules': ['DOMAIN,q,S'],
      'deleteRules': ['DOMAIN,x,Old'],
      'deleteGroups': ['Old'],
      'deleteProxies': ['b'],
      'appendProxies': [{'name': 'c', 'type': 'socks5', 'server': '1.1.1.1', 'port': 1}],
      'addGroups': [{'name': 'New', 'type': 'select', 'proxies': ['a', 'c']}],
      'patchGroups': {'S': {'type': 'url-test', 'url': 'https://x/'}},
      'tun': {'enable': true, 'mtu': 1400},
      'bogus': 1,
    }, notes);
    expect(out['rules'], ['DOMAIN,p,S', 'DOMAIN,q,S', 'MATCH,S']);
    final groups = {for (final g in out['proxy-groups'] as List) (g as Map)['name']: g};
    expect(groups.keys, ['New', 'S']);
    expect(groups['S']!['type'], 'url-test');
    expect(groups['S']!['proxies'], ['a'], reason: 'b is deleted everywhere');
    expect(groups['New']!['proxies'], ['c', 'a'], reason: 'like CVR, new proxies join the first select group');
    expect(out['tun'], {'mtu': 1400});
    expect(notes.single, contains('bogus'));
  });

  group('override layer in the apply pipeline (SPEC §3.9 ④)', () {
    setUp(() async {
      sub = await repo.createLocalProfile('机场A', airport);
    });
    test('merge adds a group and a rule; managed keys stay app-owned', () async {
      await repo.saveOverride(name: 'AI 分流', kind: OverrideKind.merge, content: '''
mixed-port: 1234
external-controller: 0.0.0.0:9090
tun: {enable: true, stack: system}
prepend-proxy-groups:
  - {name: AI, type: select, proxies: [日本 01, 节点选择]}
prepend-rules:
  - DOMAIN-SUFFIX,openai.com,AI
''');
      final o = await applier.build(sub, managed: const ManagedSettings(mixedPort: 7897));
      expect(o.ok, isTrue, reason: '${o.layer} ${o.error}');
      final y = yamlOf(o);
      expect(y['mixed-port'], 7897);
      expect(y.containsKey('external-controller'), isFalse);
      expect(y['tun'], {'enable': false, 'stack': 'system', 'mtu': 1500, 'dns-hijack': ['any:53', 'tcp://any:53']}, reason: 'override may pick the stack, never the switch');
      expect((y['rules'] as List).first, 'DOMAIN-SUFFIX,openai.com,AI');
      expect((y['proxy-groups'] as List).first, containsPair('name', 'AI'));
      expect(await applier.core.validate(o.gen!.yaml!), isNull);
    });

    test('scope: a profile override only applies to its profile; disabled ones never', () async {
      final other = await repo.createSubscription(url: 'https://b.example/sub', name: 'B');
      await repo.applySubscriptionContent(other, const FetchResult(body: airport));
      await repo.saveOverride(name: 'only B', kind: OverrideKind.merge, content: 'log-level: debug', profileId: other);
      final off = await repo.saveOverride(name: 'off', kind: OverrideKind.merge, content: 'log-level: error');
      await repo.setOverrideEnabled(off, false);
      expect(yamlOf(await applier.build(sub))['log-level'], 'info');
      expect(yamlOf(await applier.build(other))['log-level'], 'debug');
    });

    test('failures name the override or the broken item', () async {
      final bad = await repo.saveOverride(name: '坏的', kind: OverrideKind.merge, content: 'a: [1');
      var o = await applier.build(sub);
      expect(o.layer, '覆写');
      expect(o.error, contains('坏的'));
      await repo.deleteOverride(bad);
      await repo.saveOverride(name: '删组', kind: OverrideKind.visual, content: 'deleteGroups: [国内]');
      o = await applier.build(sub);
      expect(o.layer, '覆写后检查');
      expect(o.error, contains('国内'));
    });

    test('Clash Verge Rev style script, run in the core sandbox', () async {
      await repo.saveOverride(name: '脚本', kind: OverrideKind.script, content: r'''
function main(config, profileName) {
  console.log("profile:", profileName);
  const all = config.proxies.map(p => p.name);
  config["proxy-groups"].push({ name: "自动", type: "url-test", url: "https://www.gstatic.com/generate_204", interval: 300, proxies: all });
  config.rules.unshift("DOMAIN-SUFFIX,github.com,自动");
  config["mixed-port"] = 1;          // managed: ignored
  return config;
}''');
      // Merge runs before scripts regardless of creation order.
      await repo.saveOverride(name: '合并', kind: OverrideKind.merge, content: 'log-level: warning');
      final o = await applier.build(sub);
      expect(o.ok, isTrue, reason: '${o.layer} ${o.error}');
      final y = yamlOf(o);
      expect(y['log-level'], 'warning');
      expect(y['mixed-port'], 7890);
      expect((y['rules'] as List).first, 'DOMAIN-SUFFIX,github.com,自动');
      expect(o.scriptLogs.values.single, ['profile: 机场A']);
      expect(await applier.core.validate(o.gen!.yaml!), isNull);
    }, skip: hasCore ? false : 'core not built');

    test('a runaway script fails after the time limit', () async {
      await repo.saveOverride(name: '死循环', kind: OverrideKind.script, content: 'function main(c){ for(;;){} }');
      final o = await applier.build(sub);
      expect(o.layer, '覆写');
      expect(o.error, contains('死循环'));
    }, skip: hasCore ? false : 'core not built');
  });

  test('user rules: append lands before MATCH, global rules apply everywhere', () async {
    sub = await repo.createLocalProfile('完整规则配置', airport);
    await repo.addUserRule(sub, 'DOMAIN,mine.example,DIRECT');
    await repo.addUserRule(null, 'DOMAIN,global.example,节点选择', position: 'prepend');
    final off = await repo.addUserRule(sub, 'DOMAIN,off.example,DIRECT');
    await repo.updateUserRule(off, enabled: false);
    final rules = yamlOf(await applier.build(sub))['rules'] as List;
    expect(rules, [
      'DOMAIN,global.example,节点选择',
      'DOMAIN-SUFFIX,cn,国内',
      'DOMAIN,mine.example,DIRECT',
      'MATCH,节点选择',
    ]);
  });

  test('local YAML profile: raw edit keeps node ids and user data', () async {
    final id = await repo.createLocalProfile('本地', airport);
    final hk = (await repo.nodesOf(id)).firstWhere((n) => n.upstreamName == '香港 01');
    await repo.setRemark(hk.id, '我的香港');
    final edited = airport.replaceFirst('香港 01', '香港 01 改名').replaceFirst('[香港 01,', '[香港 01 改名,');
    await repo.saveLocalYaml(id, edited);
    final after = await repo.node(hk.id);
    expect(after?.upstreamName, '香港 01 改名');
    expect(after?.remark, '我的香港');
    expect(await repo.rawText(id), edited);
    expect(() => repo.saveLocalYaml(id, edited.replaceFirst('MATCH,节点选择', 'MATCH,不存在')), throwsA(isA<ProfileRejected>()));
    expect(await repo.rawText(id), edited, reason: 'a rejected edit keeps the old text');
  });

  test('cross-subscription composition: a node of B joins a group of A (F-PRO-9)', () async {
    final b = await repo.createSubscription(url: 'https://b.example/sub', name: 'B');
    await repo.applySubscriptionContent(b, const FetchResult(body: 'trojan://pw@b1.example:443#B 的节点'));
    final bNode = (await repo.nodesOutside(sub)).firstWhere((e) => e.$1.id == b).$2.single;
    await repo.addToGroup(sub, '节点选择', bNode.id);
    final y = yamlOf(await applier.build(sub));
    final sel = (y['proxy-groups'] as List).firstWhere((g) => (g as Map)['name'] == '节点选择') as Map;
    expect(sel['proxies'], contains('B 的节点'));
    expect((y['proxies'] as List).map((p) => (p as Map)['name']), contains('B 的节点'));
    expect((await repo.additionsOf(sub)).single.$2?.id, bNode.id);
  });

  test('library picks: subscription nodes join the library and follow it (M3.2 R7)', () async {
    final lib = await repo.libraryId();
    final own = (await repo.addToLibrary([parseShareLink('trojan://pw@own.example:443#自建 01')])).single;
    final subNodes = await repo.nodesOf(sub);
    await repo.addLibraryPick(subNodes.first.id);
    final y = yamlOf(await applier.build(lib));
    final names = (y['proxies'] as List).map((p) => (p as Map)['name']).toList();
    expect(names, containsAll(['自建 01', subNodes.first.upstreamName]));
    expect(names.length, 2);
    // A pick is user data: the node survives when the subscription drops it.
    await repo.applySubscriptionContent(sub, const FetchResult(body: 'trojan://pw@other.example:443#新节点'));
    final kept = await repo.node(subNodes.first.id);
    expect(kept?.stale, isTrue);
    // Deleting the node removes the pick.
    await repo.deleteNodes([subNodes.first.id]);
    expect(await repo.libraryPickIds(), [own]);
  });

  test('own nodes can leave the library and still run alone (M3.4)', () async {
    final lib = await repo.libraryId();
    final ids = await repo.addToLibrary([
      parseShareLink('trojan://pw@a.example:443#自建 A'),
      parseShareLink('trojan://pw@b.example:443#自建 B'),
    ]);
    // New own nodes join the library.
    expect(await repo.libraryPickIds(), ids);
    // A blocked node is taken out: the library runs without it…
    await repo.removeLibraryPick(ids[0]);
    var names = (yamlOf(await applier.build(lib))['proxies'] as List).map((p) => (p as Map)['name']).toList();
    expect(names, ['自建 B']);
    // …but the node is kept and can still be used on its own.
    expect((await repo.node(ids[0])), isNotNull);
    await repo.setSolo(lib, ids[0]);
    names = (yamlOf(await applier.build(lib))['proxies'] as List).map((p) => (p as Map)['name']).toList();
    expect(names, ['自建 A']);
    await repo.setSolo(lib, null);
    // Putting it back appends it.
    await repo.addLibraryPick(ids[0]);
    expect(await repo.libraryPickIds(), [ids[1], ids[0]]);
  });

  test('older data: own nodes move into the library (schema 4)', () async {
    final ids = await repo.addToLibrary([parseShareLink('trojan://pw@c.example:443#自建 C')]);
    final subPick = (await repo.nodesOf(sub)).first.id;
    // As schema 3 stored it: only subscription picks in library_picks.
    await repo.setLibraryPicks([subPick]);
    await db.ownNodesIntoLibrary();
    expect(await repo.libraryPickIds(), [ids.single, subPick]);
  });

  test('advanced settings reach the config; managed keys stay managed (M3.3 R7)', () async {
    final y = yamlOf(await applier.build(sub,
        managed: const ManagedSettings(advanced: {
          'unified-delay': true,
          'dns': {'enhanced-mode': 'redir-host'},
          'port': 7801,
          'tun': {'endpoint-independent-nat': true, 'enable': true},
          'profile': {'store-fake-ip': false},
          'mixed-port': 1,
        })));
    expect(y['unified-delay'], true);
    expect((y['dns'] as Map)['enhanced-mode'], 'redir-host');
    expect(y['port'], 7801);
    expect((y['tun'] as Map)['endpoint-independent-nat'], true);
    expect((y['tun'] as Map)['enable'], false); // the platform owns the switch
    expect((y['profile'] as Map)['store-fake-ip'], false);
    expect(y['mixed-port'], isNot(1));
  });

  test('single own node runs alone with library rules (M3.3 R6)', () async {
    final lib = await repo.libraryId();
    final ids = await repo.addToLibrary([
      parseShareLink('trojan://pw@a.example:443#自建 A'),
      parseShareLink('trojan://pw@b.example:443#自建 B'),
    ]);
    await repo.setSolo(lib, ids[1]);
    final names = (yamlOf(await applier.build(lib))['proxies'] as List).map((p) => (p as Map)['name']).toList();
    expect(names, ['自建 B']);
    await repo.setSolo(lib, null);
    final all = (yamlOf(await applier.build(lib))['proxies'] as List).length;
    expect(all, 2);
  });

  test('encrypted backup restores into a fresh install', () async {
    // Some user data of every kind.
    await repo.addToLibrary([parseShareLink('trojan://pw@me.example:443#自建')]);
    await repo.saveOverride(name: 'm', kind: OverrideKind.merge, content: 'log-level: debug');
    await repo.addUserRule(sub, 'DOMAIN,mine.example,DIRECT');
    await repo.setFavorite((await repo.nodesOf(sub)).first.id, true);
    await repo.saveSelection(sub, '节点选择', const BuiltinRef('DIRECT'));
    final home = Directory('${tmp.path}/home')..createSync();
    File('${home.path}/ruleset/ads.mrs')
      ..createSync(recursive: true)
      ..writeAsStringSync('rules');
    File('${home.path}/GeoSite.dat').writeAsStringSync('big');
    final before = await applier.build(sub);

    final zip = await buildBackup(db: db, dataDir: tmp, mihomoHome: home, settings: {'ui.lang': 'en'});
    final plainFile = File('${tmp.path}/b.zip')..writeAsBytesSync(zip);
    final sealed = '${tmp.path}/b.mimoxbak';
    if (hasCore) {
      expect(await applier.core.seal(plainFile.path, sealed, '正确的口令'), isNull);
      expect(File(sealed).readAsBytesSync().length, greaterThan(zip.length));
      expect(await applier.core.seal(sealed, '${tmp.path}/x.zip', '错的', open: true), contains('wrong passphrase'));
      expect(await applier.core.seal(sealed, '${tmp.path}/back.zip', '正确的口令', open: true), isNull);
    } else {
      plainFile.copySync('${tmp.path}/back.zip');
    }

    // A fresh install: new database, new directories.
    final db2 = AppDb(NativeDatabase.memory());
    final tmp2 = await Directory.systemTemp.createTemp('mimox-m3-fresh-');
    final home2 = Directory('${tmp2.path}/mihomo');
    try {
      final c = readBackup(File('${tmp.path}/back.zip').readAsBytesSync());
      final subRow = await (db.select(db.profiles)..where((p) => p.id.equals(sub))).getSingle();
      expect(c.settings, {'ui.lang': 'en'});
      expect(c.files.keys, containsAll(['mihomo/ruleset/ads.mrs', subRow.rawRelPath!]));
      expect(c.files.keys, isNot(contains('mihomo/GeoSite.dat')));
      await restoreBackup(c, db: db2, dataDir: tmp2, mihomoHome: home2);
      expect(File('${home2.path}/ruleset/ads.mrs').readAsStringSync(), 'rules');
      expect(jsonEncode(await dumpDb(db2)), jsonEncode(await dumpDb(db)));

      final repo2 = ProfileRepo(db2, tmp2);
      final after = await ConfigApplier(repo2, TestCore(), tmp2).build(sub);
      expect(after.gen!.yaml, before.gen!.yaml, reason: 'byte-identical config after restore');
      expect(await repo2.selections(sub), isNotEmpty);
      expect(await repo2.rawText(sub), airport);
    } finally {
      await db2.close();
      await tmp2.delete(recursive: true);
    }
  });

  test('backup reader refuses foreign or unsafe archives', () {
    expect(() => readBackup(utf8.encode('not a zip')), throwsA(isA<BackupException>()));
  });
}

