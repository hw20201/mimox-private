import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/singbox.dart';
import 'package:mimox/domain/xray.dart';
import '../support/desktop_core_binary.dart';
import '../support/desktop_xray_binary.dart';

void main() {
  test('share links parse ECH (domain+DoH, bare domain, boolean, static base64) for both mihomo and Xray', () {
    const dohLink =
        'vless://c6596fbf-acc5-42d7-8db0-720859c93645@cf.example.com:443?type=ws&path=%2Fws&security=tls&sni=my.workers.dev&fp=chrome&ech=cloudflare-ech.com%2Bhttps%3A%2F%2F223.5.5.5%2Fdns-query&echForceQuery=full#CF-ECH';
    final m = parseShareLink(dohLink);
    expect(m['ech-opts'], {'enable': true, 'query-server-name': 'cloudflare-ech.com'});

    final x = xrayOutboundFromLink(dohLink);
    final tls = ((x['streamSettings'] as Map)['tlsSettings'] as Map);
    expect(tls['echConfigList'], 'cloudflare-ech.com+https://223.5.5.5/dns-query');
    expect(tls['echForceQuery'], 'full');

    // Bare domain ECH auto-expands to DoH format for Xray while staying query-server-name for mihomo.
    const bareLink =
        'trojan://secret@cf.example.com:443?security=tls&sni=my.workers.dev&ech=cloudflare-ech.com#Tr-ECH';
    final tm = parseShareLink(bareLink);
    expect(tm['ech-opts'], {'enable': true, 'query-server-name': 'cloudflare-ech.com'});
    final tx = xrayOutboundFromLink(bareLink);
    expect(((tx['streamSettings'] as Map)['tlsSettings'] as Map)['echConfigList'],
        'cloudflare-ech.com+https://223.5.5.5/dns-query');

    // Lossless export & mihomo -> Xray conversion keeps ECH intact.
    final exported = exportShareLink(tm);
    expect(exported.lostFields, isEmpty);
    expect(exported.link, contains('ech=cloudflare-ech.com'));
    final fromM = xrayOutboundFromMihomo(tm);
    expect(fromM, isNotNull);
    expect(((fromM!['streamSettings'] as Map)['tlsSettings'] as Map)['echConfigList'],
        'cloudflare-ech.com+https://223.5.5.5/dns-query');

    // Hysteria2 & TUIC ECH
    final hy2 = parseShareLink('hysteria2://pw@hy.example.com:443/?sni=hy.example.com&ech=cloudflare-ech.com#Hy2');
    expect(hy2['ech-opts'], {'enable': true, 'query-server-name': 'cloudflare-ech.com'});
    final hy2X = xrayHysteria2FromMihomo(hy2);
    expect(((hy2X['streamSettings'] as Map)['tlsSettings'] as Map)['echConfigList'],
        'cloudflare-ech.com+https://223.5.5.5/dns-query');

    final tuic = parseShareLink('tuic://c6596fbf-acc5-42d7-8db0-720859c93645:pw@t.example.com:443?sni=t.example.com&ech=1#Tuic');
    expect(tuic['ech-opts'], {'enable': true});
  });

  test('sing-box JSON imports tls.ech (query_server_name and PEM config) into mihomo ech-opts', () {
    final res = analyzeSingboxJson({
      'outbounds': [
        {
          'type': 'vless',
          'tag': 'SB-ECH-Dyn',
          'server': 'cf.example.com',
          'server_port': 443,
          'uuid': 'c6596fbf-acc5-42d7-8db0-720859c93645',
          'tls': {
            'enabled': true,
            'server_name': 'my.workers.dev',
            'ech': {
              'enabled': true,
              'query_server_name': 'cloudflare-ech.com',
            },
          },
        },
        {
          'type': 'trojan',
          'tag': 'SB-ECH-Pem',
          'server': 'cf.example.com',
          'server_port': 443,
          'password': 'secret',
          'tls': {
            'enabled': true,
            'server_name': 'my.workers.dev',
            'ech': {
              'enabled': true,
              'config': [
                '-----BEGIN ECH CONFIGS-----',
                'AEb+DQBCKwAgACAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQAE',
                'AAEAAQAAEgBjbG91ZGZsYXJlLWVjaC5jb20AAA==',
                '-----END ECH CONFIGS-----',
              ],
            },
          },
        },
      ],
    });
    expect(res.nodes.length, 2);
    expect(res.nodes[0]['ech-opts'], {'enable': true, 'query-server-name': 'cloudflare-ech.com'});
    expect(res.nodes[1]['ech-opts'], {
      'enable': true,
      'config': 'AEb+DQBCKwAgACAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQAEAAEAAQAAEgBjbG91ZGZsYXJlLWVjaC5jb20AAA==',
    });
  });

  test('NodeDraft builder with ECH validates in real mihomo and real Xray binaries', () async {
    final d = NodeDraft()
      ..proto = NodeProto.vless
      ..name = 'Builder-ECH'
      ..server = 'cf.example.com'
      ..port = 443
      ..uuid = 'c6596fbf-acc5-42d7-8db0-720859c93645'
      ..net = NodeNet.ws
      ..path = '/ws'
      ..host = 'my.workers.dev'
      ..sec = NodeSec.tls
      ..sni = 'my.workers.dev'
      ..echEnable = true
      ..echQueryServerName = 'cloudflare-ech.com';

    expect(d.problem, isNull);
    final mihomoMap = d.toMihomo()!;
    final xrayMap = d.toXray()!;
    expect(mihomoMap['ech-opts'], {'enable': true, 'query-server-name': 'cloudflare-ech.com'});
    expect(((xrayMap['streamSettings'] as Map)['tlsSettings'] as Map)['echConfigList'],
        'cloudflare-ech.com+https://223.5.5.5/dns-query');

    if (coreBinary.existsSync()) {
      final gen = generateConfig(GenInput(
        nodes: [GenNode(id: 1, spec: mihomoMap, displayName: 'Builder-ECH')],
        groups: const [GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(1)])],
        rules: const ['MATCH,Proxy'],
      ));
      expect(gen.ok, isTrue, reason: '${gen.errors}');
      final dir = await Directory.systemTemp.createTemp('mimox-ech-mihomo-');
      addTearDown(() => dir.delete(recursive: true));
      // Bundled geodata (lib/app/geodata.dart), so validation never downloads.
      for (final f in ['GeoSite.dat', 'geoip.metadb']) {
        File('assets/geo/$f').copySync('${dir.path}/$f');
      }
      final cfg = File('${dir.path}/config.yaml')..writeAsStringSync(gen.yaml!);
      final r = await Process.run(coreBinary.absolute.path, ['validate', '-home', dir.path, '-config', cfg.path]);
      expect('${r.stdout}'.trim(), 'OK', reason: '${r.stdout}${r.stderr}');
    }

    if (xrayBinary.existsSync()) {
      final dir = await Directory.systemTemp.createTemp('mimox-ech-xray-');
      addTearDown(() => dir.delete(recursive: true));
      final cfg = File('${dir.path}/xray.json')
        ..writeAsStringSync(jsonEncode(xrayPluginConfig([(xrayMap, const XrayEndpoint(21088, 'u', 'p'))])));
      final r = await Process.run(xrayBinary.absolute.path, ['run', '-test', '-config', cfg.path]);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    }
  });
}
