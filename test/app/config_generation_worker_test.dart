import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart' show AppDb;
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/l10n/l10n.dart';

class _InputRepo extends ProfileRepo {
  _InputRepo(super.db, super.dataDir);

  late GenInput input;
  int reads = 0;
  bool? nativeOnly;

  @override
  Future<GenInput> buildGenInput(
    int profileId, {
    ManagedSettings managed = const ManagedSettings(),
    bool nativeOnly = false,
  }) async {
    reads++;
    this.nativeOnly = nativeOnly;
    return input;
  }
}

class _Core extends CoreController {
  int embeddedChecks = 0;

  @override
  Future<bool> isEmbedded() async {
    embeddedChecks++;
    return false;
  }

  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => false;
  @override
  Future<ControllerEndpoint?> endpoint() async =>
      throw StateError('Generation must not attach to a core');
  @override
  Future<bool> start(StartRequest request) async =>
      throw StateError('Generation must not start a core');
  @override
  Future<void> stop({String? traceId}) async =>
      throw StateError('Generation must not stop a core');
  @override
  Future<String?> reload(String configYaml) async =>
      throw StateError('Generation must not reload a core');
  @override
  Future<String?> validate(String configYaml) async =>
      throw StateError('Generation must not validate through a core');
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async =>
      throw StateError('Generation must not call a core');
}

GenNode _node(int id, String name, {bool xray = false}) => GenNode(
  id: id,
  displayName: name,
  spec: {
    'name': name,
    'type': 'socks5',
    'server': '192.0.2.1',
    'port': 1080,
    'future-option': {
      'nested': [
        true,
        null,
        '中文 🛰',
        {'value': 'false'},
      ],
    },
  },
  xray: xray
      ? {
          'protocol': 'socks',
          'settings': {
            'servers': [
              {'address': '192.0.2.2', 'port': 1080},
            ],
          },
        }
      : null,
);

GenInput _fixture({bool invalid = false, bool xray = false}) => GenInput(
  baseExtra: const {
    'x-future': {
      'unknown': [false, 42, null, 'true'],
    },
    'dns': {
      'enable': true,
      'nameserver': ['https://dns.example.invalid/dns-query#Exit'],
      'future-option': {'preserve': true},
    },
  },
  nodes: [
    _node(1, 'Same'),
    _node(2, 'Same'),
    _node(3, 'Exit', xray: xray),
  ],
  groups: [
    GenGroup(
      name: 'Exit',
      spec: const {
        'type': 'select',
        'future-option': {'nested': true},
      },
      members: [
        const NodeRef(2),
        const NodeRef(1),
        const NodeRef(2),
        const BuiltinRef('DIRECT'),
        const GroupRef('Nested'),
        if (invalid) ...const [
          NodeRef(999),
          NodeRef(999),
          GroupRef('Missing'),
          GroupRef('Missing'),
        ],
      ],
    ),
    const GenGroup(
      name: 'Nested',
      spec: {'type': 'select'},
      members: [NodeRef(3)],
    ),
  ],
  additions: const [
    GroupAddition(id: 1, groupName: 'Exit', member: NodeRef(3), head: true),
    GroupAddition(id: 2, groupName: 'Exit', member: NodeRef(3), head: true),
    GroupAddition(id: 3, groupName: 'Removed', member: NodeRef(1)),
  ],
  prependRules: const ['DOMAIN,first.example,DIRECT'],
  rules: [
    'DOMAIN-SUFFIX,example.invalid,Exit',
    if (invalid) 'DOMAIN,invalid.example,Missing',
    'MATCH,Exit',
    'DOMAIN,unreachable.example,DIRECT',
  ],
  appendRules: const ['DOMAIN,last.example,REJECT'],
  proxyProviders: const {
    'remote': {
      'type': 'http',
      'url': 'https://example.invalid/nodes',
      'future-option': ['keep'],
    },
  },
  ruleProviders: const {
    'rules': {
      'type': 'http',
      'behavior': 'domain',
      'url': 'https://example.invalid/rules',
      'path': './rules.yaml',
    },
  },
  managed: const ManagedSettings(mixedPort: 17890, ipv6: false),
  notes: const [GenIssue('fixture', 'already assembled')],
);

Map<String, Object?> _snapshot(GenResult result) => {
  'ok': result.ok,
  'yaml': result.yaml,
  'config': result.config,
  'nameByNodeId': result.nameByNodeId,
  'nodeIdByName': result.nodeIdByName,
  'matchTarget': result.matchTarget,
  'xrayPlugin': result.xrayPlugin,
  'xrayNodeIds': result.xrayNodeIds,
  'orphanedAdditionIds': result.orphanedAdditionIds,
  'warnings': [
    for (final w in result.warnings) [w.layer, w.message],
  ],
  'errors': [
    for (final e in result.errors) [e.layer, e.message],
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppDb db;
  late _InputRepo repo;
  late _Core core;
  late ConfigApplier applier;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mimox-generation-worker-');
    db = AppDb(NativeDatabase.memory());
    repo = _InputRepo(db, dir);
    core = _Core();
    applier = ConfigApplier(repo, core, dir);
  });

  tearDown(() async {
    L10n.english = false;
    await db.close();
    await dir.delete(recursive: true);
  });

  for (final english in [false, true]) {
    for (final invalid in [false, true]) {
      test(
        'worker matches synchronous output (english=$english, invalid=$invalid)',
        () async {
          L10n.english = english;
          final input = repo.input = _fixture(invalid: invalid, xray: true);
          final expected = generateConfig(input);

          final actual = await applier.build(
            1,
            managed: input.managed,
            overrides: const [],
          );

          expect(_snapshot(actual.gen!), _snapshot(expected));
          expect(actual.ok, !invalid);
          expect(actual.warnings, [for (final w in expected.warnings) '$w']);
          expect(repo.reads, 1);
          expect(repo.nativeOnly, isFalse);
          expect(core.embeddedChecks, 2);
          expect(actual.gen!.config['x-future'], input.baseExtra['x-future']);
          expect(actual.gen!.nameByNodeId, {
            1: 'Same',
            2: 'Same ②',
            3: 'Exit ②',
          });
          final group =
              (actual.gen!.config['proxy-groups'] as List).first as Map;
          expect(group['proxies'], [
            'Exit ②',
            'Same ②',
            'Same',
            'DIRECT',
            'Nested',
          ]);
          if (invalid) {
            expect(
              actual.error,
              expected.errors.map((e) => e.message).join('\n'),
            );
            expect(actual.gen!.errors, hasLength(3));
            expect(
              actual.gen!.warnings.where((w) => w.message.contains('#999')),
              hasLength(2),
              reason: 'Duplicate invalid refs still emit each original warning',
            );
            expect(actual.layer, english ? 'Static check' : '静态检查');
            expect(actual.error, contains(english ? 'does not exist' : '不存在'));
          }
        },
      );
    }
  }

  test(
    'allocated Xray endpoints cross the worker without reallocation',
    () async {
      final input = repo.input = _fixture(xray: true);
      final endpoints = await applier.xrayPorts.forNodes([3]);
      final expected = generateConfig(input, xrayEndpoints: endpoints);

      final actual = await applier.build(
        1,
        managed: input.managed,
        overrides: const [],
        persistOrphans: true,
      );

      expect(_snapshot(actual.gen!), _snapshot(expected));
      final retained = await applier.xrayPorts.forNodes([3]);
      expect(retained[3], same(endpoints[3]));
      expect(actual.gen!.xrayNodeIds, {3});
    },
  );

  test('large subscription generation yields to the main event loop', () async {
    const count = 4000;
    repo.input = GenInput(
      nodes: [for (var i = 1; i <= count; i++) _node(i, 'Node $i')],
      groups: [
        GenGroup(
          name: 'Exit',
          spec: const {'type': 'select'},
          members: [for (var i = 1; i <= count; i++) NodeRef(i)],
        ),
      ],
      rules: [
        for (var i = 0; i < 6000; i++) 'DOMAIN,rule-$i.example.invalid,Exit',
        'MATCH,Exit',
      ],
    );
    final event = Completer<String>();
    final timer = Timer(Duration.zero, () => event.complete('event'));
    addTearDown(timer.cancel);
    final build = applier.build(1, overrides: const []);
    final first = await Future.any([build.then((_) => 'build'), event.future]);
    final result = await build;

    expect(first, 'event', reason: 'Generation must not occupy the UI isolate');
    expect(result.ok, isTrue, reason: '${result.gen?.errors}');
    expect(result.gen!.nameByNodeId, hasLength(count));
    expect(result.gen!.config['rules'], hasLength(6001));
    expect(result.gen!.yaml, contains('Node 4000'));
  });
}
