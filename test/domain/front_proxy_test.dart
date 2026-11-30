import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/front_proxy.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/openvpn.dart';
import 'package:mimox/domain/xray.dart';
import 'package:mimox/domain/yaml_writer.dart';
import 'package:mimox/ui/node_form.dart';

import '../data/m3_test.dart' show TestCore, hasCore;

const _uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';

GenResult _gen(List<GenNode> nodes, {Map<String, Map<String, Object?>> providers = const {}}) => generateConfig(GenInput(
      nodes: nodes,
      groups: [
        GenGroup(name: 'P', spec: const {'type': 'select'}, members: [NodeRef(nodes.first.id)]),
      ],
      rules: const ['MATCH,P'],
      proxyProviders: providers,
    ));

GenNode _ss(int id, String name, [Map<String, Object?> extra = const {}]) => GenNode(
      id: id,
      displayName: name,
      spec: {'name': name, 'type': 'ss', 'server': 's.example.com', 'port': 8388, 'cipher': 'aes-128-gcm', 'password': 'p', ...extra},
    );

void main() {
  group('front proxy (前置代理)', () {
    test('an inline HTTP front becomes its own proxy and the node dials through it', () async {
      final r = _gen([
        _ss(1, 'A', {
          nodeFrontKey: {'type': 'http', 'server': '10.0.0.1', 'port': 8080, 'username': 'u', 'password': 'p'},
        }),
      ]);
      expect(r.errors, isEmpty);
      final proxies = (r.config['proxies'] as List).cast<Map>();
      expect(proxies, hasLength(2));
      final front = proxies.firstWhere((p) => p['type'] == 'http');
      final a = proxies.firstWhere((p) => p['name'] == 'A');
      expect(a['dialer-proxy'], front['name']);
      expect(a.containsKey(nodeFrontKey), isFalse);
      expect(front, containsPair('server', '10.0.0.1'));
      expect(front, containsPair('username', 'u'));
      // The front stays out of the groups.
      expect(((r.config['proxy-groups'] as List).single as Map)['proxies'], ['A']);
      if (hasCore) expect(await TestCore().validate(r.yaml!), isNull);
    });

    test('a dialer-proxy name that is not in the config is a clear error', () {
      final r = _gen([_ss(1, 'A', {'dialer-proxy': 'missing'})]);
      expect(r.errors.map((e) => e.message).join(), contains('missing'));
      // ... a warning when a provider might supply it
      final w = _gen([_ss(1, 'A', {'dialer-proxy': 'missing'})], providers: {
        'pv': {'type': 'http', 'url': 'https://x.example/p.yaml', 'path': './p.yaml'},
      });
      expect(w.errors, isEmpty);
      expect(w.warnings.map((e) => e.message).join(), contains('missing'));
      // ... and an existing node is fine.
      expect(_gen([_ss(1, 'A', {'dialer-proxy': 'B'}), _ss(2, 'B')]).errors, isEmpty);
    });

    test('front and dialer-proxy together, or a bad front, are refused', () {
      expect(
        _gen([
          _ss(1, 'A', {
            'dialer-proxy': 'DIRECT',
            nodeFrontKey: {'type': 'socks5', 'server': 'f', 'port': 1080},
          }),
        ]).errors,
        isNotEmpty,
      );
      expect(frontProblem({'type': 'http', 'server': '', 'port': 1}), isNotNull);
      expect(frontProblem({'type': 'http', 'server': 'f', 'port': 70000}), isNotNull);
      expect(frontProblem({'type': 'socks5', 'server': 'f', 'port': 1, 'tls': true}), isNotNull);
      expect(frontProblem({'type': 'ss', 'server': 'f', 'port': 1}), isNotNull);
      expect(frontProblem({'type': 'socks5', 'server': 'f', 'port': '1080'}), isNull);
    });

    test('the node builder adds a front and keeps the node on mihomo', () {
      final d = NodeDraft()
        ..proto = NodeProto.vless
        ..server = 'v.example.com'
        ..uuid = _uuid
        ..sec = NodeSec.tls
        ..sni = 'v.example.com'
        ..frontType = 'http'
        ..frontServer = '10.0.0.1'
        ..frontPort = '8080';
      d.normalize();
      expect(d.problem, isNull);
      expect(d.xrayOk, isFalse);
      expect(d.toXray(), isNull);
      expect(d.toMihomo()![nodeFrontKey], {'type': 'http', 'server': '10.0.0.1', 'port': 8080});
      d.frontPort = '';
      expect(d.problem, isNotNull);

      // Only mihomo chains: a node mihomo cannot run gets no front.
      final x = NodeDraft()
        ..proto = NodeProto.vmess
        ..net = NodeNet.xhttp
        ..frontType = 'socks5';
      x.normalize();
      expect(x.frontType, '');
    });
  });

  group('core parameter audit fixes', () {
    test('Hysteria2 hop-interval is a string (JSON delay path)', () {
      final d = NodeDraft()
        ..proto = NodeProto.hysteria2
        ..server = 'h.example.com'
        ..password = 'p'
        ..hopPorts = '20000-30000'
        ..hopInterval = '30';
      d.normalize();
      expect(d.toMihomo()!['hop-interval'], '30');
    });

    test('Hysteria2 bandwidth below Xray Brutal minimum leaves Xray out', () {
      NodeDraft hy(String bw) => NodeDraft()
        ..proto = NodeProto.hysteria2
        ..server = 'h.example.com'
        ..password = 'p'
        ..up = bw
        ..down = bw;
      expect(hy('500 kbps').xrayOk, isFalse);
      expect(hy('500 kbps').mihomoOk, isTrue);
      expect(hy('0.1').xrayOk, isFalse);
      expect(hy('1').xrayOk, isTrue);
      expect(hy('100').toXray(), isNotNull);
      expect(xrayBandwidthBytesPerSec('512 kbps'), 65536);
      expect(xrayOutboundFromMihomo({'name': 'h', 'type': 'hysteria2', 'server': 'h', 'port': 443, 'password': 'p', 'up': '100 kbps'}), isNull);
    });

    test('OpenVPN control keys must be in the format mihomo decodes', () {
      final static = '-----BEGIN OpenVPN Static key V1-----\n'
          '${List.filled(16, '0123456789abcdef0123456789abcdef').join('\n')}\n'
          '-----END OpenVPN Static key V1-----';
      final v2 = '-----BEGIN OpenVPN tls-crypt-v2 client key-----\n'
          '${base64.encode(List.filled(300, 9))}\n'
          '-----END OpenVPN tls-crypt-v2 client key-----';
      expect(openVpnControlKeyProblem('tls-auth', static), isNull);
      expect(openVpnControlKeyProblem('tls-crypt', static), isNull);
      expect(openVpnControlKeyProblem('tls-auth', 'garbage'), isNotNull);
      expect(openVpnControlKeyProblem('tls-crypt', static.replaceFirst('0123', '')), isNotNull);
      expect(openVpnControlKeyProblem('tls-crypt-v2', v2), isNull);
      expect(openVpnControlKeyProblem('tls-crypt-v2', static), isNotNull);
      expect(openVpnControlKeyProblem('', ''), isNull);
    });

    test('an edit Xray cannot carry drops the Xray outbound instead of running the old one', () {
      final before = {'name': 'v', 'type': 'vless', 'server': 'a.example.com', 'port': 443, 'uuid': _uuid, 'network': 'tcp', 'udp': true};
      final stored = xrayOutboundFromMihomo(before)!;
      // name / udp: nothing Xray runs changed.
      expect(xrayAfterEdit(before, {...before, 'name': 'w', 'udp': false}, stored), same(stored));
      // a convertible change follows the edit
      final moved = xrayAfterEdit(before, {...before, 'server': 'b.example.com'}, stored)!;
      expect(jsonEncode(moved), contains('b.example.com'));
      // a front / skip-cert-verify edit: mihomo runs it
      expect(xrayAfterEdit(before, {...before, 'dialer-proxy': 'B'}, stored), isNull);
      expect(xrayAfterEdit(before, {...before, 'tls': true, 'skip-cert-verify': true}, stored), isNull);
    });

    test('WireGuard maps from mihomo to Xray (but not AmneziaWG)', () {
      final wg = {
        'name': 'w', 'type': 'wireguard', 'server': 'w.example.com', 'port': 51820,
        'private-key': 'a' * 43 + '=', 'public-key': 'b' * 43 + '=', 'ip': '10.0.0.2',
        'ipv6': 'fd00::2', 'allowed-ips': ['0.0.0.0/0'], 'reserved': [1, 2, 3], 'mtu': 1280,
        'persistent-keepalive': 25, 'udp': true,
      };
      final o = xrayOutboundFromMihomo(wg)!;
      final s = o['settings'] as Map;
      expect(s['address'], ['10.0.0.2/32', 'fd00::2/128']);
      expect((s['peers'] as List).single['endpoint'], 'w.example.com:51820');
      expect(s['reserved'], [1, 2, 3]);
      expect(xrayOutboundFromMihomo({...wg, 'amnezia-wg-option': {'jc': 4}}), isNull);
      expect(toYaml(o), isNotEmpty);
    });

    test('node_form keeps inline front proxy and dialer-proxy mutually exclusive', () {
      final withDialer = visibleNodeFormPaths({'type': 'vless', 'dialer-proxy': 'Relay'});
      expect(withDialer, contains('dialer-proxy'));
      expect(withDialer, isNot(contains('$nodeFrontKey.type')));

      final withInline = visibleNodeFormPaths({
        'type': 'vless',
        nodeFrontKey: {'type': 'http', 'server': '10.0.0.1', 'port': 8080},
      });
      expect(withInline, contains('$nodeFrontKey.type'));
      expect(withInline, contains('$nodeFrontKey.tls'));
      expect(withInline, isNot(contains('dialer-proxy')));

      final both = <String, Object?>{
        'type': 'vless',
        'dialer-proxy': 'Relay',
        nodeFrontKey: {'type': 'socks5', 'server': '10.0.0.1', 'port': 1080, 'tls': true},
      };
      pruneInconsistentNodeFields(both);
      expect(both.containsKey('dialer-proxy'), isFalse);
      expect((both[nodeFrontKey] as Map).containsKey('tls'), isFalse);
    });

    test('removing a front proxy in saveNodeSpec restores Xray support for user nodes', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-front-repo-');
      final db = AppDb(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final repo = ProfileRepo(db, dir);
      final base = <String, Object?>{
        'name': 'V',
        'type': 'vless',
        'server': 'a.example.com',
        'port': 443,
        'uuid': _uuid,
        'network': 'tcp',
        'udp': true,
      };
      final id = (await repo.addToLibrary([base], xray: [xrayOutboundFromMihomo(base)])).single;
      expect((await repo.node(id))!.xrayOutbound, isNotNull);

      // Adding an inline front proxy drops Xray outbound (mihomo only).
      await repo.saveNodeSpec(id, {
        ...base,
        nodeFrontKey: {'type': 'http', 'server': '10.0.0.1', 'port': 8080},
      });
      final withFront = (await repo.node(id))!;
      expect(withFront.xrayOutbound, isNull);
      expect(runsOnXray(withFront), isFalse);

      // Removing the front proxy restores Xray outbound cleanly.
      await repo.saveNodeSpec(id, Map<String, Object?>.from(base));
      final restored = (await repo.node(id))!;
      expect(restored.xrayOutbound, isNotNull);
      expect(jsonDecode(restored.xrayOutbound!), containsPair('protocol', 'vless'));
    });
  });
}
