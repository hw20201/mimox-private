import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/share_link.dart';

String vmessLink(Map<String, Object?> j) => 'vmess://${base64.encode(utf8.encode(jsonEncode(j)))}';

/// SPEC §4.2 ✅: at least 5 realistic samples per scheme, round-tripped.
final samples = <String, List<String>>{
  'vless': [
    'vless://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0@example.com:443?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=Ae8PVRZ3Vfe4ZRY_cFl9n-SoLXdVt2_rAxW1cDLm_Rk&sid=6ba85179e30d4fc2&type=tcp&flow=xtls-rprx-vision#%E9%A6%99%E6%B8%AF%2001',
    'vless://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0@1.2.3.4:8443?encryption=none&security=tls&sni=cdn.example.com&type=ws&host=cdn.example.com&path=%2Fws%3Fed%3D2048#ws-tls',
    'vless://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0@[2001:db8::1]:443?security=tls&sni=a.example.com&type=grpc&serviceName=grpc-svc&alpn=h2#v6-grpc',
    'vless://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0@x.example.com:443?security=reality&sni=www.apple.com&fp=safari&pbk=Ae8PVRZ3Vfe4ZRY_cFl9n-SoLXdVt2_rAxW1cDLm_Rk&sid=ab&type=xhttp&path=%2Fxh&host=x.example.com&mode=stream-one#xhttp-reality',
    'vless://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0@h.example.com:80?type=httpupgrade&host=h.example.com&path=%2Fup#httpupgrade-plain',
    'vless://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0@e.example.com:443?security=tls&type=ws&path=%2F&ed=2048#early-data',
  ],
  'vmess': [
    vmessLink({'v': '2', 'ps': '日本 01', 'add': 'jp.example.com', 'port': '443', 'id': '0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0', 'aid': '0', 'scy': 'auto', 'net': 'ws', 'type': 'none', 'host': 'jp.example.com', 'path': '/vm', 'tls': 'tls', 'sni': 'jp.example.com'}),
    vmessLink({'v': '2', 'ps': 'tcp', 'add': '1.2.3.4', 'port': 10086, 'id': '0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0', 'aid': 0, 'net': 'tcp', 'type': 'none', 'tls': ''}),
    vmessLink({'v': '2', 'ps': 'grpc', 'add': 'g.example.com', 'port': '443', 'id': '0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0', 'aid': '0', 'scy': 'aes-128-gcm', 'net': 'grpc', 'path': 'svc', 'tls': 'tls', 'alpn': 'h2'}),
    vmessLink({'v': '2', 'ps': 'h2', 'add': 'h.example.com', 'port': '443', 'id': '0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0', 'aid': '0', 'net': 'h2', 'host': 'h.example.com', 'path': '/h2', 'tls': 'tls'}),
    vmessLink({'v': '2', 'ps': 'http-obfs', 'add': 'o.example.com', 'port': '80', 'id': '0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0', 'aid': '0', 'net': 'tcp', 'type': 'http', 'host': 'o.example.com', 'path': '/'}),
  ],
  'trojan': [
    'trojan://p%40ss%3Aword@t.example.com:443?sni=t.example.com#trojan-basic',
    'trojan://pass@t.example.com:443?sni=t.example.com&type=ws&path=%2Ftj&host=t.example.com#trojan-ws',
    'trojan://pass@t.example.com:443?sni=t.example.com&type=grpc&serviceName=tj#trojan-grpc',
    'trojan://pass@1.2.3.4:443?allowInsecure=1&alpn=h2,http%2F1.1#insecure',
    'trojan://pass@[2001:db8::2]:8443?sni=v6.example.com&fp=firefox#v6',
  ],
  'ss': [
    'ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ@ss.example.com:8388#sip002',
    'ss://2022-blake3-aes-256-gcm:YctPZ6U7xPPcU%2Bgp3u%2B0tx%2FtRizJN9K8y%2BuKlW2qjlI%3D@ss.example.com:8388#ss2022',
    'ss://YWVzLTEyOC1nY206cGFzcw@ss.example.com:443/?plugin=obfs-local%3Bobfs%3Dhttp%3Bobfs-host%3Dwww.bing.com#obfs',
    'ss://Y2hhY2hhMjAtaWV0Zi1wb2x5MTMwNTpwYXNz@ss.example.com:443/?plugin=v2ray-plugin%3Bmode%3Dwebsocket%3Bhost%3Dss.example.com%3Bpath%3D%2Fv2%3Btls#v2ray-plugin',
    'ss://YWVzLTI1Ni1nY206cGFzc3dvcmRAMS4yLjMuNDo4Mzg4#legacy',
  ],
  'hysteria2': [
    'hysteria2://secret@hy.example.com:443/?sni=hy.example.com#hy2',
    'hy2://secret@hy.example.com:443?obfs=salamander&obfs-password=obfspw&sni=hy.example.com#hy2-obfs',
    'hysteria2://secret@hy.example.com:443,20000-30000/?sni=hy.example.com#hopping',
    'hysteria2://secret@1.2.3.4:8443/?insecure=1&pinSHA256=BA:88:2A:2C:3E:5E:D7:0B:8C:7E:3C:5A:9F:3A:44:27:7D:D2:9B:4B:6E:8E:41:5A:E7:C0:F1:7B:D2:63:7C:01#pinned',
    'hysteria2://secret@hy.example.com:443/?mport=40000-50000&alpn=h3#mport',
  ],
  'tuic': [
    'tuic://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:pass@tu.example.com:443?congestion_control=bbr&alpn=h3&sni=tu.example.com&udp_relay_mode=native#tuic',
    'tuic://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:pass@1.2.3.4:443?congestion_control=cubic&udp_relay_mode=quic&allow_insecure=1#tuic-insecure',
    'tuic://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:p%23ss@tu.example.com:8443?disable_sni=1#tuic-nosni',
    'tuic://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:pass@[2001:db8::3]:443?alpn=h3#tuic-v6',
    'tuic://0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:pass@tu.example.com:443#tuic-min',
  ],
  'wireguard': [
    'wireguard://cGFzc3dvcmRwYXNzd29yZHBhc3N3b3JkcGFzc3dvcmQ%3D@wg.example.com:51820?publickey=bmV3a2V5bmV3a2V5bmV3a2V5bmV3a2V5bmV3a2V5MQ%3D%3D&address=10.0.0.2%2F32&mtu=1280#wg',
    'wireguard://cHJpdg%3D%3D@1.2.3.4:2408?publickey=cHVi&address=172.16.0.2%2F32,2606:4700::2%2F128&reserved=1,2,3#warp',
    'wg://cHJpdg%3D%3D@wg.example.com:51820?publickey=cHVi&address=10.0.0.3&reserved=AQID#wg-b64-reserved',
    'wireguard://cHJpdg%3D%3D@wg.example.com:51820?publickey=cHVi&presharedkey=cHNr&address=10.0.0.4#wg-psk',
    'wireguard://cHJpdg%3D%3D@[2001:db8::4]:51820?publickey=cHVi&address=fd00::4%2F128#wg-v6only',
  ],
  'anytls': [
    'anytls://pass@any.example.com:443?sni=any.example.com#anytls',
    'anytls://pass@1.2.3.4:443?insecure=1#anytls-insecure',
    'anytls://p%3Ass@any.example.com:8443?sni=a.example.com&alpn=h2#anytls-alpn',
    'anytls://pass@[2001:db8::5]:443#anytls-v6',
    'anytls://pass@any.example.com:443?fp=chrome#anytls-fp',
  ],
  'socks5/http': [
    'socks5://user:pass@s.example.com:1080#socks-auth',
    'socks5://s.example.com:1080#socks-noauth',
    'socks://dXNlcjpwYXNz@s.example.com:1080#v2rayn-socks',
    'http://user:pass@h.example.com:8080#http-auth',
    'https://user:pass@h.example.com:443#https',
  ],
};

void main() {
  group('round-trip parse → export → parse', () {
    for (final e in samples.entries) {
      test('${e.key}: ${e.value.length} samples', () {
        expect(e.value.length, greaterThanOrEqualTo(5));
        for (final link in e.value) {
          final first = parseShareLink(link);
          final exported = exportShareLink(first);
          expect(exported.link, isNotNull, reason: link);
          expect(exported.lostFields, isEmpty, reason: '$link lost ${exported.lostFields}');
          final second = parseShareLink(exported.link!);
          expect(second, equals(first), reason: '$link\n→ ${exported.link}');
        }
      });
    }
  });

  group('field mapping', () {
    test('vless reality vision', () {
      final p = parseShareLink(samples['vless']![0]);
      expect(p['name'], '香港 01');
      expect(p['type'], 'vless');
      expect(p['port'], 443);
      expect(p['tls'], true);
      expect(p['flow'], 'xtls-rprx-vision');
      expect(p['servername'], 'www.microsoft.com');
      expect(p['reality-opts'], {'public-key': 'Ae8PVRZ3Vfe4ZRY_cFl9n-SoLXdVt2_rAxW1cDLm_Rk', 'short-id': '6ba85179e30d4fc2'});
      expect(p['network'], 'tcp');
      expect(p.containsKey('encryption'), isFalse, reason: 'encryption=none is the default');
    });

    test('vless ws path keeps its own query; ed= becomes early data', () {
      final ws = parseShareLink(samples['vless']![1])['ws-opts'] as Map;
      expect(ws['path'], '/ws?ed=2048');
      final ed = parseShareLink(samples['vless']![5])['ws-opts'] as Map;
      expect(ed['max-early-data'], 2048);
      expect(ed['early-data-header-name'], 'Sec-WebSocket-Protocol');
    });

    test('vless IPv6 host', () {
      expect(parseShareLink(samples['vless']![2])['server'], '2001:db8::1');
    });

    test('vless xhttp + extra maps to mihomo xhttp-opts', () {
      const extra = '{"xPaddingBytes":"100-1000","noGRPCHeader":true,"xmux":{"maxConcurrency":"16-32"}}';
      final p = parseShareLink('vless://u@x.example.com:443?security=tls&type=xhttp&path=%2Fx&mode=auto'
          '&extra=${Uri.encodeComponent(extra)}#x');
      expect(p['xhttp-opts'], {
        'path': '/x',
        'mode': 'auto',
        'x-padding-bytes': '100-1000',
        'no-grpc-header': true,
        'reuse-settings': {'max-concurrency': '16-32'},
      });
      // Export cannot express the extra fields; it must say so (SPEC §4.3).
      final r = exportShareLink(p);
      expect(r.lostFields, containsAll(['xhttp-opts.x-padding-bytes', 'xhttp-opts.reuse-settings']));
    });

    test('ss SIP002, SS2022 and legacy forms', () {
      expect(parseShareLink(samples['ss']![0]), containsPair('cipher', 'aes-256-gcm'));
      expect(parseShareLink(samples['ss']![0]), containsPair('password', 'password'));
      final ss22 = parseShareLink(samples['ss']![1]);
      expect(ss22['cipher'], '2022-blake3-aes-256-gcm');
      expect(ss22['password'], 'YctPZ6U7xPPcU+gp3u+0tx/tRizJN9K8y+uKlW2qjlI=', reason: '+ must not become a space');
      final legacy = parseShareLink(samples['ss']![4]);
      expect([legacy['server'], legacy['port'], legacy['name']], ['1.2.3.4', 8388, 'legacy']);
      expect(parseShareLink(samples['ss']![2])['plugin-opts'], {'mode': 'http', 'host': 'www.bing.com'});
    });

    test('hysteria2 colon-separated pin is normalised to hex', () {
      expect(parseShareLink(samples['hysteria2']![3])['fingerprint'],
          'ba882a2c3e5ed70b8c7e3c5a9f3a44277dd29b4b6e8e415ae7c0f17bd2637c01');
    });

    test('hysteria2 port hopping', () {
      final p = parseShareLink(samples['hysteria2']![2]);
      expect(p['port'], 443);
      expect(p['ports'], '443,20000-30000');
      expect(parseShareLink(samples['hysteria2']![4])['ports'], '40000-50000');
    });

    test('wireguard address split and reserved forms', () {
      final warp = parseShareLink(samples['wireguard']![1]);
      expect(warp['ip'], '172.16.0.2');
      expect(warp['ipv6'], '2606:4700::2');
      expect(warp['reserved'], [1, 2, 3]);
      expect(parseShareLink(samples['wireguard']![2])['reserved'], [1, 2, 3]);
    });

    test('v2rayN base64 socks user-info', () {
      final p = parseShareLink(samples['socks5/http']![2]);
      expect([p['username'], p['password']], ['user', 'pass']);
    });

    test('missing name falls back to server:port', () {
      expect(parseShareLink('trojan://pw@t.example.com:443')['name'], 't.example.com:443');
    });
  });

  group('malformed links fail with a reason, never crash', () {
    const bad = {
      'vless://@example.com:443#no-uuid': 'missing uuid',
      'vless://uuid@example.com#no-port': 'missing port',
      'vless://uuid@example.com:99999#bad-port': 'bad port',
      'vless://uuid@example.com:443?type=kcp#unsupported-transport': 'unsupported transport',
      'vmess://not-base64!!!': 'not base64',
      'vmess://eyJhZGQiOiIifQ==': 'missing server',
      'trojan://@t.example.com:443': 'missing password',
      'ss://bm90LWEtcGFpcg@ss.example.com:8388': 'bad ss user info',
      'ss://YWVzLTI1Ni1nY206cGFzcw@ss.example.com:8388/?plugin=kcptun': 'unsupported ss plugin',
      'wireguard://cHJpdg@wg.example.com:51820?address=10.0.0.2': 'missing peer public key',
      'wireguard://cHJpdg@wg.example.com:51820?publickey=cHVi&address=10.0.0.2&reserved=1,2': 'bad reserved',
      'ftp://x@y:1': 'unsupported scheme',
      'hysteria2://pw@h.example.com:443?pinSHA256=deadbeef': 'SHA-256 fingerprint',
      'just text': 'not a share link',
    };
    for (final e in bad.entries) {
      test(e.key, () {
        expect(
          () => parseShareLink(e.key),
          throwsA(isA<FormatException>().having((x) => x.message, 'message', contains(e.value))),
        );
      });
    }
  });
}
