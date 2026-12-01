import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/rule_template.dart';
import 'package:mimox/domain/share_link.dart';

import 'share_link_test.dart' show samples;

GenNode node(int id, String name, {bool stale = false}) => GenNode(
      id: id,
      displayName: name,
      stale: stale,
      spec: {'name': name, 'type': 'trojan', 'server': 'n$id.example.com', 'port': 443, 'password': 'p'},
    );

GenGroup select(String name, List<MemberRef> members) =>
    GenGroup(name: name, spec: const {'type': 'select'}, members: members);

Map<String, Object?> parsed(GenResult r) => tryLoadYamlMap(r.yaml!)!;

void main() {
  test('output is deterministic and parses back', () {
    GenInput input() => GenInput(
          nodes: [node(1, 'A'), node(2, 'B')],
          groups: [select('PROXY', const [NodeRef(1), NodeRef(2), BuiltinRef('DIRECT')])],
          rules: const ['DOMAIN-SUFFIX,cn,DIRECT', 'MATCH,PROXY'],
        );
    final a = generateConfig(input());
    final b = generateConfig(input());
    expect(a.ok, isTrue, reason: '${a.errors}');
    expect(a.yaml, b.yaml);
    final y = parsed(a);
    expect((y['proxy-groups'] as List).single, {'name': 'PROXY', 'type': 'select', 'proxies': ['A', 'B', 'DIRECT']});
  });

  test('F-SET-2: default DNS only when the source has none; run mode is app-owned', () {
    GenInput input(Map<String, Object?> extra) => GenInput(
          baseExtra: extra,
          nodes: [node(1, 'A')],
          groups: [select('P', const [NodeRef(1)])],
          rules: const ['MATCH,P'],
          managed: const ManagedSettings(mode: 'global'),
        );
    final bare = parsed(generateConfig(input(const {})));
    expect((bare['dns'] as Map)['enable'], isTrue);
    expect((bare['dns'] as Map)['enhanced-mode'], 'fake-ip');
    expect(bare['mode'], 'global');

    final own = parsed(generateConfig(input(const {
      'dns': {'enable': true, 'nameserver': ['1.1.1.1']},
      'mode': 'direct',
    })));
    expect(own['dns'], {'enable': true, 'nameserver': ['1.1.1.1']});
    expect(own['mode'], 'global', reason: 'mode is a managed key');
  });

  test('SPEC §3.9 ⑥: managed keys from the subscription are stripped and replaced', () {
    final r = generateConfig(GenInput(
      baseExtra: const {
        'external-controller': '0.0.0.0:9090',
        'external-controller-unix': '/tmp/evil.sock',
        'secret': '',
        'listeners': [{'name': 'x', 'type': 'socks', 'port': 1080, 'listen': '0.0.0.0'}],
        'tun': {'enable': true},
        'mixed-port': 1234,
        'allow-lan': true,
        'dns': {'enable': true},
      },
      nodes: [node(1, 'A')],
      groups: [select('P', const [NodeRef(1)])],
      rules: const ['MATCH,P'],
      managed: const ManagedSettings(mixedPort: 7891),
    ));
    final y = parsed(r);
    for (final k in ['external-controller', 'external-controller-unix', 'secret', 'listeners']) {
      expect(y.containsKey(k), isFalse, reason: k);
    }
    // TUN is app-owned (F-SET-3): parameters from settings, switch from the platform.
    expect(y['tun'], {'enable': false, 'stack': 'gvisor', 'mtu': 1500, 'dns-hijack': ['any:53', 'tcp://any:53']});
    expect(y['mixed-port'], 7891);
    expect(y['allow-lan'], false);
    expect(y['dns'], {'enable': true}, reason: 'non-managed extras are kept');
  });

  test('SPEC §3.9 ⑦: an empty group is an error, never DIRECT', () {
    final r = generateConfig(GenInput(
      nodes: const [],
      groups: [select('流媒体', const [NodeRef(99)])], // node was deleted
      rules: const ['MATCH,流媒体'],
    ));
    expect(r.ok, isFalse);
    expect(r.errors.single.message, contains('流媒体'));
    expect(r.yaml, isNot(contains('DIRECT')));
  });

  test('groups filled by providers or include-all are not "empty"', () {
    final r = generateConfig(GenInput(
      nodes: const [],
      groups: [const GenGroup(name: 'P', spec: {'type': 'select', 'use': ['air']}, members: [])],
      proxyProviders: const {'air': {'type': 'http', 'url': 'https://example.com/p', 'interval': 3600}},
      rules: const ['MATCH,P'],
    ));
    expect(r.errors, isEmpty);
  });

  test('SPEC §3.4: group additions (head/tail) and orphan fallback', () {
    final r = generateConfig(GenInput(
      nodes: [node(1, 'sub-A'), node(50, '我的自建')],
      groups: [select('节点选择', const [NodeRef(1)]), select('流媒体', const [NodeRef(1)])],
      additions: const [
        GroupAddition(id: 1, groupName: '节点选择', member: NodeRef(50), head: true),
        GroupAddition(id: 2, groupName: '已删除的组', member: NodeRef(50)),
      ],
      rules: const ['MATCH,节点选择'],
    ));
    expect(r.ok, isTrue, reason: '${r.errors}');
    final groups = {for (final g in parsed(r)['proxy-groups'] as List) (g as Map)['name']: g['proxies']};
    expect(groups['节点选择'], ['我的自建', 'sub-A'], reason: 'head addition first; no duplicate from orphan fallback');
    expect(r.orphanedAdditionIds, [2]);
    expect(r.warnings.map((w) => w.message).join(), contains('节点选择'));
  });

  test('append rules land before MATCH; rules after MATCH warn; unknown targets error', () {
    final r = generateConfig(GenInput(
      nodes: [node(1, 'A')],
      groups: [select('P', const [NodeRef(1)])],
      rules: const ['DOMAIN,a.com,P', 'MATCH,P', 'DOMAIN,never.com,P'],
      appendRules: const ['DOMAIN,b.com,DIRECT'],
      prependRules: const ['DOMAIN,c.com,NoSuchGroup'],
    ));
    final rules = parsed(r)['rules'] as List;
    expect(rules.indexOf('DOMAIN,b.com,DIRECT'), rules.indexOf('MATCH,P') - 1);
    expect(r.matchTarget, 'P');
    expect(r.warnings.map((w) => w.message).join(), contains('永远不会命中'));
    expect(r.errors.single.message, contains('NoSuchGroup'));
  });

  test('ruleTarget handles logic rules, no-resolve and SUB-RULE', () {
    expect(ruleTarget('IP-CIDR,10.0.0.0/8,DIRECT,no-resolve'), 'DIRECT');
    expect(ruleTarget('AND,((DOMAIN,a.com),(NETWORK,UDP)),REJECT'), 'REJECT');
    expect(ruleTarget('MATCH,PROXY'), 'PROXY');
    expect(ruleTarget('SUB-RULE,(NETWORK,TCP),sub'), isNull);
  });

  test('proxy names never collide with each other, groups or built-ins', () {
    final r = generateConfig(GenInput(
      nodes: [node(1, 'HK'), node(2, 'HK'), node(3, 'P'), node(4, 'DIRECT')],
      groups: [select('P', const [NodeRef(1), NodeRef(2), NodeRef(3), NodeRef(4)])],
      rules: const ['MATCH,P'],
    ));
    expect(r.nameByNodeId, {1: 'HK', 2: 'HK ②', 3: 'P ②', 4: 'DIRECT ②'});
  });

  test('group cycles are reported', () {
    final r = generateConfig(GenInput(
      nodes: [node(1, 'A')],
      groups: [select('X', const [GroupRef('Y'), NodeRef(1)]), select('Y', const [GroupRef('X')])],
      rules: const ['MATCH,X'],
    ));
    expect(r.errors.map((e) => e.message).join(), contains('循环引用'));
  });

  test('bypass-cn template: offline MetaCubeX GeoSite/GeoIP with Google & Translate before CN', () {
    final nodes = [node(1, 'A'), node(2, 'old', stale: true)];
    final t = buildTemplate(RuleTemplate.bypassCn, nodes);
    final main = t.groups.firstWhere((g) => g.name == mainGroup);
    final auto = t.groups.firstWhere((g) => g.name == autoGroup);
    expect(main.members, contains(const NodeRef(2)));
    expect(auto.members, [const NodeRef(1)]);
    expect(t.ruleProviders, isEmpty);
    expect(t.rules.last, 'MATCH,$mainGroup');
    // Google / Translate / google.cn must precede GEOSITE,cn and GEOIP,cn.
    final cnSiteIdx = t.rules.indexOf('GEOSITE,cn,DIRECT');
    expect(t.rules.indexOf('DOMAIN-SUFFIX,google.cn,$mainGroup'), lessThan(cnSiteIdx));
    expect(t.rules.indexOf('GEOSITE,google,$mainGroup'), lessThan(cnSiteIdx));
  });

  test('fine-grained template: DustinWin .mrs providers and dedicated AI/Google/Media/Telegram groups', () {
    final nodes = [node(1, 'A'), node(2, 'B')];
    final t = buildTemplate(RuleTemplate.fine, nodes);
    final groupNames = [for (final g in t.groups) g.name];
    expect(groupNames, containsAll([mainGroup, autoGroup, fallbackGroup, aiGroup, googleGroup, mediaGroup, telegramGroup, directGroup]));
    expect(t.ruleProviders.keys, containsAll(['dw_ai', 'dw_media', 'dw_proxy', 'dw_cn', 'dw_cnip']));
    final cnIdx = t.rules.indexOf('RULE-SET,dw_cn,$directGroup');
    expect(t.rules.indexOf('DOMAIN-SUFFIX,google.cn,$googleGroup'), lessThan(cnIdx));
    expect(t.rules.indexOf('GEOSITE,google,$googleGroup'), lessThan(cnIdx));
    expect(t.rules.last, 'MATCH,$mainGroup');
  });

  test('default DNS keeps system for proxy endpoints and CN DoH for domestic apps', () {
    final dns = defaultDns();
    expect(dns['respect-rules'], isTrue);
    expect(dns['fake-ip-filter-mode'], 'rule');
    expect(dns['fake-ip-filter'], containsAll(['DOMAIN-SUFFIX,google.cn,fake-ip', 'GEOSITE,cn,real-ip', 'MATCH,fake-ip']));
    expect(dns['default-nameserver'], ['223.5.5.5', '119.29.29.29', 'system']);
    expect(dns['proxy-server-nameserver'], ['system']);
    expect(dns['direct-nameserver'], ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query']);
    expect(dns['nameserver'], ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query']);
    expect(dns['fallback'], isNotEmpty);
    final scoped = defaultDnsWithProxyServerNameservers(['https://1.1.1.1/dns-query']);
    expect(scoped['proxy-server-nameserver'], ['https://1.1.1.1/dns-query']);
    expect(scoped['direct-nameserver'], ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query']);
    expect(scoped['nameserver'], ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query']);
    final ff = dns['fallback-filter'] as Map;
    expect(ff['ipcidr'], contains('203.208.32.0/19'));
    expect(ff['domain'], containsAll(['+.google.cn', '+.googleapis.cn', '+.xn--ngstr-lra8j.com']));
    final cn = dnsPresetConfig(DnsPreset.cnDoh);
    expect(cn['proxy-server-nameserver'], ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query']);
    final overseas = dnsPresetConfig(DnsPreset.overseasDoh);
    expect(overseas['proxy-server-nameserver'], ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query']);
    final sniffer = defaultSniffer();
    expect(sniffer['override-destination'], isTrue);
    expect(((sniffer['sniff'] as Map)['TLS'] as Map)['override-destination'], isTrue);
    expect((sniffer['sniff'] as Map).containsKey('QUIC'), isFalse);
    expect(const ManagedSettings().sniffer, isTrue);
    expect(const ManagedSettings().tunMtu, 1500);
  });

  // Strongest check: the real mihomo accepts what we generate (SPEC §9).
  final core = File('build/core/mimox-core.exe');
  group('mihomo validate (needs build/core/mimox-core.exe)', () {
    Future<void> expectValid(String yaml) async {
      final dir = await Directory.systemTemp.createTemp('mimox-gen-');
      for (final asset in const ['GeoSite.dat', 'geoip.metadb']) {
        final src = File('assets/geo/$asset');
        if (src.existsSync()) src.copySync('${dir.path}/$asset');
      }
      final cfg = File('${dir.path}/config.yaml')..writeAsStringSync(yaml);
      final res = await Process.run(core.absolute.path, ['validate', '-home', dir.path, '-config', cfg.path]);
      expect('${res.stdout}'.trim(), 'OK', reason: '${res.stdout}${res.stderr}\n$yaml');
    }

    test('every share-link sample + bypass-cn template', () async {
      final nodes = <GenNode>[];
      var id = 1;
      for (final link in samples.values.expand((e) => e)) {
        final p = parseShareLink(link);
        nodes.add(GenNode(id: id++, spec: p, displayName: p['name'] as String));
      }
      final t = buildTemplate(RuleTemplate.bypassCn, nodes);
      final r = generateConfig(GenInput(nodes: nodes, groups: t.groups, rules: t.rules, ruleProviders: t.ruleProviders));
      expect(r.ok, isTrue, reason: '${r.errors}');
      await expectValid(r.yaml!);
    });

    test('chained proxy domains auto-inject proxy-server-nameserver-policy with safety guards', () async {
      final nodes = [
        GenNode(
          id: 1,
          displayName: '香港 🇭🇰 100%',
          spec: {
            'name': '香港 🇭🇰 100%',
            'type': 'ss',
            'server': 'front.example.com',
            'port': 8388,
            'cipher': 'aes-128-gcm',
            'password': 'p',
          },
        ),
        GenNode(
          id: 2,
          displayName: 'WG-Surfshark',
          spec: {
            'name': 'WG-Surfshark',
            'type': 'wireguard',
            'server': 'mo-mfm.prod.surfshark.com',
            'port': 51820,
            'ip': '10.14.0.2',
            'private-key': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
            'public-key': 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=',
            'udp': true,
            'dialer-proxy': '香港 🇭🇰 100%',
          },
        ),
        // Same server domain as direct front node -> must NOT get policy (would deadlock).
        GenNode(
          id: 3,
          displayName: 'Shared-Domain-Exit',
          spec: {
            'name': 'Shared-Domain-Exit',
            'type': 'trojan',
            'server': 'front.example.com',
            'port': 443,
            'password': 'p',
            'dialer-proxy': '香港 🇭🇰 100%',
          },
        ),
        // IP literal & LAN domain -> must NOT get policy.
        GenNode(
          id: 4,
          displayName: 'IP-Exit',
          spec: {
            'name': 'IP-Exit',
            'type': 'trojan',
            'server': '62.197.154.42',
            'port': 443,
            'password': 'p',
            'dialer-proxy': '香港 🇭🇰 100%',
          },
        ),
        GenNode(
          id: 5,
          displayName: 'LAN-Exit',
          spec: {
            'name': 'LAN-Exit',
            'type': 'trojan',
            'server': 'wg.local',
            'port': 443,
            'password': 'p',
            'dialer-proxy': '香港 🇭🇰 100%',
          },
        ),
        // Front name containing `&` -> mihomo fragment parser splits on `&`, must be safely skipped.
        GenNode(
          id: 6,
          displayName: 'A&B',
          spec: {
            'name': 'A&B',
            'type': 'ss',
            'server': 'ab.example.com',
            'port': 8388,
            'cipher': 'aes-128-gcm',
            'password': 'p',
          },
        ),
        GenNode(
          id: 7,
          displayName: 'Amp-Exit',
          spec: {
            'name': 'Amp-Exit',
            'type': 'trojan',
            'server': 'amp-exit.example.com',
            'port': 443,
            'password': 'p',
            'dialer-proxy': 'A&B',
          },
        ),
      ];
      final t = buildTemplate(RuleTemplate.bypassCn, nodes);
      final r = generateConfig(
        GenInput(
          nodes: nodes,
          groups: t.groups,
          rules: t.rules,
          ruleProviders: t.ruleProviders,
          // Simulate a subscription DNS that omitted proxy-server-nameserver
          // and already customized a domain policy.
          baseExtra: {
            'dns': {
              'enable': true,
              'nameserver': ['system'],
              'proxy-server-nameserver-policy': {
                'custom.example.com': ['https://9.9.9.9/dns-query'],
              },
            },
          },
        ),
      );
      expect(r.ok, isTrue, reason: '${r.errors}');
      final wgOut = (r.config['proxies'] as List)
          .cast<Map>()
          .firstWhere((p) => p['name'] == 'WG-Surfshark');
      expect(wgOut['mtu'], 1280);
      // Do not force-lock outer endpoint resolution to IPv4; Go engine isolates
      // inner tunnel family from outer dual-stack endpoint failover.
      expect(wgOut.containsKey('ip-version'), isFalse);
      final dns = r.config['dns'] as Map;
      expect(dns['proxy-server-nameserver'], ['system']);
      final policy = dns['proxy-server-nameserver-policy'] as Map;
      final enc = Uri.encodeComponent('香港 🇭🇰 100%');
      expect(policy['mo-mfm.prod.surfshark.com'], [
        'https://1.1.1.1/dns-query#$enc',
        'https://8.8.8.8/dns-query#$enc',
      ]);
      expect(policy['custom.example.com'], ['https://9.9.9.9/dns-query']);
      expect(policy.containsKey('front.example.com'), isFalse);
      expect(policy.containsKey('62.197.154.42'), isFalse);
      expect(policy.containsKey('wg.local'), isFalse);
      expect(policy.containsKey('amp-exit.example.com'), isFalse);
      await expectValid(r.yaml!);
    });

    test('every DNS preset validates in real mihomo', () async {
      final nodes = [node(1, 'US')];
      final t = buildTemplate(RuleTemplate.bypassCn, nodes);
      for (final preset in DnsPreset.values) {
        final r = generateConfig(
          GenInput(
            nodes: nodes,
            groups: t.groups,
            rules: t.rules,
            ruleProviders: t.ruleProviders,
            managed: ManagedSettings(dns: dnsPresetConfig(preset)),
          ),
        );
        expect(r.ok, isTrue, reason: '$preset: ${r.errors}');
        await expectValid(r.yaml!);
      }
    });

    test('fine-grained DustinWin template validates in real mihomo', () async {
      final nodes = [node(1, 'US'), node(2, 'HK')];
      final t = buildTemplate(RuleTemplate.fine, nodes);
      final r = generateConfig(GenInput(nodes: nodes, groups: t.groups, rules: t.rules, ruleProviders: t.ruleProviders));
      expect(r.ok, isTrue, reason: '${r.errors}');
      await expectValid(r.yaml!);
    });

    test('Clash subscription with converted relay', () async {
      final p = parseClashProfile('''
proxies:
  - {name: HK, type: ss, server: hk.example.com, port: 8388, cipher: aes-128-gcm, password: p}
  - {name: US, type: trojan, server: us.example.com, port: 443, password: p}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [HK, US, 中转, DIRECT]}
  - {name: 中转, type: relay, proxies: [HK, US]}
rules:
  - MATCH,节点选择
''');
      var id = 1;
      final nodes = [for (final x in p.proxies) GenNode(id: id++, spec: x, displayName: x['name'] as String)];
      final byName = {for (final n in nodes) n.displayName: n.id};
      MemberRef ref(String s) => byName.containsKey(s)
          ? NodeRef(byName[s]!)
          : (builtinOutbounds.contains(s) ? BuiltinRef(s) : GroupRef(s));
      final groups = [
        for (final g in p.groups)
          GenGroup(
            name: g['name'] as String,
            spec: {for (final e in g.entries) if (e.key != 'name' && e.key != 'proxies') e.key: e.value},
            members: [for (final m in (g['proxies'] as List?) ?? const []) ref(m.toString())],
          ),
      ];
      final r = generateConfig(GenInput(nodes: nodes, groups: groups, rules: p.rules));
      expect(r.ok, isTrue, reason: '${r.errors}');
      await expectValid(r.yaml!);
    });
  }, skip: core.existsSync() ? false : 'run core/build_desktop.ps1 first');
}
