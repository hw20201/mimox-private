import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/m3_test.dart' show TestCore;

const _subscription = '''
proxies:
  - name: Reality-A
    type: vless
    server: 192.0.2.10
    port: 443
    uuid: 00000000-0000-4000-8000-000000000001
    tls: true
    servername: example.com
    flow: xtls-rprx-vision
    client-fingerprint: chrome
    reality-opts: {public-key: AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA, short-id: abcdef01}
    future-option: {nested: [one, two]}
  - name: Hysteria-B
    type: hysteria2
    server: 192.0.2.20
    port: 443
    ports: 20000-30000
    password: synthetic-password
    sni: example.com
    skip-cert-verify: true
    obfs: salamander
    obfs-password: synthetic-obfs
    udp: true
proxy-groups:
  - {name: Airport, type: select, proxies: [Reality-A, Hysteria-B]}
rules:
  - MATCH,Airport
''';

class _SelectionApi extends MihomoApi {
  _SelectionApi(List<ProxyGroup> groups)
    : current = [...groups],
      super(const TcpEndpoint('127.0.0.1', 0, ''));

  List<ProxyGroup> current;
  final selected = <(String, String)>[];
  int reads = 0;

  @override
  Future<(List<ProxyGroup>, Map<String, int>)> proxies() async {
    reads++;
    return (current, const <String, int>{});
  }

  @override
  Future<void> select(String group, String member) async {
    final target = current.singleWhere((g) => g.name == group);
    expect(target.members, contains(member));
    selected.add((group, member));
    current = [
      for (final g in current)
        g.name == group
            ? ProxyGroup(
                g.name,
                g.type,
                member,
                g.members,
                fixed: g.isAuto ? member : g.fixed,
              )
            : g,
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState state;
  late Directory dir;
  late int subscriptionId;
  late List<Node> nodes;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mimox-library-entry-');
    SharedPreferences.setMockInitialValues({});
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: TestCore(),
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
    subscriptionId = await state.repo.createSubscription(
      url: 'https://example.invalid/sub',
    );
    await state.repo.applySubscriptionContent(
      subscriptionId,
      const FetchResult(body: _subscription),
    );
    nodes = await state.repo.nodesOf(subscriptionId);
    await state.repo.setActive(subscriptionId);
    await state.refreshProfiles();
    await state.loadOfflineGroups();
  });

  tearDown(() async {
    state.dispose();
    await Future<void>.delayed(Duration.zero);
    await dir.delete(recursive: true);
  });

  test('subscription picks remain selectable through the library product entry', () async {
    final source = state.gen!;
    final original = (tryLoadYamlMap(source.yaml!)!['proxies'] as List)
        .cast<Map>();
    for (final node in nodes) {
      await state.addLibraryPick(node.id);
    }
    final library = state.libraryId!;
    await state.setActive(library);
    await state.loadOfflineGroups();
    expect(state.lastError, isNull);
    expect(state.active!.id, library);
    expect(
      state.nodeByName.values.map((node) => node.id).toSet(),
      nodes.map((node) => node.id).toSet(),
    );
    final generated = (tryLoadYamlMap(state.gen!.yaml!)!['proxies'] as List)
        .cast<Map>();
    expect(
      generated,
      original,
      reason:
          'VLESS Reality and Hysteria2 options must survive the product entry',
    );
    expect(await state.repo.selections(library), isEmpty);
    expect(
      state.primaryGroup!.now,
      state.gen!.nameByNodeId[nodes.first.id],
      reason: 'The first explicit pick starts as the unsaved default',
    );
    for (final node in nodes) {
      final leaf = state.gen!.nameByNodeId[node.id]!;
      await state.selectLeaf(leaf);
      expect(state.primaryGroup!.now, leaf);
      expect(
        (await state.repo.selections(library))[state.primaryGroup!.name],
        NodeRef(node.id),
      );
      final out = await state.applier.build(
        library,
        managed: state.settings.managed,
      );
      final yaml = withSelections(
        out.gen!.yaml!,
        await state.applier.selectionsFor(library, out.gen!),
      );
      expect(
        (tryLoadYamlMap(yaml)!['x-mimox-select']
            as Map)[state.primaryGroup!.name],
        leaf,
      );
    }
    expect(
      nodes.map((node) => node.ownerProfile),
      everyElement(subscriptionId),
    );
  });

  test('online library selections reach the controller using the generated Chinese group name', () async {
    for (final node in nodes) {
      await state.addLibraryPick(node.id);
    }
    final library = state.libraryId!;
    await state.setActive(library);
    await state.loadOfflineGroups();
    final yaml = tryLoadYamlMap(state.gen!.yaml!)!;
    final definitions = (yaml['proxy-groups'] as List).cast<Map>();
    final selected = <String, String>{
      for (final group in definitions)
        group['name'] as String: (group['proxies'] as List).first as String,
    };
    final requests = <(String, String)>[];
    final controllerCalls = <(String, String)>[];
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      controllerCalls.add((
        request.method,
        '/${request.uri.pathSegments.join('/')}',
      ));
      request.response.headers.contentType = ContentType.json;
      final segments = request.uri.pathSegments;
      if (request.method == 'PUT' &&
          segments.length == 2 &&
          segments.first == 'proxies') {
        final group = definitions
            .where((g) => g['name'] == segments.last)
            .firstOrNull;
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        final member = body['name'] as String;
        if (group == null || !(group['proxies'] as List).contains(member)) {
          request.response.statusCode = HttpStatus.notFound;
          request.response.write(
            jsonEncode({'message': 'unknown group or member'}),
          );
        } else {
          selected[segments.last] = member;
          requests.add((segments.last, member));
          request.response.statusCode = HttpStatus.noContent;
        }
      } else if (request.method == 'GET' && request.uri.path == '/proxies') {
        request.response.write(
          jsonEncode({
            'proxies': {
              for (final group in definitions)
                group['name'] as String: {
                  'type': switch (group['type']) {
                    'url-test' => 'URLTest',
                    'fallback' => 'Fallback',
                    _ => 'Selector',
                  },
                  'all': group['proxies'],
                  'now': selected[group['name']],
                },
            },
          }),
        );
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    state.setUiBackground(true);
    state.api = MihomoApi(
      TcpEndpoint('127.0.0.1', server.port, 'synthetic-controller-secret'),
    );
    await state.refreshGroups();
    final primary = state.primaryGroup!.name;
    expect(primary.runes.any((rune) => rune > 127), isTrue);
    expect(await state.repo.selections(library), isEmpty);
    expect(state.primaryGroup!.now, state.gen!.nameByNodeId[nodes.first.id]);
    for (final node in nodes) {
      final leaf = state.gen!.nameByNodeId[node.id]!;
      final callsBefore = controllerCalls.length;
      final alreadyCurrent = state.primaryGroup!.now == leaf;
      await state.selectLeaf(leaf);
      expect(state.lastError, isNull);
      expect(selected[primary], leaf);
      expect(state.primaryGroup!.now, leaf);
      expect((await state.repo.selections(library))[primary], NodeRef(node.id));
      expect(
        controllerCalls.skip(callsBefore),
        alreadyCurrent
            ? isEmpty
            : equals([('PUT', '/proxies/$primary'), ('GET', '/proxies')]),
        reason: 'Remembering a current leaf needs no controller reload',
      );
    }
    final callsBeforeRepeat = controllerCalls.length;
    await state.selectLeaf(state.gen!.nameByNodeId[nodes.last.id]!);
    expect(controllerCalls.length, callsBeforeRepeat);
    expect(
      requests,
      contains((primary, state.gen!.nameByNodeId[nodes.last.id]!)),
    );
  });

  for (final auto in [false, true]) {
    test(
      auto
          ? 'the current auto leaf is pinned before its parent selects the group'
          : 'nested leaf selections persist inner nodes and switch inside out',
      () async {
        final type = auto ? 'url-test' : 'select';
        final innerMembers = auto
            ? 'Reality-A, Hysteria-B'
            : 'Hysteria-B, Reality-A';
        final profile = await state.repo.createLocalProfile(
          'nested selection',
          _subscription.replaceFirst(
            '- {name: Airport, type: select, proxies: [Reality-A, Hysteria-B]}',
            '- {name: Airport, type: select, proxies: [Hysteria-B, Inner]}\n'
                '  - {name: Inner, type: $type, proxies: [$innerMembers], '
                'url: https://example.invalid/generate_204, interval: 300}',
          ),
        );
        await state.setActive(profile);
        await state.loadOfflineGroups();
        final node = (await state.repo.nodesOf(profile)).singleWhere(
          (n) => n.upstreamName == 'Reality-A',
        );
        final leaf = state.gen!.nameByNodeId[node.id]!;
        final controller = _SelectionApi(state.groups);
        state.api = controller;
        state.setUiBackground(true);
        expect(state.primaryGroup!.now, 'Hysteria-B');
        expect(
          state.groups.singleWhere((g) => g.name == 'Inner').now,
          auto ? leaf : 'Hysteria-B',
        );

        await state.selectLeaf(leaf);

        expect(state.lastError, isNull);
        expect(controller.selected, [('Inner', leaf), ('Airport', 'Inner')]);
        expect(controller.reads, 2);
        expect(state.chainOf('Airport'), ['Inner', leaf]);
        final saved = await state.repo.selections(profile);
        expect(saved['Inner'], NodeRef(node.id));
        expect(saved['Airport'], const GroupRef('Inner'));
        final row = (await state.db.select(state.db.selections).get()).singleWhere(
          (r) => r.profileId == profile && r.groupName == 'Inner',
        );
        expect(row.fixed, auto);
        if (!auto) {
          controller.selected.clear();
          await state.selectLeaf(leaf);
          expect(controller.selected, isEmpty);
          expect(controller.reads, 2);
        }
      },
    );
  }

  test('adding a subscription pick preserves the active subscription and chosen leaf', () async {
    final picked = nodes.last;
    final leaf = state.gen!.nameByNodeId[picked.id]!;
    await state.selectLeaf(leaf);
    final group = state.primaryGroup!.name;
    await state.addLibraryPick(picked.id);
    await state.loadOfflineGroups();
    expect(state.lastError, isNull);
    expect(state.active!.id, subscriptionId);
    expect(state.primaryGroup!.now, leaf);
    expect(
      (await state.repo.selections(subscriptionId))[group],
      NodeRef(picked.id),
    );
    expect(await state.repo.libraryPickIds(), [picked.id]);
    expect((await state.repo.node(picked.id))!.ownerProfile, subscriptionId);
  });
}
