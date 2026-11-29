import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/singbox.dart';

const _singboxConfig = {
  'log': {'level': 'info'},
  'dns': {'servers': []},
  'route': {'rules': []},
  'outbounds': [
    {'type': 'direct', 'tag': 'direct'},
    {'type': 'selector', 'tag': 'proxy', 'outbounds': ['HK-VLESS']},
    {
      'type': 'vless',
      'tag': 'HK-VLESS',
      'server': 'hk.example.com',
      'server_port': 443,
      'uuid': '11111111-1111-1111-1111-111111111111',
      'flow': 'xtls-rprx-vision',
      'tls': {
        'enabled': true,
        'server_name': 'www.microsoft.com',
        'utls': {'enabled': true, 'fingerprint': 'chrome'},
        'reality': {'enabled': true, 'public_key': 'PUBKEY123', 'short_id': 'abcd'},
      },
    },
    {
      'type': 'vmess',
      'tag': 'JP-VMESS',
      'server': 'jp.example.com',
      'server_port': 8443,
      'uuid': '22222222-2222-2222-2222-222222222222',
      'security': 'auto',
      'tls': {'enabled': true, 'server_name': 'jp.example.com'},
      'transport': {
        'type': 'ws',
        'path': '/ws',
        'headers': {'Host': 'cdn.example.com'},
      },
    },
    {
      'type': 'hysteria2',
      'tag': 'US-HY2',
      'server': 'us.example.com',
      'server_port': 443,
      'server_ports': ['20000:30000'],
      'password': 'hy2-password',
      'up_mbps': 50,
      'down_mbps': 200,
      'obfs': {'type': 'salamander', 'password': 'obfs-secret'},
      'tls': {'enabled': true, 'server_name': 'us.example.com', 'insecure': true},
    },
    {
      'type': 'shadowsocks',
      'tag': 'SG-SS',
      'server': 'sg.example.com',
      'server_port': 8388,
      'method': '2022-blake3-aes-128-gcm',
      'password': 'ss-password',
    },
    {
      'type': 'tuic',
      'tag': 'UK-TUIC',
      'server': 'uk.example.com',
      'server_port': 443,
      'uuid': '33333333-3333-3333-3333-333333333333',
      'password': 'tuic-password',
      'congestion_control': 'bbr',
      'tls': {'enabled': true, 'server_name': 'uk.example.com'},
    },
  ],
  'endpoints': [
    {
      'type': 'wireguard',
      'tag': 'WG-EP',
      'address': ['10.0.0.2/32', 'fd00::2/128'],
      'private_key': 'PRIVKEY',
      'peers': [
        {
          'address': 'wg.example.com',
          'port': 51820,
          'public_key': 'WGPUBKEY',
          'reserved': [1, 2, 3],
        },
      ],
    },
  ],
};

void main() {
  test('analyzeSingboxJson converts proxy outbounds and WireGuard endpoints', () {
    final res = analyzeSingboxJson(_singboxConfig);
    expect(res.nodes.map((n) => n['name']), ['HK-VLESS', 'JP-VMESS', 'US-HY2', 'SG-SS', 'UK-TUIC', 'WG-EP']);

    final vless = res.nodes[0];
    expect(vless['type'], 'vless');
    expect(vless['flow'], 'xtls-rprx-vision');
    expect(vless['client-fingerprint'], 'chrome');
    expect((vless['reality-opts'] as Map)['public-key'], 'PUBKEY123');

    final vmess = res.nodes[1];
    expect(vmess['network'], 'ws');
    expect((vmess['ws-opts'] as Map)['path'], '/ws');

    final hy2 = res.nodes[2];
    expect(hy2['ports'], '20000-30000');
    expect(hy2['up'], '50 Mbps');
    expect(hy2['obfs'], 'salamander');
    expect(hy2['skip-cert-verify'], isTrue);

    final wg = res.nodes[5];
    expect(wg['type'], 'wireguard');
    expect(wg['ip'], '10.0.0.2');
    expect(wg['ipv6'], 'fd00::2');
    expect(wg['reserved'], [1, 2, 3]);

    expect(res.ignored, isNotEmpty);
  });

  test('sing-box JSON works as a subscription and generates a valid config (F-IMP-4)', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-singbox-sub-');
    addTearDown(() => dir.delete(recursive: true));
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProfileRepo(db, dir);

    final id = await repo.createSubscription(url: 'https://sub.example.com/singbox.json', name: 'SB');
    final body = jsonEncode(_singboxConfig);
    final report = await repo.applySubscriptionContent(id, FetchResult(body: body));
    expect(report.inserted, 6);

    final profile = await (db.select(db.profiles)..where((p) => p.id.equals(id))).getSingle();
    expect(profile.sourceFormat, 'singbox_json');
    expect(profile.ruleSource, 'template:bypass_cn');

    final gen = generateConfig(await repo.buildGenInput(id));
    expect(gen.ok, isTrue, reason: gen.errors.join('\n'));
    expect(gen.nameByNodeId.length, 6);

    final items = analyzeImport(body);
    expect(items.single.kind, ImportKind.singboxJson);
  });
}
