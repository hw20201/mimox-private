import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/xray.dart';
import '../support/desktop_core_binary.dart';
import '../support/desktop_xray_binary.dart';

void main() {
  test('VMess and VLESS HTTP header obfuscation round-trip losslessly across links, mihomo, and Xray', () async {
    // 1. VLESS + TCP headerType=http + host=apple.com
    const vlessLink =
        'vless://c6596fbf-acc5-42d7-8db0-720859c93645@1.2.3.4:80?type=tcp&headerType=http&host=apple.com,icloud.com&path=%2F,%2Fapi&method=GET#VL-HTTP';
    final vl = parseShareLink(vlessLink);
    expect(vl['network'], 'http');
    expect(vl['http-opts'], {
      'method': 'GET',
      'path': ['/', '/api'],
      'headers': {
        'Host': ['apple.com', 'icloud.com'],
      },
    });
    final vlExport = exportShareLink(vl);
    expect(vlExport.lostFields, isEmpty);
    expect(vlExport.link, contains('headerType=http'));
    expect(vlExport.link, contains('host=apple.com%2Cicloud.com'));

    // 2. VMess node edited via node_form (network: http + http-opts.headers.Host: ['apple.com'])
    final vm = <String, Object?>{
      'name': 'VM-HTTP',
      'type': 'vmess',
      'server': '1.2.3.4',
      'port': 80,
      'uuid': 'c6596fbf-acc5-42d7-8db0-720859c93645',
      'alterId': 0,
      'cipher': 'auto',
      'udp': true,
      'network': 'http',
      'http-opts': {
        'headers': {
          'Host': ['apple.com'],
        },
      },
    };
    final vmExport = exportShareLink(vm);
    expect(vmExport.lostFields, isEmpty);
    final vmReparsed = parseShareLink(vmExport.link!);
    expect(vmReparsed['network'], 'http');
    expect(((vmReparsed['http-opts'] as Map)['headers'] as Map)['Host'], ['apple.com']);

    // Xray conversion from mihomo map works losslessly for both VMess and VLESS
    final vmXray = xrayOutboundFromMihomo(vm);
    expect(vmXray, isNotNull);
    final vmReq = (((vmXray!['streamSettings'] as Map)['tcpSettings'] as Map)['header'] as Map)['request'] as Map;
    expect((vmReq['headers'] as Map)['Host'], ['apple.com']);

    final vlXray = xrayOutboundFromMihomo(vl);
    expect(vlXray, isNotNull);
    final vlReq = (((vlXray!['streamSettings'] as Map)['tcpSettings'] as Map)['header'] as Map)['request'] as Map;
    expect((vlReq['headers'] as Map)['Host'], ['apple.com', 'icloud.com']);
    expect(vlReq['path'], ['/', '/api']);
    expect(vlReq['method'], 'GET');

    // 3. Validate both nodes against the REAL mihomo binary
    if (coreBinary.existsSync()) {
      final gen = generateConfig(GenInput(
        nodes: [
          GenNode(id: 1, spec: vm, displayName: 'VM-HTTP'),
          GenNode(id: 2, spec: vl, displayName: 'VL-HTTP'),
        ],
        groups: const [
          GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(1), NodeRef(2)]),
        ],
        rules: const ['MATCH,Proxy'],
      ));
      expect(gen.ok, isTrue, reason: '${gen.errors}');
      final dir = await Directory.systemTemp.createTemp('mimox-http-obfs-mihomo-');
      addTearDown(() => dir.delete(recursive: true));
      for (final asset in const ['GeoSite.dat', 'geoip.metadb']) {
        final src = File('assets/geo/$asset');
        if (src.existsSync()) src.copySync('${dir.path}/$asset');
      }
      final cfg = File('${dir.path}/config.yaml')..writeAsStringSync(gen.yaml!);
      final r = await Process.run(coreBinary.absolute.path, ['validate', '-home', dir.path, '-config', cfg.path]);
      expect('${r.stdout}'.trim(), 'OK', reason: '${r.stdout}${r.stderr}');
    }

    // 4. Validate both nodes against the REAL Xray binary
    if (xrayBinary.existsSync()) {
      final dir = await Directory.systemTemp.createTemp('mimox-http-obfs-xray-');
      addTearDown(() => dir.delete(recursive: true));
      final cfg = File('${dir.path}/xray.json')
        ..writeAsStringSync(jsonEncode(xrayPluginConfig([
          (vmXray, const XrayEndpoint(21089, 'u', 'p')),
          (vlXray, const XrayEndpoint(21090, 'u', 'p')),
        ])));
      final r = await Process.run(xrayBinary.absolute.path, ['run', '-test', '-config', cfg.path]);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    }
  });
}
