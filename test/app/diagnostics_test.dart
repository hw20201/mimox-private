import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/diagnostics.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/db.dart';

void main() {
  test('buildDiagnosticsBundle packages redacted config, logs, applies and device info (F-SET-10)', () {
    const rawYaml = '''
mixed-port: 7897
secret: SUPER_SECRET_CTL
proxies:
  - name: HK
    type: trojan
    server: hk.example.com
    port: 443
    password: MY_TROJAN_PASSWORD
proxy-providers:
  air:
    url: https://sub.example.com/api?token=SUB_TOKEN_999&flag=1
x-mimox-xray: {"inbounds":[{"settings":{"accounts":[{"user":"xruser","pass":"XRAY_PASS_888"}]}}]}
''';
    final zipBytes = buildDiagnosticsBundle(
      deviceInfo: {
        'coreState': 'running',
        'lastError': 'fetch failed: https://sub.example.com/api?token=ERR_TOKEN_777',
      },
      runningConfigYaml: rawYaml,
      recentApplies: [
        AppliedConfig(
          id: 1,
          profileId: 2,
          createdAt: 1700000000000,
          contentHash: 'abc',
          relPath: 'applied/1.yaml',
          status: 'failed',
          error: 'trojan://LEAKED_PW@a.example.com:443#n',
        ),
      ],
      recentLogs: [
        LogLine(DateTime.utc(2026, 11, 29), 'info', 'dialing vless://UUID_SECRET@h.example.com:443#n'),
      ],
      tunStatus: const TunStatus(installed: true, version: 5, build: '1.0.0', proxify: true, ndis: true, rules: 2),
      windowsUpdateLog: '2026-11-29 OK https://example.com?token=UPD_TOKEN_666',
    );

    final archive = ZipDecoder().decodeBytes(zipBytes);
    final files = {for (final f in archive) f.name: utf8.decode(f.content as List<int>)};

    expect(
      files.keys,
      containsAll(['device-info.json', 'running-config.yaml', 'recent-applies.json', 'core-logs.txt', 'windows-update.log']),
    );
    final cfg = files['running-config.yaml']!;
    expect(cfg, isNot(contains('SUPER_SECRET_CTL')));
    expect(cfg, isNot(contains('MY_TROJAN_PASSWORD')));
    expect(cfg, isNot(contains('SUB_TOKEN_999')));
    expect(cfg, isNot(contains('XRAY_PASS_888')));
    expect(cfg, contains('hk.example.com'));

    expect(files['recent-applies.json']!, isNot(contains('LEAKED_PW')));
    expect(files['core-logs.txt']!, isNot(contains('UUID_SECRET')));
    expect(files['windows-update.log']!, isNot(contains('UPD_TOKEN_666')));

    final info = jsonDecode(files['device-info.json']!) as Map<String, Object?>;
    expect(info['coreState'], 'running');
    expect((info['windowsService'] as Map)['buildVersion'], '1.0.0');
  });
}
