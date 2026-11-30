import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/diagnostics.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/openvpn.dart';
import 'package:mimox/domain/wireguard_conf.dart';

import '../data/m3_test.dart' show TestCore, hasCore;

const _testCaPem = '-----BEGIN CERTIFICATE-----\nAQIDBA==\n-----END CERTIFICATE-----';
const _testCertPem = '-----BEGIN CERTIFICATE-----\nBQYHCA==\n-----END CERTIFICATE-----';
const _testKeyPem = '-----BEGIN PRIVATE KEY-----\nCQoLDA==\n-----END PRIVATE KEY-----';

String get _testStaticKey =>
    '-----BEGIN OpenVPN Static key V1-----\n'
    '${List.filled(16, '0123456789abcdef0123456789abcdef').join('\n')}\n'
    '-----END OpenVPN Static key V1-----';

String get _testCryptV2Key =>
    '-----BEGIN OpenVPN tls-crypt-v2 client key-----\n'
    '${base64.encode(List.filled(300, 9))}\n'
    '-----END OpenVPN tls-crypt-v2 client key-----';

Future<void> _validateWithRealCore(String yaml) async {
  if (!hasCore) return;
  expect(await TestCore().validate(yaml), isNull);
}

void main() {
  group('WireGuard & AmneziaWG .conf import', () {
    test('parses standard INI .conf with IPv4/IPv6, reserved, DNS, and AmneziaWG options', () async {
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

      final gen = generateConfig(
        GenInput(
          nodes: [GenNode(id: 1, spec: n, displayName: 'AWG')],
          groups: const [
            GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(1)]),
          ],
          rules: const ['MATCH,Proxy'],
        ),
      );
      expect(gen.ok, isTrue, reason: '${gen.errors}');
      await _validateWithRealCore(gen.yaml!);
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

    test('preserves multiple [Peer] sections cleanly without merging fields across peers', () async {
      const multiPeerConf = '''
[Interface]
PrivateKey = cOFA+1234567890abcdefghijklmnopqrstuvwxyzAA=
Address = 10.0.0.2/32, fd00::2/128

[Peer]
PublicKey = bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=
Endpoint = peer1.example.com:51820
AllowedIPs = 10.10.0.0/16

[Peer]
PublicKey = GNKdkNOL4AoN6tbmVVEpBxOeaYe3cW3rwgjlNzCwgyQ=
PresharedKey = IX30ycnOkaHM8rMjbQO+5uJxsTF5c6o09g6bSYQiO+s=
Endpoint = peer2.example.com:51821
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
''';
      final n = parseWireGuardConf(multiPeerConf, fallbackName: 'MultiWG');
      expect(n['peers'], isA<List>());
      final peers = (n['peers'] as List).cast<Map>();
      expect(peers, hasLength(2));
      expect(peers[0]['server'], 'peer1.example.com');
      expect(peers[0]['port'], 51820);
      expect(peers[0].containsKey('pre-shared-key'), isFalse);
      expect(peers[0].containsKey('persistent-keepalive'), isFalse);
      expect(peers[1]['server'], 'peer2.example.com');
      expect(peers[1]['port'], 51821);
      expect(peers[1]['pre-shared-key'], 'IX30ycnOkaHM8rMjbQO+5uJxsTF5c6o09g6bSYQiO+s=');
      expect(peers[1]['persistent-keepalive'], 25);

      final gen = generateConfig(
        GenInput(
          nodes: [GenNode(id: 1, spec: n, displayName: 'MultiWG')],
          groups: const [
            GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(1)]),
          ],
          rules: const ['MATCH,Proxy'],
        ),
      );
      expect(gen.ok, isTrue, reason: '${gen.errors}');
      await _validateWithRealCore(gen.yaml!);
    });

    test('supports IPv6-only WireGuard .conf', () async {
      const v6Only = '''
[Interface]
PrivateKey = cOFA+1234567890abcdefghijklmnopqrstuvwxyzAA=
Address = fd00::2/128

[Peer]
PublicKey = bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=
Endpoint = [2001:db8::1]:51820
AllowedIPs = ::/0
''';
      final n = parseWireGuardConf(v6Only);
      expect(n.containsKey('ip'), isFalse);
      expect(n['ipv6'], 'fd00::2');
      final gen = generateConfig(
        GenInput(
          nodes: [GenNode(id: 1, spec: n, displayName: 'WG-V6Only')],
          groups: const [
            GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(1)]),
          ],
          rules: const ['MATCH,Proxy'],
        ),
      );
      expect(gen.ok, isTrue, reason: '${gen.errors}');
      await _validateWithRealCore(gen.yaml!);
    });
  });

  group('Native mihomo OpenVPN .ovpn import, validation, and redaction', () {
    test('parses .ovpn with CHACHA20-POLY1305, comp-lzo, tls-auth + key-direction and passes real mihomo validate', () async {
      final ovpn = '''
client
dev tun
proto tcp-client
remote vpn.example.com 443
data-ciphers CHACHA20-POLY1305:AES-256-GCM:AES-128-GCM
data-ciphers-fallback AES-256-CBC
auth SHA384
comp-lzo adaptive
key-direction 1
tun-mtu 1420
<ca>
$_testCaPem
</ca>
<tls-auth>
$_testStaticKey
</tls-auth>
<auth-user-pass>
alice
s3cr3t-ovpn
</auth-user-pass>
''';

      expect(looksLikeOvpn(ovpn), isTrue);
      final items = analyzeImport(ovpn);
      expect(items.length, 1);
      expect(items.first.kind, ImportKind.node);
      final node = items.first.node!;
      expect(node['type'], 'openvpn');
      expect(node['server'], 'vpn.example.com');
      expect(node['port'], 443);
      expect(node['proto'], 'tcp');
      expect(node['cipher'], 'CHACHA20-POLY1305');
      expect(node['data-ciphers'], ['CHACHA20-POLY1305', 'AES-256-GCM', 'AES-128-GCM']);
      expect(node['data-ciphers-fallback'], 'AES-256-CBC');
      expect(node['auth'], 'SHA384');
      expect(node['comp-lzo'], 'adaptive');
      expect(node['key-direction'], '1');
      expect(node['mtu'], 1420);
      expect(node['username'], 'alice');
      expect(node['password'], 's3cr3t-ovpn');
      expect(node['ca'], contains('AQIDBA=='));
      expect(node['tls-auth'], contains('0123456789abcdef'));

      // Chainable with dialer-proxy just like any native mihomo proxy.
      node['dialer-proxy'] = 'DIRECT';

      final gen = generateConfig(
        GenInput(
          nodes: [GenNode(id: 7, spec: node, displayName: 'Office-OVPN')],
          groups: const [
            GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(7)]),
          ],
          rules: const ['MATCH,Proxy'],
        ),
      );

      expect(gen.ok, isTrue, reason: '${gen.errors}');
      expect(gen.yaml, contains('type: openvpn'));
      expect(gen.yaml, isNot(contains('x-mimox-openvpn')));
      expect(gen.yaml, contains('dialer-proxy: DIRECT'));

      // Diagnostics redaction MUST mask PEM blocks, tls-auth static key, and password.
      final redacted = redactYamlSecrets(gen.yaml!);
      expect(redacted, isNot(contains('AQIDBA==')));
      expect(redacted, isNot(contains('0123456789abcdef')));
      expect(redacted, isNot(contains('s3cr3t-ovpn')));

      // Real compiled mihomo v1.19.34 validates native OpenVPN outbound!
      await _validateWithRealCore(gen.yaml!);
    });

    test('parses cert/key + tls-crypt and tls-crypt-v2 profiles and passes real mihomo validate', () async {
      final cryptOvpn = '''
client
dev tun
proto udp
remote vpn-crypt.example.com 1194
cipher AES-128-CBC
auth MD5
<ca>
$_testCaPem
</ca>
<cert>
$_testCertPem
</cert>
<key>
$_testKeyPem
</key>
<tls-crypt>
$_testStaticKey
</tls-crypt>
''';
      final cryptV2Ovpn = '''
client
dev tun
proto udp
remote vpn-v2.example.com 1194
cipher AES-256-GCM
auth SHA512
<ca>
$_testCaPem
</ca>
<cert>
$_testCertPem
</cert>
<key>
$_testKeyPem
</key>
<tls-crypt-v2>
$_testCryptV2Key
</tls-crypt-v2>
''';

      final n1 = parseOvpn(cryptOvpn, fallbackName: 'OVPN-Crypt');
      final n2 = parseOvpn(cryptV2Ovpn, fallbackName: 'OVPN-CryptV2');
      final gen = generateConfig(
        GenInput(
          nodes: [
            GenNode(id: 1, spec: n1, displayName: 'OVPN-Crypt'),
            GenNode(id: 2, spec: n2, displayName: 'OVPN-CryptV2'),
          ],
          groups: const [
            GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(1), NodeRef(2)]),
          ],
          rules: const ['MATCH,Proxy'],
        ),
      );
      expect(gen.ok, isTrue, reason: '${gen.errors}');
      final redacted = redactYamlSecrets(gen.yaml!);
      expect(redacted, isNot(contains('BQYHCA==')));
      expect(redacted, isNot(contains('CQoLDA==')));
      expect(redacted, isNot(contains(base64.encode(List.filled(300, 9)))));
      await _validateWithRealCore(gen.yaml!);
    });

    test('gives clear preflight errors for invalid or mutually exclusive .ovpn directives', () {
      // TAP mode not supported.
      const tapOvpn = '''
client
dev tap
remote vpn.example.com 1194
<ca>
$_testCaPem
</ca>
auth-user-pass
''';
      final rTap = analyzeImport(tapOvpn);
      expect(rTap.single.kind, ImportKind.invalid);
      expect(rTap.single.error, contains('TAP'));

      // Missing <ca>.
      const noCaOvpn = '''
client
dev tun
remote vpn.example.com 1194
auth-user-pass
''';
      final rNoCa = analyzeImport(noCaOvpn);
      expect(rNoCa.single.kind, ImportKind.invalid);
      expect(rNoCa.single.error, contains('<ca>'));

      // Mutually exclusive tls-auth + tls-crypt.
      final conflictOvpn = '''
client
dev tun
remote vpn.example.com 1194
<ca>
$_testCaPem
</ca>
<tls-auth>
$_testStaticKey
</tls-auth>
<tls-crypt>
$_testStaticKey
</tls-crypt>
auth-user-pass
''';
      final rConflict = analyzeImport(conflictOvpn);
      expect(rConflict.single.kind, ImportKind.invalid);
      expect(rConflict.single.error, contains('tls-auth'));
      expect(rConflict.single.error, contains('tls-crypt'));

      // External file path rejected.
      const extPathOvpn = '''
client
dev tun
remote vpn.example.com 1194
ca /etc/openvpn/ca.crt
auth-user-pass
''';
      final rExt = analyzeImport(extPathOvpn);
      expect(rExt.single.kind, ImportKind.invalid);
      expect(rExt.single.error, contains('内联'));

      // Unsupported cipher rejected.
      const badCipherOvpn = '''
client
dev tun
remote vpn.example.com 1194
cipher BF-CBC
<ca>
$_testCaPem
</ca>
auth-user-pass
''';
      final rCipher = analyzeImport(badCipherOvpn);
      expect(rCipher.single.kind, ImportKind.invalid);
      expect(rCipher.single.error, contains('BF-CBC'));

      // Unsupported certificate constraints must be rejected instead of silently ignored.
      for (final directive in ['verify-x509-name server.example.com name', 'peer-fingerprint AA:BB:CC']) {
        final ovpn = '''
client
dev tun
remote vpn.example.com 1194
$directive
<ca>
$_testCaPem
</ca>
auth-user-pass
''';
        final r = analyzeImport(ovpn);
        expect(r.single.kind, ImportKind.invalid, reason: directive);
        expect(r.single.error, contains(directive.split(' ').first));
      }
    });

    test('respects <connection>, rport, remote proto precedence, OpenVPN 2.6 default data-ciphers, and optional dhcp-option DNS', () async {
      const ovpn = '''
client
dev tun
rport 8443
<connection>
remote conn1.example.com 443 tcp-client
</connection>
<connection>
remote conn2.example.com 1194 udp
</connection>
proto udp
<ca>
$_testCaPem
</ca>
<auth-user-pass>
alice
pw
</auth-user-pass>
''';
      expect(looksLikeOvpn(ovpn), isTrue);
      final n = parseOvpn(ovpn);
      expect(n['server'], 'conn1.example.com');
      expect(n['port'], 443);
      // Global `proto udp` after <connection> must NOT overwrite remote's `tcp`.
      expect(n['proto'], 'tcp');
      // Omitting data-ciphers advertises OpenVPN 2.6 negotiation list including AES-128-GCM.
      expect(n['data-ciphers'], containsAll(['AES-256-GCM', 'AES-128-GCM', 'CHACHA20-POLY1305']));
      // Without dhcp-option DNS, do not force public DNS over server-pushed intranet DNS.
      expect(n.containsKey('dns'), isFalse);
      expect(n.containsKey('remote-dns-resolve'), isFalse);

      // Explicit rport + dhcp-option DNS are respected.
      const ovpnRportDns = '''
client
dev tun
rport 8443
remote rport.example.com
dhcp-option DNS 10.8.0.1
<ca>
$_testCaPem
</ca>
<auth-user-pass>
alice
pw
</auth-user-pass>
''';
      final n2 = parseOvpn(ovpnRportDns);
      expect(n2['port'], 8443);
      expect(n2['dns'], ['10.8.0.1']);
      expect(n2['remote-dns-resolve'], isTrue);

      final gen = generateConfig(
        GenInput(
          nodes: [
            GenNode(id: 1, spec: n, displayName: 'OVPN-Conn'),
            GenNode(id: 2, spec: n2, displayName: 'OVPN-Rport'),
          ],
          groups: const [
            GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(1), NodeRef(2)]),
          ],
          rules: const ['MATCH,Proxy'],
        ),
      );
      expect(gen.ok, isTrue, reason: '${gen.errors}');
      await _validateWithRealCore(gen.yaml!);
    });
  });
}
