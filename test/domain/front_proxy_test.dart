import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/auto_engine.dart';
import 'package:mimox/app/runtime_facts.dart' show Deployment;
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/engine_policy.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/openvpn.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/xray.dart';
import 'package:mimox/domain/yaml_writer.dart';
import 'package:mimox/ui/node_form.dart';

import '../data/m3_test.dart' show TestCore, hasCore;

const _uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';
const _testCaPem = '-----BEGIN CERTIFICATE-----\nAQIDBA==\n-----END CERTIFICATE-----';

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
  group('chained proxy (链式代理 dialer-proxy)', () {
    test('solo node transitively pulls its dialer-proxy encrypted front node into the config', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-chain-solo-');
      final db = AppDb(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final repo = ProfileRepo(db, dir);
      final frontSpec = <String, Object?>{
        'name': 'HK-VLESS',
        'type': 'vless',
        'server': 'hk.example.com',
        'port': 443,
        'uuid': _uuid,
        'network': 'tcp',
        'tls': true,
        'servername': 'hk.example.com',
        'udp': true,
      };
      final landingSpec = <String, Object?>{
        'name': 'Surfshark-WG',
        'type': 'wireguard',
        'server': 'mo-mfm.prod.surfshark.com',
        'port': 51820,
        'private-key': 'oDSaMOgOrTmOv+bGxy5dddTEDyuv7YbpgLDhF6S773I=',
        'public-key': 'GNKdkNOL4AoN6tbmVVEpBxOeaYe3cW3rwgjlNzCwgyQ=',
        'ip': '10.14.0.2',
        'allowed-ips': ['0.0.0.0/0'],
        'dns': ['162.252.172.57'],
        'remote-dns-resolve': true,
        'dialer-proxy': 'HK-VLESS',
        'udp': true,
      };
      final ids = await repo.addToLibrary([frontSpec, landingSpec], pick: false);
      final libId = (await repo.node(ids[1]))!.ownerProfile;
      await repo.setSolo(libId, ids[1]);

      // availableDialerTargets lists HK-VLESS as a chain candidate for Surfshark-WG.
      final targets = await repo.availableDialerTargets(excludeNodeId: ids[1]);
      expect(targets.nodes, contains('HK-VLESS'));
      expect(targets.nodes, isNot(contains('Surfshark-WG')));

      // Building config for solo Surfshark-WG automatically includes HK-VLESS in proxies!
      final input = await repo.buildGenInput(libId);
      final r = generateConfig(input);
      expect(r.errors, isEmpty, reason: '${r.errors}');
      final proxies = (r.config['proxies'] as List).cast<Map>();
      expect(proxies.map((p) => p['name']), containsAll(['Surfshark-WG', 'HK-VLESS']));
      final wg = proxies.firstWhere((p) => p['name'] == 'Surfshark-WG');
      expect(wg['dialer-proxy'], 'HK-VLESS');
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

    test('the node builder sets dialer-proxy and keeps the node on mihomo only', () {
      final d = NodeDraft()
        ..proto = NodeProto.vless
        ..server = 'v.example.com'
        ..uuid = _uuid
        ..sec = NodeSec.tls
        ..sni = 'v.example.com'
        ..dialerProxy = 'HK-VLESS';
      d.normalize();
      expect(d.problem, isNull);
      expect(d.mihomoOk, isTrue);
      expect(d.xrayOk, isFalse);
      expect(d.toXray(), isNull);
      expect(d.toMihomo()!['dialer-proxy'], 'HK-VLESS');

      // Only mihomo chains: a node mihomo cannot run clears dialerProxy cleanly.
      final x = NodeDraft()
        ..proto = NodeProto.vmess
        ..net = NodeNet.xhttp
        ..dialerProxy = 'HK-VLESS';
      x.normalize();
      expect(x.dialerProxy, '');
      expect(x.xrayOk, isTrue);
    });
  });

  group('Shadowsocks HTTP/TLS obfuscation (obfs-local & v2rayNG TCP HTTP)', () {
    test('parses obfs-local share link with fast-open=true', () {
      final user = base64Url.encode(utf8.encode('aes-128-gcm:secret')).replaceAll('=', '');
      final link = 'ss://$user@217.142.191.116:55072/?plugin=${Uri.encodeComponent('obfs-local;obfs=http;obfs-host=apple.com;fast-open=true')}#SS-Obfs';
      final p = parseShareLink(link);
      expect(p['plugin'], 'obfs');
      expect(p['plugin-opts'], {'mode': 'http', 'host': 'apple.com'});
      expect(p['tfo'], isTrue);
    });

    test('NodeDraft builds obfs-local (mihomo) and v2rayNG TCP HTTP (Xray) with zero dead ends', () async {
      final obfs = NodeDraft()
        ..proto = NodeProto.shadowsocks
        ..server = '217.142.191.116'
        ..port = 55072
        ..ssCipher = 'aes-128-gcm'
        ..password = 'secret'
        ..ssObfsMode = 'obfs-http'
        ..ssObfsHost = 'apple.com'
        ..ssTfo = true;
      obfs.normalize();
      expect(obfs.problem, isNull);
      expect(obfs.mihomoOk, isTrue);
      expect(obfs.xrayOk, isFalse);
      final m = obfs.toMihomo()!;
      expect(m['plugin'], 'obfs');
      expect(m['plugin-opts'], {'mode': 'http', 'host': 'apple.com'});
      expect(m['tfo'], isTrue);
      final r = _gen([GenNode(id: 1, spec: m, displayName: 'SS-Obfs')]);
      expect(r.ok, isTrue);
      if (hasCore) expect(await TestCore().validate(r.yaml!), isNull);

      final v2http = NodeDraft()
        ..proto = NodeProto.shadowsocks
        ..server = 'example.com'
        ..port = 11758
        ..ssCipher = 'aes-256-gcm'
        ..password = '9sjzpg7kvo3j0rs9'
        ..ssObfsMode = 'xray-http'
        ..ssObfsHost = 'apple.com'
        ..ssObfsPath = '/';
      v2http.normalize();
      expect(v2http.problem, isNull);
      expect(v2http.mihomoOk, isFalse);
      expect(v2http.xrayOk, isTrue);
      final xo = v2http.toXray()!;
      expect(xo['protocol'], 'shadowsocks');
      expect(jsonEncode(xo), contains('apple.com'));
      expect(jsonEncode(xo), contains('"type":"http"'));
    });

    test('node_form exposes SS obfs plugin fields and prunes stale plugin-opts', () {
      final ssObfs = visibleNodeFormPaths({'type': 'ss', 'plugin': 'obfs'});
      expect(ssObfs, containsAll(['plugin', 'plugin-opts.mode', 'plugin-opts.host', 'dialer-proxy']));
      expect(ssObfs, isNot(contains('plugin-opts.path')));

      final m = <String, Object?>{
        'type': 'ss',
        'plugin': 'obfs',
        'plugin-opts': {'host': 'apple.com', 'path': '/ws', 'tls': true},
      };
      pruneInconsistentNodeFields(m);
      expect((m['plugin-opts'] as Map)['mode'], 'http');
      expect((m['plugin-opts'] as Map).containsKey('path'), isFalse);
      expect((m['plugin-opts'] as Map).containsKey('tls'), isFalse);

      m['plugin'] = '';
      pruneInconsistentNodeFields(m);
      expect(m.containsKey('plugin'), isFalse);
      expect(m.containsKey('plugin-opts'), isFalse);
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

    test('OpenVPN control keys, remote-dns-resolve default, and missing auth preflight error', () {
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

      // Bare auth-user-pass leaves DNS to server push unless dhcp-option DNS is set,
      // and generator gives a clear error until credentials are filled.
      const bareAuthOvpn = '''
client
dev tun
proto udp
remote vpn.example.com 1194
auth-user-pass
<ca>
$_testCaPem
</ca>
''';
      final parsed = parseOvpn(bareAuthOvpn);
      expect(parsed.containsKey('remote-dns-resolve'), isFalse);
      expect(parsed.containsKey('dns'), isFalse);
      final genMissing = _gen([GenNode(id: 1, spec: parsed, displayName: 'Surfshark-OVPN')]);
      expect(genMissing.ok, isFalse);
      expect(genMissing.errors.map((e) => e.message).join(), contains('缺少用户名或客户端证书'));
    });

    test('chained proxy remark rename, UDP front filtering, and multi-hop > 5', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-chain-ext-');
      final db = AppDb(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final repo = ProfileRepo(db, dir);
      // 7-node chain + a plain HTTP node
      final specs = <Map<String, Object?>>[
        {'name': 'PlainHTTP', 'type': 'http', 'server': '10.0.0.1', 'port': 8080},
        {'name': 'Hop0', 'type': 'ss', 'server': 's0.example.com', 'port': 8388, 'cipher': 'aes-128-gcm', 'password': 'p', 'udp': true},
        for (var i = 1; i <= 6; i++)
          {'name': 'Hop$i', 'type': 'ss', 'server': 's$i.example.com', 'port': 8388, 'cipher': 'aes-128-gcm', 'password': 'p', 'dialer-proxy': 'Hop${i - 1}', 'udp': true},
      ];
      final ids = await repo.addToLibrary(specs, pick: false);
      final libId = (await repo.node(ids.last))!.ownerProfile;

      // requireUdp excludes plain HTTP fronts.
      final udpTargets = await repo.availableDialerTargets(excludeNodeId: ids.last, requireUdp: true);
      expect(udpTargets.nodes, isNot(contains('PlainHTTP')));
      expect(udpTargets.nodes, contains('Hop0'));

      // Renaming Hop0 keeps Hop1's dialer-proxy intact!
      await repo.setRemark(ids[1], 'Hop0-Renamed');
      final hop1 = (await repo.node(ids[2]))!;
      expect(repo.effectiveSpec(hop1)['dialer-proxy'], 'Hop0-Renamed');

      // Solo Hop6 resolves all 6 hops transitively (> 5)!
      await repo.setSolo(libId, ids.last);
      final input = await repo.buildGenInput(libId);
      final r = generateConfig(input);
      expect(r.ok, isTrue, reason: '${r.errors}');
      final names = (r.config['proxies'] as List).cast<Map>().map((p) => p['name']).toSet();
      expect(names, containsAll(['Hop0-Renamed', 'Hop1', 'Hop2', 'Hop3', 'Hop4', 'Hop5', 'Hop6']));
    });

    test('dual-core edits keep VMess fingerprint, Hysteria2 hop-interval, and VLESS REALITY spiderX; UDP=false applies to Xray', () {
      const pin = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
      const pbk = 'Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw';

      // VMess with pinned cert fingerprint keeps Xray outbound after server edit.
      final vmess = <String, Object?>{
        'name': 'vm', 'type': 'vmess', 'server': 'a.example.com', 'port': 443,
        'uuid': _uuid, 'alterId': 0, 'cipher': 'auto', 'network': 'tcp', 'tls': true,
        'servername': 'a.example.com', 'fingerprint': pin, 'udp': true,
      };
      final vmXray = xrayOutboundFromMihomo(vmess);
      expect(vmXray, isNotNull);
      expect(jsonEncode(vmXray), contains(pin));

      // Hysteria2 with hop-interval keeps Xray outbound directly.
      final hy2 = <String, Object?>{
        'name': 'h', 'type': 'hysteria2', 'server': 'h.example.com', 'port': 443,
        'password': 'pw', 'ports': '20000-30000', 'hop-interval': '30',
      };
      final hyXray = xrayOutboundFromMihomo(hy2);
      expect(hyXray, isNotNull);
      expect(jsonEncode(hyXray), contains('"interval":"30"'));

      // VLESS REALITY SNI edit preserves spiderX from stored Xray outbound.
      final vlessBefore = <String, Object?>{
        'name': 'vl', 'type': 'vless', 'server': 'a.example.com', 'port': 443,
        'uuid': _uuid, 'network': 'tcp', 'tls': true, 'servername': 'a.example.com',
        'client-fingerprint': 'chrome', 'reality-opts': {'public-key': pbk, 'short-id': 'ab'},
      };
      final storedVless = xrayOutboundFromLink(
        'vless://$_uuid@a.example.com:443?encryption=none&type=tcp&security=reality&sni=a.example.com&fp=chrome&pbk=$pbk&sid=ab&spx=%2Fsecret',
      );
      final rebuiltVless = xrayAfterEdit(
        vlessBefore,
        {...vlessBefore, 'servername': 'b.example.com'},
        storedVless,
      )!;
      expect(((rebuiltVless['streamSettings'] as Map)['realitySettings'] as Map)['spiderX'], '/secret');
      expect(((rebuiltVless['streamSettings'] as Map)['realitySettings'] as Map)['serverName'], 'b.example.com');

      // UDP=false is honored on both mihomo socks proxy and Xray socks inbound.
      final genUdpOff = _gen([
        GenNode(
          id: 1,
          displayName: 'VL-NoUdp',
          spec: {...vlessBefore, 'udp': false},
          xray: storedVless,
        ),
      ]);
      expect(genUdpOff.ok, isTrue);
      final proxy = (genUdpOff.config['proxies'] as List).cast<Map>().single;
      expect(proxy['udp'], isFalse);
      final inbound = ((genUdpOff.xrayPlugin!['inbounds'] as List).single as Map)['settings'] as Map;
      expect(inbound['udp'], isFalse);
    });

    test('auto_engine skips nodes edited off Xray and keeps DB consistent when rollback reapply fails', () async {
      final vless = <String, Object?>{
        'name': 'V1', 'type': 'vless', 'server': 'a.example.com', 'port': 443,
        'uuid': _uuid, 'network': 'tcp', 'udp': true,
      };
      final stored = xrayOutboundFromMihomo(vless)!;
      final editedOffXray = Node(
        id: 1,
        ownerProfile: 1,
        source: 'subscription',
        type: 'vless',
        upstreamName: 'V1',
        mihomoSpec: jsonEncode(vless),
        xrayOutbound: jsonEncode(stored),
        userPatch: jsonEncode({'dialer-proxy': 'Front'}),
        fpFull: 'f',
        fpCore: 'c',
        caps: 3,
        engine: engineAuto,
        stale: false,
        needsReview: false,
        hidden: false,
        favorite: false,
        sortOrder: 0,
      );
      expect(canRunOnXray(editedOffXray), isFalse);
      expect(xrayRetryCandidates(['V1'], {'V1': editedOffXray}, {}), isEmpty);

      // Rollback reapply failure restores DB engine to match the live Xray core.
      final cleanNode = editedOffXray.copyWith(userPatch: const Value(null));
      final engines = <int, String>{1: engineAuto};
      var calls = 0;
      // The trial deployment, which runs V1 on Xray, serves once applied.
      final trial = Deployment(rowId: 1, profileId: 1, contentHash: '', yaml: '', xrayNodeIds: {1});
      await tryOnXray(
        {'V1': cleanNode},
        setEngine: (id, e) async => engines[id] = e,
        serving: () => calls == 0 ? null : trial,
        reapply: () async => (++calls) == 1 ? null : 'refused', // 1st apply succeeds, rollback fails
        delay: (_) async => -1,
      );
      expect(engines[1], engineAutoXray);
    });

    test('an edit Xray cannot carry drops the Xray outbound and removing it restores Xray', () async {
      final before = {'name': 'v', 'type': 'vless', 'server': 'a.example.com', 'port': 443, 'uuid': _uuid, 'network': 'tcp', 'udp': true};
      final stored = xrayOutboundFromMihomo(before)!;
      expect(xrayAfterEdit(before, {...before, 'name': 'w', 'udp': false}, stored), same(stored));
      final moved = xrayAfterEdit(before, {...before, 'server': 'b.example.com'}, stored)!;
      expect(jsonEncode(moved), contains('b.example.com'));
      expect(xrayAfterEdit(before, {...before, 'dialer-proxy': 'B'}, stored), isNull);
      expect(xrayAfterEdit(before, {...before, 'tls': true, 'skip-cert-verify': true}, stored), isNull);

      final dir = await Directory.systemTemp.createTemp('mimox-chain-repo-');
      final db = AppDb(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final repo = ProfileRepo(db, dir);
      final id = (await repo.addToLibrary([before], xray: [stored])).single;
      expect((await repo.node(id))!.xrayOutbound, isNotNull);

      await repo.saveNodeSpec(id, {...before, 'dialer-proxy': 'HK-VLESS'});
      final chained = (await repo.node(id))!;
      expect(chained.xrayOutbound, isNull);
      expect(runsOnXray(chained), isFalse);

      await repo.saveNodeSpec(id, Map<String, Object?>.from(before));
      final restored = (await repo.node(id))!;
      expect(restored.xrayOutbound, isNotNull);
      expect(jsonDecode(restored.xrayOutbound!), containsPair('protocol', 'vless'));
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
  });
}
