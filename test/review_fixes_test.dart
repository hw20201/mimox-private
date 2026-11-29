import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/borrow.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/node_builder.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/subscription_headers.dart';
import 'package:mimox/domain/xray.dart';
import 'package:mimox/domain/yaml_writer.dart';
import 'dart:io';

void main() {
  test('managedLayer strips tunnels and case-variant managed keys (SPEC §3.9 ⑥)', () {
    final res = generateConfig(
      GenInput(
        baseExtra: {
          'tunnels': ['tcp,0.0.0.0:12345,127.0.0.1:3389,DIRECT'],
          'External-Controller': '0.0.0.0:9090',
          'SECRET': 'leaked',
        },
        nodes: const [
          GenNode(id: 1, displayName: 'A', spec: {'type': 'ss', 'server': '1.2.3.4', 'port': 443, 'cipher': 'aes-128-gcm', 'password': 'p'}),
        ],
        groups: const [
          GenGroup(name: 'G', spec: {'type': 'select'}, members: [NodeRef(1)]),
        ],
        rules: const ['MATCH,G'],
      ),
    );
    expect(res.ok, isTrue);
    final parsed = tryLoadYamlMap(res.yaml!)!;
    expect(parsed.containsKey('tunnels'), isFalse);
    expect(parsed.containsKey('External-Controller'), isFalse);
    expect(parsed.containsKey('SECRET'), isFalse);
  });

  test('finalizeConfig catches post-override group cycles and unreachable rules', () {
    final res = GenResult();
    finalizeConfig(
      res,
      {
        'proxies': [
          {'name': 'A', 'type': 'ss', 'server': '1.2.3.4', 'port': 443, 'cipher': 'aes-128-gcm', 'password': 'p'},
        ],
        'proxy-groups': [
          {'name': 'G1', 'type': 'select', 'proxies': ['G2']},
          {'name': 'G2', 'type': 'select', 'proxies': ['G1']},
        ],
        'rules': ['MATCH,G1', 'DOMAIN,example.com,DIRECT'],
      },
      const ManagedSettings(),
    );
    expect(res.ok, isFalse);
    expect(res.errors.any((e) => e.message.contains('循环')), isTrue);
    expect(res.warnings.any((w) => w.message.contains('MATCH')), isTrue);
  });

  test('toYaml quotes strings ending with colon such as compressed IPv6 addresses', () {
    final y = toYaml({'server': '2001:db8::', 'password': 'abc:'});
    final parsed = tryLoadYamlMap(y);
    expect(parsed, isNotNull);
    expect(parsed!['server'], '2001:db8::');
    expect(parsed['password'], 'abc:');
  });

  test('exportShareLink handles numeric YAML fields without TypeError', () {
    final vless = exportShareLink({
      'name': 'Numeric',
      'type': 'vless',
      'server': 'example.com',
      'port': 443,
      'uuid': '11111111-1111-1111-1111-111111111111',
      'tls': true,
      'servername': 'example.com',
      'reality-opts': {'public-key': 'abc', 'short-id': 12345678},
    });
    expect(vless.link, contains('sid=12345678'));

    final hy2 = exportShareLink({
      'name': 'Hy2',
      'type': 'hysteria2',
      'server': 'example.com',
      'port': 443,
      'password': 9999,
      'obfs': 'salamander',
      'obfs-password': 1234,
      'ports': 20000,
    });
    expect(hy2.link, contains('mport=20000'));
    expect(hy2.link, contains('obfs-password=1234'));

    final socks = exportShareLink({
      'name': 'Socks',
      'type': 'socks5',
      'server': 'example.com',
      'port': 1080,
      'username': 123,
      'password': 456,
    });
    expect(socks.link, startsWith('socks5://123:456@'));
  });

  test('malformed hy2 port range throws FormatException instead of null-check crash', () {
    expect(() => parseShareLink('hy2://pass@example.com:-#bad'), throwsFormatException);
  });

  test('borrow replaces rule target token without corrupting trailing no-resolve', () {
    final skel = LenderSkeleton(
      groups: const [
        GenGroup(name: 'Main', spec: {'type': 'select'}, members: [NodeRef(1)]),
      ],
      rules: const [
        'IP-CIDR,1.2.3.4/32,no,no-resolve',
        'MATCH,Main',
      ],
      ruleProviders: const {},
      extra: const {},
    );
    final out = borrow(
      skel,
      const [GenNode(id: 99, displayName: 'Mine', spec: {})],
      const {},
    );
    expect(out.rules.first, 'IP-CIDR,1.2.3.4/32,Main,no-resolve');
  });

  test('redact masks legacy ss, embedded vmess, wireguard keys, and plugin password', () {
    expect(redact('error: vmess://eyJhZGQiOiIxLjIuMy40In0='), 'error: vmess://***');
    expect(redact('ss://YWVzLTEyOC1nY206c2VjcmV0QDEuMi4zLjQ6NDQz#node'), 'ss://***#node');
    expect(redact('wireguard://priv@1.2.3.4:51820?presharedkey=abc123&mtu=1280'),
        'wireguard://***@1.2.3.4:51820?presharedkey=***&mtu=1280');
    expect(redact('ss://u@1.2.3.4:443/?plugin=shadow-tls;host=a.com;password=topsecret;version=3'),
        'ss://***@1.2.3.4:443/?plugin=shadow-tls;host=a.com;password=***;version=3');
  });

  test('parseUserInfo ignores non-finite numbers and xraySummary parses IPv6 WireGuard endpoint', () {
    final info = parseUserInfo('upload=10; total=Infinity; expire=NaN');
    expect(info?.upload, 10);
    expect(info?.total, isNull);
    expect(info?.expire, isNull);

    final summary = xraySummary({
      'protocol': 'wireguard',
      'settings': {
        'peers': [
          {'endpoint': '[2001:db8::1]:51820', 'publicKey': 'k'},
        ],
      },
    });
    expect(summary['server'], '2001:db8::1');
    expect(summary['port'], 51820);
  });

  test('NodeDraft.problem checks SHA-256 fingerprint length', () {
    final d = NodeDraft()
      ..proto = NodeProto.hysteria2
      ..server = 'example.com'
      ..port = 443
      ..password = 'pw'
      ..pinSha256 = 'abcd';
    expect(d.problem, isNotNull);
  });

  test('transferNode preserves library_picks, soloNode, and borrow_group_map', () async {
    final db = AppDb(NativeDatabase.memory());
    final dir = await Directory.systemTemp.createTemp('mimox-transfer-');
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    final repo = ProfileRepo(db, dir);
    final lib = await repo.libraryId();
    final sub = await repo.createSubscription(url: 'https://example.com/sub', name: 'Sub');
    final n1 = await db.into(db.nodes).insert(NodesCompanion.insert(
          ownerProfile: sub,
          source: 'subscription',
          type: 'ss',
          upstreamName: 'old',
          fpFull: 'f1',
          fpCore: 'c1',
          mihomoSpec: Value(jsonEncode({'name': 'old', 'type': 'ss', 'server': '1.1.1.1', 'port': 443, 'cipher': 'aes-128-gcm', 'password': 'p'})),
        ));
    final n2 = await db.into(db.nodes).insert(NodesCompanion.insert(
          ownerProfile: sub,
          source: 'subscription',
          type: 'ss',
          upstreamName: 'new',
          fpFull: 'f2',
          fpCore: 'c2',
          mihomoSpec: Value(jsonEncode({'name': 'new', 'type': 'ss', 'server': '2.2.2.2', 'port': 443, 'cipher': 'aes-128-gcm', 'password': 'p'})),
        ));
    await repo.addLibraryPick(n1);
    await repo.setSolo(lib, n1);
    await db.into(db.borrowGroupMap).insert(BorrowGroupMapCompanion.insert(
          profileId: lib,
          sourceProfileId: sub,
          groupName: 'G',
          mode: 'pick',
          memberIdsJson: Value(jsonEncode([n1])),
        ));

    await repo.transferNode(n1, n2);
    expect(await repo.libraryPickIds(), [n2]);
    final libRow = await (db.select(db.profiles)..where((p) => p.id.equals(lib))).getSingle();
    expect(libRow.soloNode, n2);
    final bmap = await (db.select(db.borrowGroupMap)..where((b) => b.profileId.equals(lib))).getSingle();
    expect(jsonDecode(bmap.memberIdsJson!), [n2]);
  });
}
