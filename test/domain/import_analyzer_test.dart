import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/import_analyzer.dart';

const clashYaml = '''
mixed-port: 7890
dns:
  enable: true
proxies:
  - {name: HK, type: ss, server: hk.example.com, port: 8388, cipher: aes-128-gcm, password: p}
  - {name: JP, type: trojan, server: jp.example.com, port: 443, password: p}
  - {name: US, type: trojan, server: us.example.com, port: 443, password: p}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [HK, JP, US, DIRECT]}
  - {name: 中转, type: relay, proxies: [HK, US]}
rules:
  - DOMAIN-SUFFIX,cn,DIRECT
  - MATCH,节点选择
rule-providers:
  ads: {type: http, behavior: domain, url: https://example.com/ads.yaml, interval: 86400}
''';

void main() {
  group('analyzeImport (SPEC §4.1)', () {
    test('Clash YAML is recognised as a whole document', () {
      final items = analyzeImport(clashYaml);
      expect(items.single.kind, ImportKind.clashYaml);
      final p = items.single.profile!;
      expect(p.proxies.map((e) => e['name']), containsAll(['HK', 'JP', 'US']));
      expect(p.rules, ['DOMAIN-SUFFIX,cn,DIRECT', 'MATCH,节点选择']);
      expect(p.extra.keys, containsAll(['mixed-port', 'dns']));
      expect(p.extra.containsKey('proxies'), isFalse);
      expect(p.ruleProviders.keys, ['ads']);
    });

    test('batch paste: each line gets its own result; a bad line does not block the rest', () {
      final items = analyzeImport('''
trojan://pw@a.example.com:443#ok-1
vless://@broken:443#bad
# a comment
ss://YWVzLTEyOC1nY206cGFzcw@b.example.com:8388#ok-2
ssr://whatever
''');
      expect(items.map((e) => e.kind), [ImportKind.node, ImportKind.invalid, ImportKind.node, ImportKind.unsupported]);
      expect(items.map((e) => e.line), [1, 2, 4, 5]);
      expect(items[1].error, contains('missing uuid'));
    });

    test('base64 subscription body is unwrapped once', () {
      final body = base64.encode(utf8.encode('trojan://pw@a.example.com:443#a\ntrojan://pw@b.example.com:443#b'));
      final items = analyzeImport(body);
      expect(items.map((e) => e.node?['name']), ['a', 'b']);
    });

    test('http(s) intent: subscription, proxy node, or ask the user', () {
      ImportKind k(String s) => analyzeImport(s).single.kind;
      expect(k('https://sub.example.com/api/v1/client/subscribe?token=abc'), ImportKind.subscriptionUrl);
      expect(k('https://sub.example.com/link/abc'), ImportKind.subscriptionUrl);
      expect(k('http://user:pass@proxy.example.com:8080#my-http'), ImportKind.node);
      expect(k('http://proxy.example.com:8080'), ImportKind.ambiguousUrl);
      expect(k('https://user:pass@example.com/sub'), ImportKind.ambiguousUrl);
    });

    test('Xray JSON and sing-box JSON are recognised (F-IMP-4 / F-IMP-6)', () {
      final x = analyzeImport('{"outbounds":[{"protocol":"freedom"}]}').single;
      expect([x.kind, x.raw], [ImportKind.invalid, 'Xray JSON']);
      final sBad = analyzeImport('{"outbounds":[{"type":"vless"}]}').single;
      expect([sBad.kind, sBad.raw], [ImportKind.invalid, 'sing-box JSON']);
      final sGood = analyzeImport(
        '{"outbounds":[{"type":"vless","tag":"HK","server":"hk.example.com","server_port":443,"uuid":"11111111-1111-1111-1111-111111111111"}]}',
      ).single;
      expect([sGood.kind, sGood.raw], [ImportKind.singboxJson, 'sing-box JSON']);
      expect(sGood.singboxJson!.nodes.single['name'], 'HK');
    });

    test('display text is redacted', () {
      final item = analyzeImport('https://sub.example.com/api?token=SECRET123&flag=1').single;
      expect(item.raw, isNot(contains('SECRET123')));
      expect(item.raw, contains('flag=1'));
      expect(redact('trojan://mypassword@a.example.com:443#n'), 'trojan://***@a.example.com:443#n');
      expect(redact('vmess://eyJhZGQiOiJ4In0='), 'vmess://***');
    });
  });

  group('Clash profile', () {
    test('relay is converted to a dialer-proxy chain without touching originals', () {
      final p = parseClashProfile(clashYaml);
      final relay = p.groups.firstWhere((g) => g['name'] == '中转');
      expect(relay['type'], 'select');
      expect(relay['proxies'], ['中转 » US']);
      final copy = p.proxies.firstWhere((x) => x['name'] == '中转 » US');
      expect(copy['dialer-proxy'], 'HK');
      expect(copy['server'], 'us.example.com');
      final original = p.proxies.firstWhere((x) => x['name'] == 'US');
      expect(original.containsKey('dialer-proxy'), isFalse);
      expect(p.warnings.single, contains('relay'));
    });

    test('relay through a group in a later hop is refused, not silently changed', () {
      const yaml = '''
proxies:
  - {name: A, type: trojan, server: a, port: 443, password: p}
proxy-groups:
  - {name: G, type: select, proxies: [A]}
  - {name: R, type: relay, proxies: [A, G]}
''';
      expect(() => parseClashProfile(yaml), throwsA(isA<FormatException>()));
    });

    test('provider-only subscription is flagged (SPEC §3.7)', () {
      final p = parseClashProfile('''
proxy-providers:
  air: {type: http, url: https://example.com/p.yaml, interval: 3600}
proxy-groups:
  - {name: PROXY, type: select, use: [air]}
''');
      expect(p.isProviderOnly, isTrue);
    });

    test('duplicate proxy names are rejected', () {
      expect(
        () => parseClashProfile('proxies:\n  - {name: A, type: ss}\n  - {name: A, type: ss}\n'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('duplicate'))),
      );
    });
  });
}
