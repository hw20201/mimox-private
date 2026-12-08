import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/clash_profile.dart' show tryLoadYamlMap;
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _profile = '''
proxies:
  - {name: Node-A, type: socks5, server: 127.0.0.1, port: 12001}
  - {name: Node-B, type: socks5, server: 127.0.0.1, port: 12002}
proxy-groups:
  - {name: Select, type: select, proxies: [Node-A, Node-B]}
  - {name: Other, type: select, proxies: [Node-B, Node-A]}
rules:
  - DOMAIN-SUFFIX,local.test,DIRECT
  - MATCH,Select
''';

class _Core extends CoreController {
  final events = StreamController<CoreStatus>.broadcast(sync: true);
  final reloads = <String>[];
  final selected = <String, String>{};
  bool running = true;
  bool rejectReload = false;
  bool rejectGlobalSelect = false;
  String? rejectedYaml;
  bool failStop = false;
  bool healthy = true;
  int? throwEndpointAt;
  int endpointCalls = 0;
  late int port;
  late String live;

  Map<String, Object?> get config => tryLoadYamlMap(live)!;
  List<Map> get configGroups => (config['proxy-groups'] as List).cast<Map>();

  void accept(String yaml) {
    live = yaml;
    selected.clear();
    final saved = config[selectKey] as Map? ?? const {};
    for (final group in configGroups) {
      final name = '${group['name']}';
      final members = (group['proxies'] as List).cast<String>();
      selected[name] = saved[name] as String? ?? members.first;
    }
    if (!selected.containsKey('GLOBAL')) selected['GLOBAL'] = saved['GLOBAL'] as String? ?? 'DIRECT';
  }

  @override
  Stream<CoreStatus> get status => events.stream;
  @override
  bool get isRunning => running;
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<bool> start(StartRequest request) async {
    accept(request.configYaml);
    running = true;
    events.add(const CoreStatus(CoreState.running));
    return true;
  }

  @override
  Future<String?> reload(String configYaml) async {
    reloads.add(configYaml);
    if (rejectReload || configYaml == rejectedYaml) return 'injected mode reload rejection';
    accept(configYaml);
    return null;
  }

  @override
  Future<ControllerEndpoint?> endpoint() async {
    if (++endpointCalls == throwEndpointAt) throw StateError('injected mode attach failure');
    return healthy ? TcpEndpoint('127.0.0.1', port, '') : null;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => {};
  @override
  Future<void> stop({String? traceId}) async {
    if (failStop) throw StateError('injected mode stop failure');
    running = false;
    events.add(CoreStatus.idle);
  }

  @override
  void dispose() => unawaited(events.close());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState state;
  late _Core core;
  late Directory dir;
  late HttpServer server;
  late int profileId;
  late String original;

  setUp(() async {
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'PUT' && request.uri.pathSegments.firstOrNull == 'proxies') {
        if (request.uri.pathSegments.last == 'GLOBAL' && core.rejectGlobalSelect) {
          request.response.statusCode = HttpStatus.badRequest;
          request.response.write(jsonEncode({'message': 'injected GLOBAL selection rejection'}));
          await request.response.close();
          return;
        }
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        core.selected[request.uri.pathSegments.last] = body['name'] as String;
      }
      request.response.write(
        jsonEncode(switch (request.uri.path) {
          '/version' => {'version': 'test'},
          '/proxies' => {
            'proxies': {
              for (final group in core.configGroups)
                '${group['name']}': {'type': 'Selector', 'all': group['proxies'], 'now': core.selected[group['name']]},
              if (!core.configGroups.any((g) => g['name'] == 'GLOBAL'))
                'GLOBAL': {
                  'type': 'Selector',
                  'all': ['DIRECT', 'REJECT', 'Node-A', 'Node-B', 'Select', 'Other'],
                  'now': core.selected['GLOBAL'],
                },
            },
          },
          '/connections' => {'uploadTotal': 0, 'downloadTotal': 0, 'connections': []},
          _ => <String, Object?>{},
        }),
      );
      await request.response.close();
    });
    dir = await Directory.systemTemp.createTemp('mimox-run-mode-');
    SharedPreferences.setMockInitialValues({'net.mixedPort': server.port});
    core = _Core()..port = server.port;
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    profileId = await state.repo.createLocalProfile('mode fixture', _profile);
    await state.repo.setActive(profileId);
    await state.refreshProfiles();
    final built = await state.applier.build(profileId, managed: state.settings.managed);
    state.gen = built.gen;
    core.accept(original = built.gen!.yaml!);
    state.status = const CoreStatus(CoreState.running);
    state.api = MihomoApi(TcpEndpoint('127.0.0.1', server.port, ''));
    state.setUiBackground(true);
    await state.refreshGroups();
    await Directory('${dir.path}/applied').create();
    await File('${dir.path}/applied/original.yaml').writeAsString(original);
    await state.db
        .into(state.db.appliedConfigs)
        .insert(
          AppliedConfigsCompanion.insert(
            profileId: profileId,
            createdAt: 1,
            contentHash: 'fixture',
            relPath: 'applied/original.yaml',
            status: 'last_good',
          ),
        );
  });

  tearDown(() async {
    state.dispose();
    await server.close(force: true);
    await Future<void>.delayed(Duration.zero);
    await dir.delete(recursive: true);
  });

  test('global binds the implicit GLOBAL selector to the home exit before accepting traffic', () async {
    await state.setRunMode('global');
    expect(state.lastError, isNull);
    expect(core.config['mode'], 'global');
    expect(core.selected['GLOBAL'], 'Select');
    await state.selectLeaf('Node-B');
    expect(core.selected['Select'], 'Node-B');
    expect(core.selected['GLOBAL'], 'Select');
    expect(state.primaryGroup?.now, 'Node-B');
    expect(state.settings.prefs.getString('run.mode'), 'global');
  });

  test('GLOBAL binding follows a configured home primary group', () async {
    await state.setPrimaryGroup('Other');
    await state.setRunMode('global');
    expect(core.selected['GLOBAL'], 'Other');
    expect(state.primaryGroup?.name, 'Other');
  });

  test('changing the home exit while global is running updates its implicit binding', () async {
    await state.setRunMode('global');
    await state.setPrimaryGroup('Other');
    expect(state.lastError, isNull);
    expect(core.selected['GLOBAL'], 'Other');
    await state.selectLeaf('Node-A');
    expect(core.selected['Other'], 'Node-A');
    expect(state.primaryGroup?.now, 'Node-A');
  });

  test('a rejected global exit change restores the stored primary group', () async {
    await state.setRunMode('global');
    core.rejectGlobalSelect = true;
    await state.setPrimaryGroup('Other');
    expect(state.lastError, contains('injected GLOBAL selection rejection'));
    expect(state.active!.primaryGroup, isNull);
    expect(state.primaryGroup?.name, 'Select');
    expect(core.selected['GLOBAL'], 'Select');
  });

  test('saved primary selection and GLOBAL binding survive a cold start', () async {
    final node = (await state.repo.nodesOf(profileId)).singleWhere((n) => n.upstreamName == 'Node-B');
    await state.repo.saveSelection(profileId, 'Select', NodeRef(node.id));
    await core.stop();
    final result = await state.applier.apply(
      profileId,
      managed: ManagedSettings(mode: 'global', mixedPort: server.port),
      startRequest: (yaml) => StartRequest(configYaml: yaml),
    );
    expect(result.ok, isTrue);
    expect(core.config['mode'], 'global');
    expect(core.selected['GLOBAL'], 'Select');
    expect(core.selected['Select'], 'Node-B');
  });

  test('a mode saved while disconnected is used on the next start', () async {
    await core.stop();
    state.status = CoreStatus.idle;
    state.api?.close();
    state.api = null;
    await state.setRunMode('global');
    expect(state.settings.runMode, 'global');
    expect(core.reloads, isEmpty);
    final result = await state.applier.apply(
      profileId,
      managed: state.settings.managed,
      startRequest: (yaml) => StartRequest(configYaml: yaml),
    );
    expect(result.ok, isTrue);
    expect(core.config['mode'], 'global');
    expect(core.selected['GLOBAL'], 'Select');
  });

  test('an explicit custom GLOBAL group keeps its own saved choice', () async {
    final custom = await state.repo.createLocalProfile(
      'custom GLOBAL',
      '''
$_profile
'''
          .replaceFirst('proxy-groups:', 'proxy-groups:\n  - {name: GLOBAL, type: select, proxies: [Node-B, Node-A]}'),
    );
    final node = (await state.repo.nodesOf(custom)).singleWhere((n) => n.upstreamName == 'Node-A');
    await state.repo.saveSelection(custom, 'GLOBAL', NodeRef(node.id));
    final built = await state.applier.build(custom, managed: const ManagedSettings(mode: 'global'));
    final picks = await state.applier.selectionsFor(custom, built.gen!);
    expect(picks['GLOBAL'], 'Node-A');
    final groups = built.gen!.config['proxy-groups'] as List;
    expect((groups.cast<Map>().singleWhere((g) => g['name'] == 'GLOBAL')['proxies']), ['Node-B', 'Node-A']);
  });

  test('a rejected mode switch preserves the old preference and runtime', () async {
    core.rejectReload = true;
    final previousGen = state.gen;
    await state.setRunMode('global');
    expect(state.lastError, contains('injected mode reload rejection'));
    expect(state.settings.runMode, 'rule');
    expect(state.settings.prefs.getString('run.mode') ?? 'rule', 'rule');
    expect(core.live, original);
    expect(state.gen, same(previousGen));
  });

  test('a pre-existing stale preference is restored from the deployed mode on failure', () async {
    await state.settings.setRunMode('direct');
    core.rejectReload = true;
    await state.setRunMode('global');
    expect(state.settings.runMode, 'rule');
    expect(core.live, original);
  });

  test('failed restoration and stop keep the candidate mode and disclose uncertainty', () async {
    core
      ..healthy = false
      ..rejectedYaml = original
      ..failStop = true;
    await state.setRunMode('global');
    expect(core.config['mode'], 'global');
    expect(state.settings.runMode, 'global');
    expect(state.api, isNull);
    expect(state.lastError, contains('控制端点不可用'));
    expect(state.lastError, contains('injected mode reload rejection'));
    expect(state.lastError, contains('injected mode stop failure'));
    expect(state.lastError, contains('当前连接状态无法确认'));
  });

  test('a failed health check restores the old mode and its deployed bytes', () async {
    core.healthy = false;
    await state.setRunMode('direct');
    expect(state.lastError, contains('控制端点不可用'));
    expect(core.reloads, hasLength(2));
    expect(core.live, original);
    expect(state.settings.runMode, 'rule');
    expect(state.gen!.yaml, original);
  });

  test('a post-commit attach failure restores mode, controller and previous config', () async {
    core.throwEndpointAt = 2;
    await state.setRunMode('global');
    expect(state.lastError, contains('injected mode attach failure'));
    expect(core.live, original);
    expect(state.settings.runMode, 'rule');
    expect(state.gen!.yaml, original);
    expect(state.api, isNotNull);
    expect(state.primaryGroup?.now, 'Node-A');
  });

  test('queued mode requests retain their own requested values', () async {
    await Future.wait([state.setRunMode('global'), state.setRunMode('direct')]);
    expect(core.reloads.map((yaml) => tryLoadYamlMap(yaml)!['mode']), ['global', 'direct']);
    expect(state.settings.runMode, 'direct');
    expect(core.config['mode'], 'direct');
  });

  test('an unsupported mode never changes preference or running config', () async {
    await state.setRunMode('unsupported');
    expect(state.lastError, isNotNull);
    expect(state.settings.runMode, 'rule');
    expect(core.reloads, isEmpty);
    expect(core.live, original);
  });

  test('direct mode removes named DNS proxy routes from the actual map candidate', () async {
    final sub = await state.repo.createSubscription(url: 'https://example.invalid/synthetic');
    await state.repo.applySubscriptionContent(sub, const FetchResult(body: _profile));
    final rule = await state.applier.build(sub, managed: const ManagedSettings(mode: 'rule'));
    final direct = await state.applier.build(sub, managed: const ManagedSettings(mode: 'direct'));
    final global = await state.applier.build(sub, managed: const ManagedSettings(mode: 'global'));
    expect(rule.ok && direct.ok && global.ok, isTrue);
    expect((tryLoadYamlMap(rule.gen!.yaml!)!['dns'] as Map)['nameserver'], everyElement(contains('#节点选择')));
    final dns = tryLoadYamlMap(direct.gen!.yaml!)!['dns'] as Map;
    expect(dns['nameserver'], everyElement(endsWith('#DIRECT')));
    final policy = dns['nameserver-policy'] as Map;
    expect(policy['geosite:google,category-ai-!cn,github,geolocation-!cn'], everyElement(endsWith('#DIRECT')));
    expect((tryLoadYamlMap(global.gen!.yaml!)!['dns'] as Map)['nameserver'], everyElement(contains('#节点选择')));
  });

  test('direct DNS keeps resolver addresses and transport options while removing proxy pins', () async {
    final custom = await state.repo.createLocalProfile('DNS fixture', '''
$_profile
dns:
  enable: true
  nameserver: ['https://1.1.1.1/dns-query#Select&h3=true&ecs=1.2.3.0/24']
  fallback: ['tls://8.8.8.8#GLOBAL']
  respect-rules: true
  nameserver-policy:
    'domain:example.test': 'https://dns.example/dns-query#Select&h3=false'
''');
    final built = await state.applier.build(custom, managed: const ManagedSettings(mode: 'direct'));
    final dns = tryLoadYamlMap(built.gen!.yaml!)!['dns'] as Map;
    expect(dns['nameserver'], ['https://1.1.1.1/dns-query#DIRECT&h3=true&ecs=1.2.3.0/24']);
    expect(dns['fallback'], ['tls://8.8.8.8#DIRECT']);
    expect((dns['nameserver-policy'] as Map)['domain:example.test'], 'https://dns.example/dns-query#DIRECT&h3=false');
  });

  test('direct DNS preserves interface pins, ordinary fragments and bootstrap resolvers', () async {
    final custom = await state.repo.createLocalProfile('DNS boundaries', '''
$_profile
dns:
  enable: true
  nameserver:
    - 'https://1.1.1.1/dns-query#wlan0&h3=true'
    - 'https://dns.example/dns-query#documentation'
    - 'https://8.8.8.8/dns-query#Node%2DA%26h3%3Dtrue%26ecs%3D1.2.3.0/24'
  default-nameserver: ['system', '223.5.5.5#eth0']
  proxy-server-nameserver: ['system', 'https://223.5.5.5/dns-query#DIRECT']
  fake-ip-filter: ['example.test#Select']
''');
    final built = await state.applier.build(custom, managed: const ManagedSettings(mode: 'direct'));
    final dns = tryLoadYamlMap(built.gen!.yaml!)!['dns'] as Map;
    expect(dns['nameserver'], [
      'https://1.1.1.1/dns-query#wlan0&h3=true',
      'https://dns.example/dns-query#documentation',
      'https://8.8.8.8/dns-query#DIRECT&h3=true&ecs=1.2.3.0/24',
    ]);
    expect(dns['default-nameserver'], ['system', '223.5.5.5#eth0']);
    expect(dns['proxy-server-nameserver'], ['system', 'https://223.5.5.5/dns-query#DIRECT']);
    expect(dns['fake-ip-filter'], ['example.test#Select']);
  });
}
