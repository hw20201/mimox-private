import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/xray.dart';
import 'package:mimox/ui/node_form.dart';

import '../data/m3_test.dart' show TestCore, hasCore;

const _uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';
const _pbk = 'Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw';
const _pin = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

NodeDraft _base(NodeProto p) => NodeDraft()
  ..proto = p
  ..server = 'a.example.com'
  ..port = p == NodeProto.openvpn ? 1194 : 443
  ..uuid = _uuid
  ..password = 'pw'
  ..sni = 'a.example.com'
  ..realityPublicKey = _pbk
  ..realityShortId = '6ba85179e30d4fc2';

/// Every combination the form can produce, each with a short label.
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
            add(
              'ss-$c',
              d()
                ..ssCipher = c
                ..password = key,
            );
          }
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
          add(
            'ovpn-udp-pass',
            d()
              ..username = 'alice'
              ..password = 'secret'
              ..ovpnProto = 'udp'
              ..ovpnCipher = 'AES-256-GCM'
              ..ovpnAuth = 'SHA256',
          );
          add(
            'ovpn-tcp-cert',
            d()
              ..port = 443
              ..username = ''
              ..password = ''
              ..ovpnProto = 'tcp'
              ..ovpnCipher = 'AES-128-CBC'
              ..ovpnAuth = 'SHA512'
              ..ovpnCompress = 'stub'
              ..ovpnCa = '-----BEGIN CERTIFICATE-----\nFAKECA\n-----END CERTIFICATE-----'
              ..ovpnCert = '-----BEGIN CERTIFICATE-----\nFAKECERT\n-----END CERTIFICATE-----'
              ..ovpnKey = '-----BEGIN PRIVATE KEY-----\nFAKEKEY\n-----END PRIVATE KEY-----',
          );
          continue;
        }
        if (p == NodeProto.hysteria2) {
          add('hy2-plain', d());
          add('hy2-obfs', d()..obfsPassword = 'obfs-pw');
          add(
            'hy2-hop',
            d()
              ..hopPorts = '20000-30000'
              ..hopInterval = '30',
          );
          add('hy2-hoplist', d()..hopPorts = '443,8443-8450');
          add(
            'hy2-bw',
            d()
              ..up = '50'
              ..down = '200 Mbps',
          );
          add(
            'hy2-pin',
            d()
              ..pinSha256 = _pin
              ..insecure = true,
          );
          add('hy2-insecure', d()..insecure = true);
          add(
            'hy2-ech',
            d()
              ..echEnable = true
              ..echQueryServerName = 'cloudflare-ech.com',
          );
          continue;
        }
        add(tag, d());
        if (n == NodeNet.http) {
          add('$tag-post', d()..httpMethod = 'POST');
        }
        if (s == NodeSec.tls) {
          add('$tag-pin', d()..pinSha256 = _pin);
          add('$tag-insecure', d()..insecure = true);
          add('$tag-alpn', d()..alpn = 'h2,http/1.1');
          add(
            '$tag-ech',
            d()
              ..echEnable = true
              ..echQueryServerName = 'cloudflare-ech.com',
          );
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
    if (hasBuiltinTls(p) && p != NodeProto.hysteria2) {
      add('${p.name}-pin', _base(p)..pinSha256 = _pin);
      add('${p.name}-insecure', _base(p)..insecure = true);
      add(
        '${p.name}-ech',
        _base(p)
          ..echEnable = true
          ..echQueryServerName = 'cloudflare-ech.com',
      );
    }
  }
  return out;
}

void main() {
  final drafts = allDrafts();

  test('the matrix covers every protocol', () {
    expect({for (final (_, d) in drafts) d.proto}, NodeProto.values.toSet());
    expect(drafts.length, greaterThan(100));
    for (final (label, d) in drafts) {
      // Only a draft neither core can run is refused, and the form says why.
      if (!d.mihomoOk && !d.xrayOk) {
        expect(d.problem, allOf(contains('mihomo'), contains('Xray')), reason: label);
      } else {
        expect(d.problem, isNull, reason: label);
      }
    }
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
    // Protocols with no generic transport or REALITY.
    expect(netsOf(NodeProto.hysteria2), isEmpty);
    expect(netsOf(NodeProto.openvpn), isEmpty);
    // Vision only on VLESS raw TCP with TLS / REALITY.
    expect(
      (_base(NodeProto.vless)
            ..net = NodeNet.ws
            ..sec = NodeSec.tls)
          .visionAllowed,
      isFalse,
    );
    expect(
      (_base(NodeProto.vless)
            ..net = NodeNet.http
            ..sec = NodeSec.tls)
          .visionAllowed,
      isFalse,
    );
    // Strict engine gates: never offer a core that cannot run the draft.
    expect((_base(NodeProto.vmess)..net = NodeNet.xhttp).mihomoOk, isFalse);
    expect((_base(NodeProto.trojan)..net = NodeNet.xhttp).mihomoOk, isFalse);
    expect((_base(NodeProto.tuic)).xrayOk, isFalse);
    expect((_base(NodeProto.anytls)).xrayOk, isFalse);
    expect((_base(NodeProto.openvpn)).xrayOk, isFalse);
    expect((_base(NodeProto.openvpn)).mihomoOk, isTrue);
    expect(
      (_base(NodeProto.wireguard)..wgAwgJc = '4').xrayOk,
      isFalse,
    );
    expect(
      (_base(NodeProto.vless)
            ..sec = NodeSec.tls
            ..insecure = true)
          .xrayOk,
      isFalse,
    );
    expect(
      (_base(NodeProto.vless)
            ..sec = NodeSec.tls
            ..insecure = true
            ..pinSha256 = _pin)
          .xrayOk,
      isTrue,
    );
    // ECH on Xray without SNI / query domain / static config must block Xray cleanly.
    expect(
      (_base(NodeProto.vless)
            ..sec = NodeSec.tls
            ..sni = ''
            ..echEnable = true)
          .xrayOk,
      isFalse,
    );
    expect((_base(NodeProto.vless)..net = NodeNet.xhttp).recommended, 'xray');
    expect((_base(NodeProto.vless)..net = NodeNet.tcp).recommended, 'mihomo');
    expect(_base(NodeProto.hysteria2).recommended, 'mihomo');
    expect(_base(NodeProto.openvpn).recommended, 'mihomo');
  });

  test('WireGuard & OpenVPN drafts validate fields strictly', () {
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

    final ovpn = _base(NodeProto.openvpn)
      ..username = ''
      ..password = '';
    expect(ovpn.problem, contains('OpenVPN'));
    ovpn
      ..username = 'alice'
      ..password = 'pw';
    expect(ovpn.problem, isNull);
    expect(ovpn.xrayOk, isFalse);
    expect(ovpn.toXray(), isNull);
    expect(ovpn.toMihomo()!['type'], 'openvpn');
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

  test('node_form edit schema never exposes invalid protocol/field combinations and prunes stale keys', () {
    // Trojan: only tcp/ws/grpc; never http/h2/xhttp.
    expect(nodeFormChoices({'type': 'trojan'}, 'network'), ['tcp', 'ws', 'grpc']);
    // VMess: no xhttp (mihomo does not support VMess XHTTP).
    expect(nodeFormChoices({'type': 'vmess'}, 'network'), ['tcp', 'ws', 'grpc', 'h2', 'http']);
    // VLESS: supports all 6 mihomo transports.
    expect(nodeFormChoices({'type': 'vless'}, 'network'), ['tcp', 'ws', 'grpc', 'h2', 'http', 'xhttp']);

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

    // WireGuard / Shadowsocks / OpenVPN: never show TLS fields; OpenVPN/HTTP never show udp/tfo.
    for (final proto in ['wireguard', 'ss', 'openvpn']) {
      final paths = visibleNodeFormPaths({'type': proto});
      expect(paths, isNot(contains('skip-cert-verify')), reason: proto);
      expect(paths, isNot(contains('alpn')), reason: proto);
      expect(paths, isNot(contains('ech-opts.enable')), reason: proto);
    }
    expect(visibleNodeFormPaths({'type': 'openvpn'}), isNot(contains('udp')));
    expect(visibleNodeFormPaths({'type': 'openvpn'}), isNot(contains('tfo')));
    expect(visibleNodeFormPaths({'type': 'http'}), isNot(contains('udp')));
    expect(visibleNodeFormPaths({'type': 'hysteria2'}), isNot(contains('tfo')));
    expect(visibleNodeFormPaths({'type': 'tuic'}), isNot(contains('tfo')));
    expect(visibleNodeFormPaths({'type': 'wireguard'}), isNot(contains('tfo')));

    // Pruning drops stale keys when switching network or turning TLS off.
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
  });

  // Each combination through the pinned cores' own config checks.
  final xray = File('build/core/xray.exe');
  test('the pinned Xray accepts every combination it is offered for', () async {
    var n = 0;
    for (final (label, d) in drafts) {
      if (!d.xrayOk || d.problem != null) continue;
      final o = d.toXray();
      expect(o, isNotNull, reason: label);
      final cfg = xrayPluginConfig([(o!, XrayEndpoint(42000, 'u', 'p'))]);
      final p = await Process.start(xray.absolute.path, ['run', '-test', '-config', 'stdin:']);
      p.stdin.write(jsonEncode(cfg));
      await p.stdin.close();
      final out = await p.stdout.transform(utf8.decoder).join();
      final err = await p.stderr.transform(utf8.decoder).join();
      expect(await p.exitCode, 0, reason: '$label\n${jsonEncode(o)}\n$out$err');
      n++;
    }
    expect(n, greaterThan(60));
  }, timeout: const Timeout(Duration(minutes: 5)), skip: xray.existsSync() ? false : 'no Xray plugin binary');

  test('mihomo + built-in OpenVPN bridge accept every combination they are offered for', () async {
    final nodes = <GenNode>[];
    var id = 1;
    for (final (label, d) in drafts) {
      if (!d.mihomoOk || d.problem != null) continue;
      nodes.add(GenNode(id: id++, spec: d.toMihomo()!, displayName: label));
    }
    expect(nodes.length, greaterThan(75));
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
