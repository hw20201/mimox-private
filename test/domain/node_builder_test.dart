import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/openvpn.dart';
import 'package:mimox/domain/xray.dart';
import 'package:mimox/ui/node_form.dart';

import '../data/m3_test.dart' show TestCore, hasCore;

const _uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';
const _pbk = 'Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw';
const _pin = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
const _ovpnCa = '-----BEGIN CERTIFICATE-----\nAQIDBA==\n-----END CERTIFICATE-----';
const _ovpnCert = '-----BEGIN CERTIFICATE-----\nBQYHCA==\n-----END CERTIFICATE-----';
const _ovpnKey = '-----BEGIN PRIVATE KEY-----\nCQoLDA==\n-----END PRIVATE KEY-----';

String get _ovpnStaticKey =>
    '-----BEGIN OpenVPN Static key V1-----\n'
    '${List.filled(16, '0123456789abcdef0123456789abcdef').join('\n')}\n'
    '-----END OpenVPN Static key V1-----';

String get _ovpnCryptV2Key =>
    '-----BEGIN OpenVPN tls-crypt-v2 client key-----\n'
    '${base64.encode(List.filled(300, 9))}\n'
    '-----END OpenVPN tls-crypt-v2 client key-----';

// Syntactically valid base64 ECH config list fixture (length-prefixed 1-entry header).
final _echStaticB64 = base64.encode([
  0x00, 0x45, 0xfe, 0x0d, 0x00, 0x41, 0x01, 0x00, 0x20, 0x00, 0x20,
  ...List.filled(32, 0x42),
  0x00, 0x04, 0x00, 0x01, 0x00, 0x01, 0x00, 0x13,
  ...utf8.encode('cloudflare-ech.com'),
  0x00, 0x00,
]);

NodeDraft _base(NodeProto p) => NodeDraft()
  ..proto = p
  ..server = 'a.example.com'
  ..port = switch (p) {
    NodeProto.openvpn => 1194,
    NodeProto.wireguard => 51820,
    _ => 443,
  }
  ..uuid = _uuid
  ..password = p == NodeProto.nowhere ? '0123456789abcdef0123456789abcdef' : 'pw'
  ..sni = 'a.example.com'
  ..pinSha256 = p == NodeProto.nowhere ? _pin : ''
  ..realityPublicKey = _pbk
  ..realityShortId = '6ba85179e30d4fc2'
  ..ovpnCa = _ovpnCa;

/// Exhaustive enumeration of every reachable combination across all 11 protocols
/// and every optional UI parameter (including core-affecting parameters).
List<(String, NodeDraft)> allDrafts() {
  final out = <(String, NodeDraft)>[];
  void add(String label, NodeDraft d) {
    d.normalize();
    d.name = label;
    out.add((label, d));
  }

  for (final p in NodeProto.values) {
    final nets = netsOf(p).isEmpty ? [NodeNet.tcp] : netsOf(p);
    for (final n in nets) {
      final secs = secsOf(p, n).isEmpty ? [NodeSec.none] : secsOf(p, n);
      for (final s in secs) {
        final tag = '${p.name}-${n.name}-${s.name}';
        NodeDraft d() => _base(p)
          ..net = n
          ..sec = s
          ..path = '/p'
          ..host = 'cdn.example.com'
          ..serviceName = 'svc';

        if (p == NodeProto.shadowsocks) {
          for (final c in ssCiphers) {
            final key = c.startsWith('2022-')
                ? base64.encode(List.filled(c.contains('128') ? 16 : 32, 7))
                : 'pw';
            add('ss-$c', d()..ssCipher = c..password = key);
          }
          add(
            'ss-obfs-http',
            d()
              ..ssCipher = 'aes-128-gcm'
              ..password = 'pw'
              ..ssObfsMode = 'obfs-http'
              ..ssObfsHost = 'apple.com'
              ..ssTfo = true,
          );
          add(
            'ss-obfs-tls',
            d()
              ..ssCipher = 'aes-256-gcm'
              ..password = 'pw'
              ..ssObfsMode = 'obfs-tls'
              ..ssObfsHost = 'apple.com',
          );
          add(
            'ss-xray-http',
            d()
              ..ssCipher = 'aes-256-gcm'
              ..password = 'pw'
              ..ssObfsMode = 'xray-http'
              ..ssObfsHost = 'apple.com'
              ..ssObfsPath = '/',
          );
          continue;
        }

        if (p == NodeProto.wireguard) {
          NodeDraft wg() => d()
            ..wgPrivateKey = 'oDSaMOgOrTmOv+bGxy5dddTEDyuv7YbpgLDhF6S773I='
            ..wgPeerPublicKey = 'GNKdkNOL4AoN6tbmVVEpBxOeaYe3cW3rwgjlNzCwgyQ='
            ..wgAddress4 = '10.0.0.2';
          add('wg-basic', wg());
          add(
            'wg-full',
            wg()
              ..wgAddress6 = 'fd00::2/128'
              ..wgPreSharedKey = 'IX30ycnOkaHM8rMjbQO+5uJxsTF5c6o09g6bSYQiO+s='
              ..wgReserved = '1, 2, 3'
              ..wgMtu = '1280'
              ..wgKeepalive = '25'
              ..wgAllowedIps = '0.0.0.0/0',
          );
          add('wg-v6server', wg()..server = '2001:db8::1');
          add(
            'wg-v6only',
            wg()
              ..wgAddress4 = ''
              ..wgAddress6 = 'fd00::2/128'
              ..wgAllowedIps = '::/0',
          );
          add(
            'wg-amnezia',
            wg()
              ..wgAwgJc = '4'
              ..wgAwgJmin = '40'
              ..wgAwgJmax = '70'
              ..wgAwgS1 = '15'
              ..wgAwgS2 = '20'
              ..wgAwgH1 = '1001'
              ..wgAwgH2 = '1002'
              ..wgAwgH3 = '1003'
              ..wgAwgH4 = '1004',
          );
          continue;
        }

        if (p == NodeProto.openvpn) {
          NodeDraft ovpn() => d()
            ..username = 'alice'
            ..password = 'secret'
            ..ovpnCa = _ovpnCa;
          // Every proto (udp / tcp)
          for (final proto in ovpnProtos) {
            add('ovpn-proto-$proto', ovpn()..ovpnProto = proto);
          }
          // Every cipher (all 7 native mihomo ciphers)
          for (final cipher in openVpnSupportedCiphers) {
            add('ovpn-cipher-$cipher', ovpn()..ovpnCipher = cipher);
          }
          // Every HMAC auth (all 5 native mihomo digests)
          for (final auth in openVpnSupportedAuths) {
            add('ovpn-auth-$auth', ovpn()..ovpnAuth = auth);
          }
          // Every comp-lzo choice
          for (final lzo in openVpnCompLzoChoices) {
            add('ovpn-lzo-${lzo.isEmpty ? 'none' : lzo}', ovpn()..ovpnCompLzo = lzo);
          }
          // User-only (no password), cert+key only, cert+key+userpass
          add('ovpn-user-only', ovpn()..password = '');
          add(
            'ovpn-cert-only',
            ovpn()
              ..username = ''
              ..password = ''
              ..ovpnCert = _ovpnCert
              ..ovpnKey = _ovpnKey,
          );
          add(
            'ovpn-cert-and-user',
            ovpn()
              ..ovpnCert = _ovpnCert
              ..ovpnKey = _ovpnKey
              ..ovpnMtu = '1420',
          );
          // Every control-channel key mode (mutually exclusive) + key-direction
          for (final dir in openVpnKeyDirections) {
            add(
              'ovpn-tls-auth-dir-${dir.isEmpty ? 'none' : dir}',
              ovpn()
                ..ovpnControlKeyType = 'tls-auth'
                ..ovpnKeyDirection = dir
                ..ovpnControlKey = _ovpnStaticKey,
            );
          }
          add(
            'ovpn-tls-crypt',
            ovpn()
              ..ovpnControlKeyType = 'tls-crypt'
              ..ovpnControlKey = _ovpnStaticKey,
          );
          add(
            'ovpn-tls-crypt-v2',
            ovpn()
              ..ovpnControlKeyType = 'tls-crypt-v2'
              ..ovpnControlKey = _ovpnCryptV2Key,
          );
          add('ovpn-udp-off', ovpn()..udp = false);
          continue;
        }

        if (p == NodeProto.hysteria2) {
          add('hy2-plain', d());
          add('hy2-obfs', d()..obfsPassword = 'obfs-pw');
          add('hy2-hop', d()..hopPorts = '20000-30000'..hopInterval = '30');
          add('hy2-hoplist', d()..hopPorts = '443,8443-8450');
          add('hy2-bw', d()..up = '50'..down = '200 Mbps');
          add('hy2-pin', d()..pinSha256 = _pin..insecure = true);
          add('hy2-insecure', d()..insecure = true);
          add('hy2-ech-qsn', d()..echEnable = true..echQueryServerName = 'cloudflare-ech.com');
          add('hy2-ech-auto', d()..sni = ''..echEnable = true);
          add('hy2-ech-static', d()..echEnable = true..echConfig = _echStaticB64);
          continue;
        }

        if (p == NodeProto.tuic) {
          for (final cc in tuicCongestion) {
            for (final um in tuicUdpModes) {
              add('tuic-$cc-$um', d()..congestion = cc..udpRelayMode = um);
            }
          }
          add('tuic-pin', d()..pinSha256 = _pin);
          add('tuic-insecure', d()..insecure = true);
          add('tuic-ech', d()..echEnable = true..echQueryServerName = 'cloudflare-ech.com');
          continue;
        }

        if (p == NodeProto.anytls) {
          add('anytls-plain', d());
          add('anytls-pin', d()..pinSha256 = _pin);
          add('anytls-insecure', d()..insecure = true);
          add('anytls-ech', d()..echEnable = true..echQueryServerName = 'cloudflare-ech.com');
          continue;
        }

        if (p == NodeProto.socks5 || p == NodeProto.http) {
          add('${p.name}-anon', d()..username = ''..password = '');
          add('${p.name}-auth', d()..username = 'u'..password = 'p');
          continue;
        }

        // Stream protocols: VLESS / VMess / Trojan
        add(tag, d());
        if (n == NodeNet.http) {
          for (final m in httpMethods.where((m) => m.isNotEmpty)) {
            add('$tag-method-$m', d()..httpMethod = m);
          }
        }
        if (s == NodeSec.tls) {
          add('$tag-pin', d()..pinSha256 = _pin);
          final ins = d();
          if (ins.insecureAllowed) {
            add('$tag-insecure', ins..insecure = true);
          }
          add('$tag-alpn', d()..alpn = 'h2,http/1.1');
          add('$tag-ech-qsn', d()..echEnable = true..echQueryServerName = 'cloudflare-ech.com');
          // Empty SNI + empty ECH query + empty static config with domain server:
          // MUST still have at least one valid core and zero validation errors!
          add('$tag-ech-auto-domain', d()..sni = ''..echEnable = true);
          add('$tag-ech-static', d()..echEnable = true..echConfig = _echStaticB64);
        }
        if (n == NodeNet.xhttp) {
          for (final m in xhttpModes.skip(1)) {
            add('$tag-$m', d()..xhttpMode = m);
          }
        }
        final v = d()..vision = true;
        if (v.visionAllowed) add('$tag-vision', v);
        if (p == NodeProto.vmess) {
          for (final c in vmessCiphers.skip(1)) {
            add('$tag-$c', d()..vmessCipher = c);
          }
        }
      }
    }
  }
  return out;
}

void main() {
  final drafts = allDrafts();

  test('ZERO dead-end combinations: every reachable UI combination has >= 1 valid core and no problem', () {
    expect({for (final (_, d) in drafts) d.proto}, NodeProto.values.toSet());
    expect(drafts.length, greaterThan(160));
    for (final (label, d) in drafts) {
      expect(
        d.mihomoOk || d.xrayOk,
        isTrue,
        reason: '$label reached 0 valid cores! mihomo=${d.mihomoBlocker} xray=${d.xrayBlocker}',
      );
      expect(d.problem, isNull, reason: '$label failed validation: ${d.problem}');
      if (d.mihomoOk) {
        expect(d.toMihomo(), isNotNull, reason: '$label claimed mihomoOk but toMihomo() is null');
      } else {
        expect(d.toMihomo(), isNull, reason: '$label is not mihomoOk but toMihomo() is non-null');
      }
      if (d.xrayOk) {
        expect(d.toXray(), isNotNull, reason: '$label claimed xrayOk but toXray() is null');
      } else {
        expect(d.toXray(), isNull, reason: '$label is not xrayOk but toXray() is non-null');
      }
      // Recommended core MUST always be an actually supported core!
      expect(
        (d.recommended == 'mihomo' && d.mihomoOk) ||
            (d.recommended == 'xray' && d.xrayOk),
        isTrue,
        reason: '$label recommended ${d.recommended} which is not supported!',
      );
    }
  });

  test('previously reachable zero-core dead ends are eliminated by normalize() and UI gates', () {
    // 1. VMess + XHTTP + TLS + insecure: insecureAllowed is false; normalize() clears insecure.
    final vmessXhttp = _base(NodeProto.vmess)
      ..net = NodeNet.xhttp
      ..sec = NodeSec.tls
      ..insecure = true;
    expect(vmessXhttp.insecureAllowed, isFalse);
    vmessXhttp.normalize();
    expect(vmessXhttp.insecure, isFalse);
    expect(vmessXhttp.mihomoOk, isFalse);
    expect(vmessXhttp.xrayOk, isTrue);
    expect(vmessXhttp.problem, isNull);

    // 2. Trojan + XHTTP + TLS + insecure: insecureAllowed is false; normalize() clears insecure.
    final trojanXhttp = _base(NodeProto.trojan)
      ..net = NodeNet.xhttp
      ..sec = NodeSec.tls
      ..insecure = true;
    expect(trojanXhttp.insecureAllowed, isFalse);
    trojanXhttp.normalize();
    expect(trojanXhttp.insecure, isFalse);
    expect(trojanXhttp.mihomoOk, isFalse);
    expect(trojanXhttp.xrayOk, isTrue);
    expect(trojanXhttp.problem, isNull);

    // 3. Switching from VLESS+TCP+TLS+insecure to VMess+XHTTP automatically clears insecure.
    final switched = _base(NodeProto.vless)
      ..net = NodeNet.tcp
      ..sec = NodeSec.tls
      ..insecure = true;
    expect(switched.insecureAllowed, isTrue);
    switched
      ..proto = NodeProto.vmess
      ..net = NodeNet.xhttp;
    switched.normalize();
    expect(switched.insecure, isFalse);
    expect(switched.xrayOk, isTrue);

    // 4. VMess/Trojan + XHTTP + TLS + ECH with bare IP and empty SNI/query/config:
    //    NEVER drops to 0 cores (xrayOk stays true); guides user via problem instead.
    for (final proto in [NodeProto.vmess, NodeProto.trojan]) {
      final ipEch = _base(proto)
        ..server = '1.2.3.4'
        ..sni = ''
        ..net = NodeNet.xhttp
        ..sec = NodeSec.tls
        ..echEnable = true;
      ipEch.normalize();
      expect(ipEch.mihomoOk, isFalse, reason: proto.name);
      expect(ipEch.xrayOk, isTrue, reason: '${proto.name} must not drop to 0 cores');
      expect(ipEch.problem, contains('ECH'), reason: proto.name);
    }

    // 5. Same combo with a domain server works automatically via fallback ECH host.
    for (final proto in [NodeProto.vmess, NodeProto.trojan]) {
      final domEch = _base(proto)
        ..server = 'cdn.example.com'
        ..sni = ''
        ..net = NodeNet.xhttp
        ..sec = NodeSec.tls
        ..echEnable = true;
      domEch.normalize();
      expect(domEch.xrayOk, isTrue, reason: proto.name);
      expect(domEch.problem, isNull, reason: proto.name);
    }

    // 6. VLESS + TCP + TLS + ECH with bare IP & empty SNI/query/config:
    //    mihomo runs it; Xray explains why it's blocked.
    final vlessIpEch = _base(NodeProto.vless)
      ..server = '1.2.3.4'
      ..sni = ''
      ..net = NodeNet.tcp
      ..sec = NodeSec.tls
      ..echEnable = true;
    expect(vlessIpEch.mihomoOk, isTrue);
    expect(vlessIpEch.xrayOk, isFalse);
    expect(vlessIpEch.problem, isNull);
  });

  test('choices and engine gates follow both cores strictly', () {
    // REALITY only on raw / gRPC / XHTTP; never on ws / httpupgrade / http; never for VMess; Trojan always secured.
    expect(secsOf(NodeProto.vless, NodeNet.ws), [NodeSec.none, NodeSec.tls]);
    expect(secsOf(NodeProto.vless, NodeNet.httpupgrade), [NodeSec.none, NodeSec.tls]);
    expect(secsOf(NodeProto.vless, NodeNet.http), [NodeSec.none, NodeSec.tls]);
    expect(secsOf(NodeProto.vless, NodeNet.xhttp), contains(NodeSec.reality));
    expect(secsOf(NodeProto.vmess, NodeNet.tcp), isNot(contains(NodeSec.reality)));
    expect(secsOf(NodeProto.trojan, NodeNet.ws), [NodeSec.tls]);
    expect(netsOf(NodeProto.trojan), isNot(contains(NodeNet.http)));
    expect(netsOf(NodeProto.vless), contains(NodeNet.http));
    expect(netsOf(NodeProto.vmess), contains(NodeNet.http));
    expect(netsOf(NodeProto.hysteria2), isEmpty);
    expect(netsOf(NodeProto.openvpn), isEmpty);

    // Vision only on VLESS raw TCP with TLS / REALITY.
    expect((_base(NodeProto.vless)..net = NodeNet.ws..sec = NodeSec.tls).visionAllowed, isFalse);
    expect((_base(NodeProto.vless)..net = NodeNet.http..sec = NodeSec.tls).visionAllowed, isFalse);
    expect((_base(NodeProto.vless)..net = NodeNet.tcp..sec = NodeSec.none).visionAllowed, isFalse);
    expect((_base(NodeProto.vless)..net = NodeNet.tcp..sec = NodeSec.tls).visionAllowed, isTrue);
    expect((_base(NodeProto.vless)..net = NodeNet.tcp..sec = NodeSec.reality).visionAllowed, isTrue);

    // Engine gates
    expect((_base(NodeProto.vmess)..net = NodeNet.xhttp).mihomoOk, isFalse);
    expect((_base(NodeProto.trojan)..net = NodeNet.xhttp).mihomoOk, isFalse);
    expect((_base(NodeProto.tuic)).xrayOk, isFalse);
    expect((_base(NodeProto.anytls)).xrayOk, isFalse);
    expect((_base(NodeProto.openvpn)).xrayOk, isFalse);
    expect((_base(NodeProto.openvpn)).mihomoOk, isTrue);
    expect((_base(NodeProto.wireguard)..wgAwgJc = '4').xrayOk, isFalse);
    expect((_base(NodeProto.vless)..sec = NodeSec.tls..insecure = true).xrayOk, isFalse);
    expect((_base(NodeProto.vless)..sec = NodeSec.tls..insecure = true..pinSha256 = _pin).xrayOk, isTrue);
    expect((_base(NodeProto.vless)..net = NodeNet.xhttp).recommended, 'xray');
    expect((_base(NodeProto.vless)..net = NodeNet.tcp).recommended, 'mihomo');
    expect(_base(NodeProto.hysteria2).recommended, 'mihomo');
    expect(_base(NodeProto.openvpn).recommended, 'mihomo');
  });

  test('WireGuard & native OpenVPN drafts validate fields strictly', () {
    final wg = _base(NodeProto.wireguard)
      ..wgPrivateKey = 'oDSaMOgOrTmOv+bGxy5dddTEDyuv7YbpgLDhF6S773I='
      ..wgPeerPublicKey = 'GNKdkNOL4AoN6tbmVVEpBxOeaYe3cW3rwgjlNzCwgyQ='
      ..wgAddress4 = '10.0.0.2'
      ..wgReserved = '1,2,3';
    expect(wg.problem, isNull);
    expect(wg.mihomoOk && wg.xrayOk, isTrue);
    expect(wg.recommended, 'mihomo');
    expect(wg.toMihomo()!['reserved'], [1, 2, 3]);
    expect((wg..wgAwgJc = '4').xrayOk, isFalse);
    expect(wg.toMihomo()!['amnezia-wg-option'], {'jc': 4});
    expect((wg..wgAwgJc = 'not-an-int').problem, contains('AmneziaWG'));

    // OpenVPN requires valid CA PEM + (username OR cert+key)
    final ovpnNoCa = _base(NodeProto.openvpn)
      ..ovpnCa = ''
      ..username = 'alice';
    expect(ovpnNoCa.problem, contains('CA'));

    final ovpnNoAuth = _base(NodeProto.openvpn)
      ..ovpnCa = _ovpnCa
      ..username = ''
      ..password = '';
    expect(ovpnNoAuth.problem, contains('OpenVPN'));

    final ovpnPartialCert = _base(NodeProto.openvpn)
      ..ovpnCa = _ovpnCa
      ..ovpnCert = _ovpnCert
      ..ovpnKey = '';
    expect(ovpnPartialCert.problem, contains('cert'));

    final ovpnMissingCtrl = _base(NodeProto.openvpn)
      ..ovpnCa = _ovpnCa
      ..username = 'alice'
      ..ovpnControlKeyType = 'tls-auth'
      ..ovpnControlKey = '';
    expect(ovpnMissingCtrl.problem, contains('tls-auth'));

    // Switching control key away from tls-auth clears key-direction.
    ovpnMissingCtrl
      ..ovpnKeyDirection = '1'
      ..ovpnControlKeyType = 'tls-crypt'
      ..ovpnControlKey = _ovpnStaticKey;
    ovpnMissingCtrl.normalize();
    expect(ovpnMissingCtrl.ovpnKeyDirection, isEmpty);
    expect(ovpnMissingCtrl.problem, isNull);
    expect(ovpnMissingCtrl.xrayOk, isFalse);
    expect(ovpnMissingCtrl.toXray(), isNull);
    expect(ovpnMissingCtrl.toMihomo()!['type'], 'openvpn');
    expect(ovpnMissingCtrl.toMihomo()!['tls-crypt'], _ovpnStaticKey);
    expect(ovpnMissingCtrl.toMihomo()!.containsKey('key-direction'), isFalse);
  });

  test('switching protocol keeps the choices valid (clears incompatible sec, vision, ech)', () {
    final d = _base(NodeProto.vless)
      ..net = NodeNet.xhttp
      ..sec = NodeSec.reality
      ..vision = true;
    d.proto = NodeProto.vmess;
    d.normalize();
    expect(d.sec, NodeSec.tls);
    expect(d.vision, isFalse);

    d
      ..proto = NodeProto.vless
      ..net = NodeNet.http
      ..sec = NodeSec.reality;
    d.normalize();
    expect(d.sec, NodeSec.tls);

    d
      ..sec = NodeSec.tls
      ..echEnable = true
      ..sec = NodeSec.none;
    d.normalize();
    expect(d.echEnable, isFalse);
  });

  test('node_form edit schema enforces per-protocol gates and prunes stale / mutually exclusive keys', () {
    expect(nodeFormChoices({'type': 'trojan'}, 'network'), ['tcp', 'ws', 'grpc']);
    expect(nodeFormChoices({'type': 'vmess'}, 'network'), ['tcp', 'ws', 'grpc', 'h2', 'http']);
    expect(nodeFormChoices({'type': 'vless'}, 'network'), ['tcp', 'ws', 'grpc', 'h2', 'http', 'xhttp']);
    expect(nodeFormChoices({'type': 'openvpn'}, 'cipher'), openVpnSupportedCiphers);
    expect(nodeFormChoices({'type': 'openvpn'}, 'auth'), openVpnSupportedAuths);
    expect(nodeFormChoices({'type': 'openvpn'}, 'comp-lzo'), openVpnCompLzoChoices);

    // VLESS without TLS: no flow, no servername, no skip-cert-verify, no reality, no ECH.
    final vlessPlain = visibleNodeFormPaths({'type': 'vless', 'network': 'tcp'});
    expect(vlessPlain, isNot(contains('flow')));
    expect(vlessPlain, isNot(contains('servername')));
    expect(vlessPlain, isNot(contains('skip-cert-verify')));
    expect(vlessPlain, isNot(contains('reality-opts.public-key')));
    expect(vlessPlain, isNot(contains('ech-opts.enable')));

    // VLESS + WS + TLS: no flow, no reality; HAS ws-opts and ECH.
    final vlessWsTls = visibleNodeFormPaths({'type': 'vless', 'network': 'ws', 'tls': true});
    expect(vlessWsTls, isNot(contains('flow')));
    expect(vlessWsTls, isNot(contains('reality-opts.public-key')));
    expect(vlessWsTls, contains('ws-opts.path'));
    expect(vlessWsTls, contains('ech-opts.enable'));

    // VLESS + TCP + REALITY: ECH and ALPN must be hidden.
    final vlessReality = visibleNodeFormPaths({
      'type': 'vless',
      'network': 'tcp',
      'tls': true,
      'reality-opts': {'public-key': _pbk},
    });
    expect(vlessReality, contains('flow'));
    expect(vlessReality, isNot(contains('ech-opts.enable')));
    expect(vlessReality, isNot(contains('alpn')));

    // WireGuard / Shadowsocks / OpenVPN: never show TLS fields.
    for (final proto in ['wireguard', 'ss', 'openvpn']) {
      final paths = visibleNodeFormPaths({'type': proto});
      expect(paths, isNot(contains('skip-cert-verify')), reason: proto);
      expect(paths, isNot(contains('alpn')), reason: proto);
      expect(paths, isNot(contains('ech-opts.enable')), reason: proto);
    }
    // Native mihomo OpenVPN supports tfo, ip-version, and mutually exclusive control keys
    // (UDP is always enabled in mihomo for OpenVPN/Hysteria2/TUIC so the toggle is hidden).
    final ovpnBase = visibleNodeFormPaths({'type': 'openvpn'});
    expect(ovpnBase, containsAll(['tfo', 'ip-version', 'ca', 'tls-auth', 'tls-crypt', 'tls-crypt-v2', 'comp-lzo']));
    expect(ovpnBase, isNot(contains('udp')));
    expect(ovpnBase, isNot(contains('key-direction')));
    expect(visibleNodeFormPaths({'type': 'hysteria2'}), isNot(contains('udp')));
    expect(visibleNodeFormPaths({'type': 'tuic'}), isNot(contains('udp')));

    // Pruning REALITY with empty client-fingerprint fills default 'chrome'.
    final realityNoFp = <String, Object?>{
      'type': 'vless',
      'network': 'tcp',
      'tls': true,
      'reality-opts': {'public-key': _pbk},
    };
    pruneInconsistentNodeFields(realityNoFp);
    expect(realityNoFp['client-fingerprint'], 'chrome');

    // Invalid REALITY key (43 chars but not valid base64url) & Hysteria2 port 65536 rejected.
    final badReality = _base(NodeProto.vless)
      ..sec = NodeSec.reality
      ..realityPublicKey = '!' * 43;
    expect(badReality.problem, contains('REALITY'));
    final badHop = _base(NodeProto.hysteria2)..hopPorts = '65536';
    expect(badHop.problem, contains('65535'));
    final badHopRange = _base(NodeProto.hysteria2)..hopPorts = '30000-20000';
    expect(badHopRange.problem, contains('65535'));

    final ovpnWithAuth = visibleNodeFormPaths({'type': 'openvpn', 'tls-auth': _ovpnStaticKey});
    expect(ovpnWithAuth, containsAll(['tls-auth', 'key-direction']));
    expect(ovpnWithAuth, isNot(contains('tls-crypt')));
    expect(ovpnWithAuth, isNot(contains('tls-crypt-v2')));

    final ovpnWithCrypt = visibleNodeFormPaths({'type': 'openvpn', 'tls-crypt': _ovpnStaticKey});
    expect(ovpnWithCrypt, contains('tls-crypt'));
    expect(ovpnWithCrypt, isNot(contains('tls-auth')));
    expect(ovpnWithCrypt, isNot(contains('key-direction')));
    expect(ovpnWithCrypt, isNot(contains('tls-crypt-v2')));

    expect(visibleNodeFormPaths({'type': 'http'}), isNot(contains('udp')));
    expect(visibleNodeFormPaths({'type': 'hysteria2'}), isNot(contains('tfo')));
    expect(visibleNodeFormPaths({'type': 'tuic'}), isNot(contains('tfo')));
    expect(visibleNodeFormPaths({'type': 'wireguard'}), isNot(contains('tfo')));

    // Pruning drops stale stream keys AND mutually exclusive OpenVPN control keys.
    final m = <String, Object?>{
      'type': 'vless',
      'network': 'ws',
      'tls': false,
      'flow': 'xtls-rprx-vision',
      'ech-opts': {'enable': true},
      'reality-opts': {'public-key': _pbk},
      'http-opts': {'path': ['/']},
    };
    pruneInconsistentNodeFields(m);
    expect(m.containsKey('flow'), isFalse);
    expect(m.containsKey('ech-opts'), isFalse);
    expect(m.containsKey('reality-opts'), isFalse);
    expect(m.containsKey('http-opts'), isFalse);

    final om = <String, Object?>{
      'type': 'openvpn',
      'tls-auth': _ovpnStaticKey,
      'key-direction': '1',
      'tls-crypt': _ovpnStaticKey,
      'tls-crypt-v2': _ovpnCryptV2Key,
    };
    pruneInconsistentNodeFields(om);
    expect(om.containsKey('tls-auth'), isTrue);
    expect(om.containsKey('key-direction'), isTrue);
    expect(om.containsKey('tls-crypt'), isFalse);
    expect(om.containsKey('tls-crypt-v2'), isFalse);
  });

  // Real pinned Xray v1.260327.0 config check across EVERY Xray-eligible combination!
  final xray = File('build/core/xray.exe');
  test('the pinned Xray accepts every combination it is offered for', () async {
    final pairs = <(String, XrayOutbound)>[];
    for (final (label, d) in drafts) {
      if (!d.xrayOk) continue;
      final o = d.toXray();
      expect(o, isNotNull, reason: label);
      pairs.add((label, o!));
    }
    expect(pairs.length, greaterThan(90));

    // Fast batch validation first (validates all outbounds in one Xray startup).
    final batchCfg = xrayPluginConfig([
      for (var i = 0; i < pairs.length; i++)
        (pairs[i].$2, XrayEndpoint(42000 + i, 'u$i', 'p$i')),
    ]);
    final bp = await Process.start(xray.absolute.path, ['run', '-test', '-config', 'stdin:']);
    bp.stdin.write(jsonEncode(batchCfg));
    await bp.stdin.close();
    final bout = await bp.stdout.transform(utf8.decoder).join();
    final berr = await bp.stderr.transform(utf8.decoder).join();
    if (await bp.exitCode != 0) {
      // Pinpoint the exact failing combination(s) for clear diagnostics.
      for (final (label, o) in pairs) {
        final cfg = xrayPluginConfig([(o, const XrayEndpoint(42000, 'u', 'p'))]);
        final p = await Process.start(xray.absolute.path, ['run', '-test', '-config', 'stdin:']);
        p.stdin.write(jsonEncode(cfg));
        await p.stdin.close();
        final out = await p.stdout.transform(utf8.decoder).join();
        final err = await p.stderr.transform(utf8.decoder).join();
        expect(await p.exitCode, 0, reason: '$label\n${jsonEncode(o)}\n$out$err');
      }
      fail('Batch Xray check failed:\n$bout$berr');
    }
  }, timeout: const Timeout(Duration(minutes: 2)), skip: xray.existsSync() ? false : 'no Xray plugin binary');

  // Real pinned mihomo v1.19.34 config check across EVERY mihomo-eligible combination
  // (including ALL 11 protocols + native OpenVPN + AmneziaWG + node_form H2 combinations)!
  test('the pinned mihomo accepts every combination it is offered for (builder + node_form)', () async {
    final nodes = <GenNode>[];
    var id = 1;
    for (final (label, d) in drafts) {
      if (!d.mihomoOk) continue;
      nodes.add(GenNode(id: id++, spec: d.toMihomo()!, displayName: label));
    }
    // Also validate mihomo-only node_form combos not in NodeBuilder (h2, socks5+tls, http+tls).
    for (final extra in <(String, Map<String, Object?>)>[
      (
        'form-vless-h2-tls',
        {
          'name': 'form-vless-h2-tls',
          'type': 'vless',
          'server': 'a.example.com',
          'port': 443,
          'uuid': _uuid,
          'network': 'h2',
          'tls': true,
          'servername': 'a.example.com',
          'h2-opts': {'path': '/h2', 'host': ['a.example.com']},
        },
      ),
      (
        'form-vmess-h2-tls',
        {
          'name': 'form-vmess-h2-tls',
          'type': 'vmess',
          'server': 'a.example.com',
          'port': 443,
          'uuid': _uuid,
          'alterId': 0,
          'cipher': 'auto',
          'network': 'h2',
          'tls': true,
          'servername': 'a.example.com',
          'h2-opts': {'path': '/h2', 'host': ['a.example.com']},
        },
      ),
      (
        'form-socks5-tls',
        {
          'name': 'form-socks5-tls',
          'type': 'socks5',
          'server': 'a.example.com',
          'port': 1080,
          'tls': true,
          'skip-cert-verify': true,
          'udp': true,
        },
      ),
      (
        'form-http-tls',
        {
          'name': 'form-http-tls',
          'type': 'http',
          'server': 'a.example.com',
          'port': 8443,
          'tls': true,
          'skip-cert-verify': true,
        },
      ),
    ]) {
      nodes.add(GenNode(id: id++, spec: extra.$2, displayName: extra.$1));
    }

    expect(nodes.length, greaterThan(120));
    final gen = generateConfig(
      GenInput(
        nodes: nodes,
        groups: [
          GenGroup(
            name: 'G',
            spec: const {'type': 'select'},
            members: [for (final n in nodes) NodeRef(n.id)],
          ),
        ],
        rules: const ['MATCH,G'],
      ),
    );
    expect(gen.ok, isTrue, reason: '${gen.errors}');
    expect(await TestCore().validate(gen.yaml!), isNull);
  }, skip: hasCore ? false : 'core not built');
}
