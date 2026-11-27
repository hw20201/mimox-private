import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/xray.dart';
import 'package:mimox/domain/yaml_writer.dart';

import '../data/m3_test.dart' show TestCore, hasCore;

const _uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';
const _pbk = 'Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw';
const _pin = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

NodeDraft _base(NodeProto p) => NodeDraft()
  ..proto = p
  ..server = 'a.example.com'
  ..port = 443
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
            final key = c.startsWith('2022-') ? base64.encode(List.filled(c.contains('128') ? 16 : 32, 7)) : 'pw';
            add('ss-$c', d()
              ..ssCipher = c
              ..password = key);
          }
          continue;
        }
        if (p == NodeProto.wireguard) {
          NodeDraft wg() => d()
            ..wgPrivateKey = 'oDSaMOgOrTmOv+bGxy5dddTEDyuv7YbpgLDhF6S773I='
            ..wgPeerPublicKey = 'GNKdkNOL4AoN6tbmVVEpBxOeaYe3cW3rwgjlNzCwgyQ='
            ..wgAddress4 = '10.0.0.2';
          add('wg-basic', wg());
          add('wg-full', wg()
            ..wgAddress6 = 'fd00::2/128'
            ..wgPreSharedKey = 'IX30ycnOkaHM8rMjbQO+5uJxsTF5c6o09g6bSYQiO+s='
            ..wgReserved = '1, 2, 3'
            ..wgMtu = '1280'
            ..wgKeepalive = '25'
            ..wgAllowedIps = '0.0.0.0/0');
          add('wg-v6server', wg()..server = '2001:db8::1');
          continue;
        }
        if (p == NodeProto.hysteria2) {
          add('hy2-plain', d());
          add('hy2-obfs', d()..obfsPassword = 'obfs-pw');
          add('hy2-hop', d()
            ..hopPorts = '20000-30000'
            ..hopInterval = '30');
          add('hy2-hoplist', d()..hopPorts = '443,8443-8450');
          add('hy2-bw', d()
            ..up = '50'
            ..down = '200 Mbps');
          add('hy2-pin', d()
            ..pinSha256 = _pin
            ..insecure = true);
          add('hy2-insecure', d()..insecure = true);
          continue;
        }
        add(tag, d());
        if (s == NodeSec.tls) {
          add('$tag-pin', d()..pinSha256 = _pin);
          add('$tag-insecure', d()..insecure = true);
          add('$tag-alpn', d()..alpn = 'h2,http/1.1');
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
    }
  }
  return out;
}

void main() {
  final drafts = allDrafts();

  test('the matrix covers every protocol', () {
    expect({for (final (_, d) in drafts) d.proto}, NodeProto.values.toSet());
    expect(drafts.length, greaterThan(80));
    for (final (label, d) in drafts) {
      // Only a draft neither core can run is refused, and the form says why.
      if (!d.mihomoOk && !d.xrayOk) {
        expect(d.problem, allOf(contains('mihomo'), contains('Xray')), reason: label);
      } else {
        expect(d.problem, isNull, reason: label);
      }
    }
  });

  test('choices follow both cores', () {
    // REALITY only on raw / gRPC / XHTTP; never for VMess; Trojan always secured.
    expect(secsOf(NodeProto.vless, NodeNet.ws), [NodeSec.none, NodeSec.tls]);
    expect(secsOf(NodeProto.vless, NodeNet.httpupgrade), [NodeSec.none, NodeSec.tls]);
    expect(secsOf(NodeProto.vless, NodeNet.xhttp), contains(NodeSec.reality));
    expect(secsOf(NodeProto.vmess, NodeNet.tcp), isNot(contains(NodeSec.reality)));
    expect(secsOf(NodeProto.trojan, NodeNet.ws), [NodeSec.tls]);
    // Hysteria2 has no transports or REALITY; it has port hopping.
    expect(netsOf(NodeProto.hysteria2), isEmpty);
    // Vision only on VLESS raw TCP with TLS / REALITY.
    expect((_base(NodeProto.vless)
          ..net = NodeNet.ws
          ..sec = NodeSec.tls)
        .visionAllowed, isFalse);
    // Engines.
    expect((_base(NodeProto.vmess)..net = NodeNet.xhttp).mihomoOk, isFalse);
    expect((_base(NodeProto.tuic)).xrayOk, isFalse);
    expect((_base(NodeProto.anytls)).xrayOk, isFalse);
    expect((_base(NodeProto.vless)
          ..sec = NodeSec.tls
          ..insecure = true)
        .xrayOk, isFalse);
    expect((_base(NodeProto.vless)
          ..sec = NodeSec.tls
          ..insecure = true
          ..pinSha256 = _pin)
        .xrayOk, isTrue);
    expect((_base(NodeProto.vless)..net = NodeNet.xhttp).recommended, 'xray');
    expect((_base(NodeProto.vless)..net = NodeNet.tcp).recommended, 'mihomo');
    expect(_base(NodeProto.hysteria2).recommended, 'mihomo');
  });

  test('WireGuard: both cores, fields checked', () {
    final d = _base(NodeProto.wireguard)
      ..wgPrivateKey = 'oDSaMOgOrTmOv+bGxy5dddTEDyuv7YbpgLDhF6S773I='
      ..wgPeerPublicKey = 'GNKdkNOL4AoN6tbmVVEpBxOeaYe3cW3rwgjlNzCwgyQ='
      ..wgAddress4 = '10.0.0.2'
      ..wgReserved = '1,2,3';
    expect(d.problem, isNull);
    expect(d.mihomoOk && d.xrayOk, isTrue);
    expect(d.recommended, 'mihomo');
    final m = d.toMihomo()!;
    expect(m['ip'], '10.0.0.2');
    expect(m['reserved'], [1, 2, 3]);
    final x = d.toXray()!;
    final st = x['settings'] as Map;
    expect(st['address'], ['10.0.0.2/32']);
    expect(((st['peers'] as List).single as Map)['endpoint'], 'a.example.com:443');
    expect((d..wgReserved = '1,2').problem, contains('Reserved'));
    expect((d
          ..wgReserved = ''
          ..wgPrivateKey = 'short')
        .problem, isNotNull);
    expect((d
          ..wgPrivateKey = 'oDSaMOgOrTmOv+bGxy5dddTEDyuv7YbpgLDhF6S773I='
          ..wgAddress4 = 'fd00::2')
        .problem, isNotNull);
  });

  test('switching protocol keeps the choices valid', () {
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
      ..net = NodeNet.ws
      ..sec = NodeSec.reality;
    d.normalize();
    expect(d.sec, NodeSec.tls);
  });

  test('outputs carry what was filled in', () {
    final hu = (_base(NodeProto.vless)
          ..net = NodeNet.httpupgrade
          ..sec = NodeSec.tls
          ..path = '/up')
        .toMihomo()!;
    expect(hu['network'], 'ws');
    expect((hu['ws-opts'] as Map)['v2ray-http-upgrade'], isTrue);

    final r = _base(NodeProto.vless)
      ..net = NodeNet.tcp
      ..sec = NodeSec.reality
      ..vision = true;
    final rm = r.toMihomo()!;
    expect(rm['flow'], 'xtls-rprx-vision');
    expect(rm['tls'], isTrue);
    expect((rm['reality-opts'] as Map)['public-key'], _pbk);
    final rx = r.toXray()!;
    expect((rx['streamSettings'] as Map)['security'], 'reality');

    final hy = (_base(NodeProto.hysteria2)
          ..hopPorts = '20000-30000'
          ..hopInterval = '30'
          ..obfsPassword = 'obfs-pw'
          ..up = '50');
    final hm = hy.toMihomo()!;
    expect(hm['ports'], '20000-30000');
    expect(hm['hop-interval'], 30);
    expect(hm['obfs'], 'salamander');
    final hx = hy.toXray()!;
    final fm = (hx['streamSettings'] as Map)['finalmask'] as Map;
    expect(((fm['quicParams'] as Map)['udpHop'] as Map)['ports'], '20000-30000');
    expect((fm['quicParams'] as Map)['brutalUp'], '50 mbps');
    expect((fm['udp'] as List).single['type'], 'salamander');

    // A pinned certificate replaces "skip verification" on both cores.
    final pin = (_base(NodeProto.vmess)
      ..sec = NodeSec.tls
      ..insecure = true
      ..pinSha256 = _pin);
    expect(pin.toMihomo()!['skip-cert-verify'], isNull);
    expect(pin.toMihomo()!['fingerprint'], _pin);
    expect((((pin.toXray()!['streamSettings'] as Map)['tlsSettings']) as Map)['pinnedPeerCertSha256'], _pin);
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
    expect(n, greaterThan(50));
  }, timeout: const Timeout(Duration(minutes: 5)), skip: xray.existsSync() ? false : 'no Xray plugin binary');

  test('mihomo accepts every combination it is offered for', () async {
    final proxies = [
      for (final (label, d) in drafts)
        if (d.mihomoOk && d.problem == null) {...d.toMihomo()!, 'name': label},
    ];
    expect(proxies.length, greaterThan(60));
    final yaml = toYaml({
      'mixed-port': 0,
      'proxies': proxies,
      'proxy-groups': [
        {'name': 'G', 'type': 'select', 'proxies': [for (final p in proxies) p['name']]},
      ],
      'rules': ['MATCH,G'],
    });
    expect(await TestCore().validate(yaml), isNull);
  }, skip: hasCore ? false : 'core not built');
}
