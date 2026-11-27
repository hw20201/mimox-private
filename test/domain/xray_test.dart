import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/xray.dart';

/// SPEC §6.4 acceptance samples, shared with core/engine/xray_acceptance_test.go.
List<Map<String, Object?>> acceptanceSamples() {
  final doc = jsonDecode(File('plugins/xray/acceptance/samples.json').readAsStringSync()) as Map;
  return [for (final s in doc['samples'] as List) Map<String, Object?>.from(s as Map)];
}

String canon(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return '{${keys.map((k) => '$k:${canon(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(canon).join(',')}]';
  return '$v';
}

/// Real-world-shaped links: every outbound built from them must be accepted
/// by the pinned Xray (checked below when the plugin binary is built).
const xrayLinks = [
  'vless://b831381d-6324-4d53-ad4f-8cda48b30811@a.example.com:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=6ba85179e30d4fc2&type=tcp#reality-vision',
  'vless://b831381d-6324-4d53-ad4f-8cda48b30811@a.example.com:443?encryption=none&security=tls&sni=a.example.com&fp=chrome&alpn=h2%2Chttp%2F1.1&type=xhttp&path=%2Fx&mode=stream-one&extra=%7B%22xPaddingBytes%22%3A%22100-1000%22%7D#xhttp-tls-extra',
  'vless://b831381d-6324-4d53-ad4f-8cda48b30811@a.example.com:443?encryption=none&security=reality&sni=a.example.com&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=ab&type=grpc&serviceName=svc&mode=multi#grpc-reality',
  'vless://b831381d-6324-4d53-ad4f-8cda48b30811@a.example.com:80?encryption=none&type=httpupgrade&path=%2Fup&host=cdn.example.com#httpupgrade',
  'vless://b831381d-6324-4d53-ad4f-8cda48b30811@a.example.com:443?encryption=none&security=tls&sni=a.example.com&pcs=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855&type=ws&path=%2Fws#pinned-ws',
  'trojan://pass%40word@a.example.com:443?sni=a.example.com&type=tcp#trojan-tls',
  'trojan://pw@a.example.com:443?security=tls&sni=a.example.com&type=ws&path=%2Ft&host=a.example.com#trojan-ws',
  'ss://YWVzLTI1Ni1nY206cGFzcw@a.example.com:8388#ss',
  'vless://b831381d-6324-4d53-ad4f-8cda48b30811@a.example.com:2053?encryption=none&type=kcp#kcp',
];

void main() {
  group('share link → Xray outbound', () {
    test('matches the acceptance samples', () {
      for (final s in acceptanceSamples()) {
        expect(canon(xrayOutboundFromLink(s['link'] as String)), canon(s['outbound']), reason: '${s['name']}');
      }
    });

    test('Xray-specific fields survive (reality, xhttp extra, pinned cert)', () {
      final r = xrayOutboundFromLink(xrayLinks[0]);
      final st = r['streamSettings'] as Map;
      expect(st['security'], 'reality');
      expect((st['realitySettings'] as Map)['publicKey'], 'Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw');
      expect((((r['settings'] as Map)['vnext'] as List).single as Map)['users'], [
        {'id': 'b831381d-6324-4d53-ad4f-8cda48b30811', 'encryption': 'none', 'flow': 'xtls-rprx-vision'},
      ]);
      final x = (xrayOutboundFromLink(xrayLinks[1])['streamSettings'] as Map)['xhttpSettings'] as Map;
      expect(x['mode'], 'stream-one');
      expect(x['extra'], {'xPaddingBytes': '100-1000'});
      final pin = (xrayOutboundFromLink(xrayLinks[4])['streamSettings'] as Map)['tlsSettings'] as Map;
      expect(pin['pinnedPeerCertSha256'], startsWith('e3b0c442'));
    });

    test('allowInsecure without a pinned certificate cannot run on Xray', () {
      expect(
        () => xrayOutboundFromLink('vless://b831381d-6324-4d53-ad4f-8cda48b30811@h:443?security=tls&allowInsecure=1#x'),
        throwsFormatException,
      );
      // mihomo still runs it, so the import keeps it as a mihomo-only node.
      final item = classifyLine('vless://b831381d-6324-4d53-ad4f-8cda48b30811@h:443?security=tls&allowInsecure=1#x', 1);
      expect(item.kind, ImportKind.node);
      expect(item.xray, isNull);
      expect(item.xrayOnly, isFalse);
    });

    test('old mKCP header / seed links do not fit Xray 26', () {
      expect(
        () => xrayOutboundFromLink('vless://b831381d-6324-4d53-ad4f-8cda48b30811@h:2053?type=kcp&headerType=wechat-video&seed=s#k'),
        throwsFormatException,
      );
    });

    test('a link mihomo cannot read but Xray can becomes an Xray-only node', () {
      final item = classifyLine(xrayLinks.last, 1); // vless over mKCP
      expect(item.kind, ImportKind.node);
      expect(item.xrayOnly, isTrue);
      expect(item.node!['name'], 'kcp');
      expect(item.node!['server'], 'a.example.com');
      expect((item.xray!['streamSettings'] as Map)['network'], 'kcp');
    });

    test('links round-trip through the outbound', () {
      for (final l in xrayLinks.take(8)) {
        final o = xrayOutboundFromLink(l);
        final back = xrayToLink(o, name: 'n');
        expect(back, isNotNull, reason: l);
        expect(canon(xrayOutboundFromLink(back!)), canon(o), reason: l);
      }
    });
  });

  group('Xray JSON import (F-IMP-6)', () {
    final config = {
      'log': {'loglevel': 'warning'},
      'inbounds': [
        {'port': 10808, 'protocol': 'socks'},
      ],
      'dns': {'servers': ['1.1.1.1']},
      'routing': {'rules': []},
      'outbounds': [
        {'tag': 'proxy', ...xrayOutboundFromLink(xrayLinks[0])},
        {
          'tag': 'xhttp-fm',
          'protocol': 'vless',
          'settings': (xrayOutboundFromLink(xrayLinks[1])['settings']),
          'streamSettings': {
            ...(xrayOutboundFromLink(xrayLinks[1])['streamSettings'] as Map),
            'sockopt': {'tcpFastOpen': true},
          },
        },
        {
          'tag': 'chained',
          ...xrayOutboundFromLink(xrayLinks[5]),
          'proxySettings': {'tag': 'proxy'},
        },
        {'tag': 'direct', 'protocol': 'freedom'},
        {'tag': 'block', 'protocol': 'blackhole'},
      ],
    };

    test('extracts proxy outbounds, lists what it ignores', () {
      final items = analyzeImport(jsonEncode(config));
      expect(items.single.kind, ImportKind.xrayJson);
      final x = items.single.xrayJson!;
      expect([for (final n in x.nodes) n.name], ['proxy', 'xhttp-fm']);
      // The plain reality node maps to mihomo too; the one with sockopt does not.
      expect(x.nodes[0].mihomo, isNotNull);
      expect(x.nodes[0].mihomo!['type'], 'vless');
      expect(x.nodes[1].mihomo, isNull);
      expect(x.nodes[1].outbound.containsKey('tag'), isFalse);
      expect(x.extracted, hasLength(2));
      expect(x.ignored.join('\n'), allOf(contains('routing'), contains('dns'), contains('inbounds'), contains('chained'), contains('direct')));
    });

    test('a config without proxy outbounds is rejected', () {
      final items = analyzeImport(jsonEncode({
        'outbounds': [
          {'protocol': 'freedom'},
        ],
      }));
      expect(items.single.kind, ImportKind.invalid);
    });
  });

  group('plugin config + generator (SPEC §6.4)', () {
    const ep = XrayEndpoint(41000, 'mxuser', 'secretpass');
    final outbound = xrayOutboundFromLink(xrayLinks[0]);

    GenInput input({Map<String, Object?> extra = const {}}) => GenInput(
          baseExtra: extra,
          nodes: [
            GenNode(id: 1, displayName: 'Reality', spec: parseShareLink(xrayLinks[0]), xray: outbound),
            GenNode(id: 2, displayName: 'Plain', spec: parseShareLink(xrayLinks[5])),
          ],
          groups: const [GenGroup(name: 'P', spec: {'type': 'select'}, members: [NodeRef(1), NodeRef(2)])],
          rules: const ['MATCH,P'],
        );

    test('an Xray node becomes a socks5 proxy into the plugin', () {
      final r = generateConfig(input(), xrayEndpoints: {1: ep});
      expect(r.ok, isTrue, reason: '${r.errors}');
      final y = tryLoadYamlMap(r.yaml!)!;
      final proxies = y['proxies'] as List;
      expect(proxies[0], {
        'name': 'Reality', 'type': 'socks5', 'server': '127.0.0.1', 'port': 41000,
        'username': 'mxuser', 'password': 'secretpass', 'udp': true,
      });
      expect((proxies[1] as Map)['type'], 'trojan');
      expect(r.xrayNodeIds, {1});
      final plug = y[xrayPluginKey] as Map;
      final inbound = (plug['inbounds'] as List).single as Map;
      expect(inbound['listen'], '127.0.0.1');
      expect(inbound['port'], 41000);
      expect(((plug['outbounds'] as List).single as Map)['tag'], 'out-1');
      expect(canon(Map.of((plug['outbounds'] as List).single as Map)..remove('tag')), canon(outbound));
    });

    test('no Xray node: no plugin key', () {
      final r = generateConfig(GenInput(
        nodes: [GenNode(id: 2, displayName: 'Plain', spec: parseShareLink(xrayLinks[5]))],
        groups: const [GenGroup(name: 'P', spec: {'type': 'select'}, members: [NodeRef(2)])],
        rules: const ['MATCH,P'],
      ));
      expect(tryLoadYamlMap(r.yaml!)!.containsKey(xrayPluginKey), isFalse);
    });

    test('a subscription cannot inject its own plugin config', () {
      final hostile = {
        xrayPluginKey: {
          'inbounds': [
            {'listen': '0.0.0.0', 'port': 1080, 'protocol': 'socks'},
          ],
        },
      };
      final r = generateConfig(input(extra: hostile), xrayEndpoints: {1: ep});
      final plug = tryLoadYamlMap(r.yaml!)![xrayPluginKey] as Map;
      expect(((plug['inbounds'] as List).single as Map)['listen'], '127.0.0.1');
      final none = generateConfig(GenInput(baseExtra: hostile, nodes: const [], groups: const [], rules: const ['MATCH,DIRECT']));
      expect(tryLoadYamlMap(none.yaml!)!.containsKey(xrayPluginKey), isFalse);
    });

    test('checks without endpoints still generate (placeholders)', () {
      final r = generateConfig(input());
      expect(r.ok, isTrue, reason: '${r.errors}');
      expect(r.xrayPlugin, isNotNull);
    });
  });

  // The pinned Xray must accept every outbound the app builds.
  final bin = File('build/core/xray.exe');
  test('the pinned Xray accepts the generated plugin config', () async {
    final outs = [
      for (final l in xrayLinks) xrayOutboundFromLink(l),
      for (final s in acceptanceSamples()) Map<String, Object?>.from(s['outbound'] as Map),
    ];
    final cfg = xrayPluginConfig([
      for (final (i, o) in outs.indexed) (o, XrayEndpoint(42000 + i, 'u$i', 'p$i')),
    ]);
    final p = await Process.start(bin.absolute.path, ['run', '-test', '-config', 'stdin:']);
    p.stdin.write(jsonEncode(cfg));
    await p.stdin.close();
    final out = await p.stdout.transform(utf8.decoder).join();
    final err = await p.stderr.transform(utf8.decoder).join();
    expect(await p.exitCode, 0, reason: '$out$err');
    expect(out, contains('Configuration OK'));
  }, skip: bin.existsSync() ? false : 'no Xray plugin binary (plugins/xray/build.ps1)');
}
