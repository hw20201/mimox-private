import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/diagnostics.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/openvpn.dart';
import 'package:mimox/domain/wireguard_conf.dart';
import 'package:mimox/domain/xray.dart';

void main() {
  group('WireGuard & AmneziaWG .conf import', () {
    test('parses standard INI .conf with IPv4/IPv6, reserved, DNS, and AmneziaWG options', () {
      const conf = '''
# Cloudflare WARP / AmneziaWG sample
[Interface]
PrivateKey = cOFA+1234567890abcdefghijklmnopqrstuvwxyzAA=
Address = 172.16.0.2/32, 2606:4700:110::2/128
DNS = 1.1.1.1, 8.8.8.8
MTU = 1280
Jc = 4
Jmin = 40
Jmax = 70
S1 = 15
S2 = 20
H1 = 1001
H2 = 1002
H3 = 1003
H4 = 1004

[Peer]
PublicKey = bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=
PresharedKey = psk1234567890abcdefghijklmnopqrstuvwxyzAAAA=
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = engage.cloudflareclient.com:2408
Reserved = 12, 34, 56
PersistentKeepalive = 25
''';

      expect(looksLikeWireGuardConf(conf), isTrue);
      final items = analyzeImport(conf);
      expect(items.length, 1);
      expect(items.first.kind, ImportKind.node);
      final n = items.first.node!;
      expect(n['type'], 'wireguard');
      expect(n['server'], 'engage.cloudflareclient.com');
      expect(n['port'], 2408);
      expect(n['ip'], '172.16.0.2');
      expect(n['ipv6'], '2606:4700:110::2');
      expect(n['mtu'], 1280);
      expect(n['reserved'], [12, 34, 56]);
      expect(n['persistent-keepalive'], 25);
      expect(n['dns'], ['1.1.1.1', '8.8.8.8']);
      expect(n['remote-dns-resolve'], isTrue);
      expect(n['amnezia-wg-option'], {
        'jc': 4,
        'jmin': 40,
        'jmax': 70,
        's1': 15,
        's2': 20,
        'h1': 1001,
        'h2': 1002,
        'h3': 1003,
        'h4': 1004,
      });
    });

    test('supports IPv6 bracketed Endpoint and base64 Reserved', () {
      const conf = '''
[Interface]
PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
Address = 10.0.0.2/24

[Peer]
PublicKey = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
Endpoint = [2001:db8::1]:51820
Reserved = AQID
''';
      final n = parseWireGuardConf(conf, fallbackName: 'HomeWG');
      expect(n['name'], 'HomeWG');
      expect(n['server'], '2001:db8::1');
      expect(n['port'], 51820);
      expect(n['reserved'], [1, 2, 3]);
    });
  });

  group('OpenVPN .ovpn import, lowering, and redaction', () {
    const validOvpn = '''
client
dev tun
proto tcp-client
remote vpn.example.com 443
data-ciphers CHACHA20-POLY1305:AES-256-GCM:AES-128-GCM
auth SHA256
compress stub
<ca>
-----BEGIN CERTIFICATE-----
MIIBFAKECA
-----END CERTIFICATE-----
</ca>
<auth-user-pass>
alice
s3cr3t-ovpn
</auth-user-pass>
''';

    test('parses valid .ovpn via analyzeImport and lowers to socks5 + x-mimox-openvpn', () async {
      expect(looksLikeOvpn(validOvpn), isTrue);
      final items = analyzeImport(validOvpn);
      expect(items.length, 1);
      expect(items.first.kind, ImportKind.node);
      final node = items.first.node!;
      expect(node['type'], 'openvpn');
      expect(node['server'], 'vpn.example.com');
      expect(node['port'], 443);
      expect(node['proto'], 'tcp');
      expect(node['cipher'], 'AES-256-GCM');
      expect(node['auth'], 'SHA256');
      expect(node['compress'], 'stub');
      expect(node['username'], 'alice');
      expect(node['password'], 's3cr3t-ovpn');
      expect(node['ca'], contains('MIIBFAKECA'));

      // Chainable with dialer-proxy just like any other node.
      node['dialer-proxy'] = 'DIRECT';

      final gen = generateConfig(
        GenInput(
          nodes: [GenNode(id: 7, spec: node, displayName: 'Office-OVPN')],
          groups: const [
            GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(7)]),
          ],
          rules: const ['MATCH,Proxy'],
        ),
        openVpnEndpoints: const {7: XrayEndpoint(23456, 'u-ovpn', 'p-ovpn')},
      );

      expect(gen.ok, isTrue, reason: '${gen.errors}');
      expect(gen.openVpnNodeIds, {7});
      expect(gen.openVpnPlugin, isNotNull);
      expect(gen.yaml, contains('x-mimox-openvpn:'));
      expect(gen.yaml, contains('type: socks5'));
      expect(gen.yaml, contains('port: 23456'));
      expect(gen.yaml, contains('dialer-proxy: DIRECT'));

      // Diagnostics redaction MUST mask PEM blocks, password, and socksPass.
      final redacted = redactYamlSecrets(gen.yaml!);
      expect(redacted, isNot(contains('MIIBFAKECA')));
      expect(redacted, isNot(contains('s3cr3t-ovpn')));
      expect(redacted, isNot(contains('p-ovpn')));

      // Real compiled mimox-core.exe validates the generated config including x-mimox-openvpn!
      final coreBin = File('build/core/mimox-core.exe');
      if (coreBin.existsSync()) {
        final dir = await Directory.systemTemp.createTemp('mimox-ovpn-core-');
        addTearDown(() => dir.delete(recursive: true));
        final cfg = File('${dir.path}/config.yaml')..writeAsStringSync(gen.yaml!);
        final r = await Process.run(coreBin.absolute.path, ['validate', '-home', dir.path, '-config', cfg.path]);
        expect('${r.stdout}'.trim(), 'OK', reason: '${r.stdout}${r.stderr}');
      }
    });

    test('gives clear preflight errors for unsupported .ovpn directives (tls-auth, dev tap, comp-lzo)', () {
      const tlsAuthOvpn = '''
client
dev tun
remote vpn.example.com 1194
<tls-auth>
-----BEGIN OpenVPN Static key V1-----
deadbeef
-----END OpenVPN Static key V1-----
</tls-auth>
''';
      final r1 = analyzeImport(tlsAuthOvpn);
      expect(r1.single.kind, ImportKind.invalid);
      expect(r1.single.error, contains('tls-auth'));

      const tapOvpn = '''
client
dev tap
remote vpn.example.com 1194
auth-user-pass
''';
      final r2 = analyzeImport(tapOvpn);
      expect(r2.single.kind, ImportKind.invalid);
      expect(r2.single.error, contains('TAP'));

      const lzoOvpn = '''
client
dev tun
remote vpn.example.com 1194
comp-lzo yes
auth-user-pass
''';
      final r3 = analyzeImport(lzoOvpn);
      expect(r3.single.kind, ImportKind.invalid);
      expect(r3.single.error, contains('LZO'));
    });
  });
}
