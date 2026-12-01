import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _yamlA = '''
proxies:
  - name: NodeA
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: pass
  - name: NodeA2
    type: ss
    server: 1.1.1.2
    port: 443
    cipher: aes-128-gcm
    password: pass
proxy-groups:
  - name: PROXY
    type: select
    proxies: [NodeA, NodeA2]
rules:
  - MATCH,PROXY
''';

class _CoreStub extends CoreController {
  _CoreStub(this.ctlPort);
  final int ctlPort;
  final String instId = 'inst-f409';
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool running = false;
  String? depId;
  String? cfgHash;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  String? get instanceId => running ? instId : null;
  @override
  String? get activeDeploymentId => running ? depId : null;
  @override
  String? get activeConfigHash => running ? cfgHash : null;

  @override
  Future<bool> start(StartRequest req) async {
    running = true;
    depId = req.deploymentId;
    cfgHash = req.configHash ?? sha256.convert(utf8.encode(req.configYaml)).toString();
    if (!_ctrl.isClosed) {
      _ctrl.add(CoreStatus(
        CoreState.running,
        instanceId: instId,
        generation: 1,
        deploymentId: depId,
        configHash: cfgHash,
        initialized: true,
      ));
    }
    return true;
  }

  @override
  Future<void> stop() async => running = false;
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => running ? TcpEndpoint('127.0.0.1', ctlPort, '') : null;

  @override
  void dispose() {}

  void closeStub() {
    if (!_ctrl.isClosed) _ctrl.close();
  }
}

Future<HttpServer> _startMockController() async {
  final ctl = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  ctl.listen((req) async {
    req.response.headers.contentType = ContentType.json;
    if (req.uri.path == '/version') {
      req.response.write(jsonEncode({'version': 'mihomo-test'}));
    } else {
      req.response.write(jsonEncode({'proxies': {}}));
    }
    await req.response.close();
  });
  return ctl;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('F4-09 complete ImmutableDeploymentSnapshot v2', () {
    test('F4-09-A: startup restore uses snapshot ManagedSettings and selections, NEVER mutated SharedPreferences', () async {
      final ctl = await _startMockController();
      final mixed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dir = await Directory.systemTemp.createTemp('mimox-f409-a');
      final dbFile = File('${dir.path}${Platform.pathSeparator}mimox.sqlite');
      final core = _CoreStub(ctl.port);
      try {
        SharedPreferences.setMockInitialValues({
          'net.mixedPort': mixed.port,
          'run.mode': 'global',
          'net.ipv6': false,
          'net.sniffer': false,
          'tun.mtu': 1420,
        });
        final prefs = await SharedPreferences.getInstance();

        final s1 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        late int profileId;
        late String depId;
        try {
          profileId = (await s1.createLocalProfile('F409A', _yamlA))!;
          await s1.setActive(profileId);
          // Persist an explicit policy selection before deploying.
          final nodes = await s1.db.select(s1.db.nodes).get();
          final nodeA2 = nodes.firstWhere((n) => n.upstreamName == 'NodeA2');
          await s1.repo.saveSelection(profileId, 'PROXY', NodeRef(nodeA2.id));

          await s1.connect();
          expect(s1.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          depId = s1.activeDeployment!.deploymentId;
          expect(s1.activeDeployment!.snapshot?.snapshotVersion, ImmutableDeploymentSnapshot.currentVersion);
          expect(s1.activeDeployment!.snapshot?.managed.mode, 'global');
          expect(s1.activeDeployment!.snapshot?.managed.ipv6, isFalse);
          expect(s1.activeDeployment!.snapshot?.managed.tunMtu, 1420);
          expect(s1.activeDeployment!.snapshot?.selections['PROXY'], 'NodeA2');
        } finally {
          await s1.close();
          s1.dispose();
        }

        // Now mutate SharedPreferences BEFORE restarting!
        await prefs.setString('run.mode', 'direct');
        await prefs.setBool('net.ipv6', true);
        await prefs.setBool('net.sniffer', true);
        await prefs.setInt('tun.mtu', 9000);
        await prefs.setInt('net.mixedPort', 19999);

        final s2 = await AppState.openForTest(
          db: AppDb(NativeDatabase(dbFile)),
          core: core,
          prefs: prefs,
          dataDir: dir,
          tunSupportedOverride: false,
        );
        try {
          expect(s2.runtimeFacts.deploymentPhase, DeploymentPhase.active);
          expect(s2.activeDeployment, isNotNull);
          expect(s2.activeDeployment!.deploymentId, depId);
          // Restored ActiveDeployment MUST preserve deployed ManagedSettings A, NOT mutated prefs!
          expect(s2.activeDeployment!.managed.mode, 'global');
          expect(s2.activeDeployment!.managed.ipv6, isFalse);
          expect(s2.activeDeployment!.managed.sniffer, isFalse);
          expect(s2.activeDeployment!.managed.tunMtu, 1420);
          expect(s2.activeDeployment!.managed.mixedPort, mixed.port);
          expect(s2.activeDeployment!.selections['PROXY'], 'NodeA2');
        } finally {
          await s2.close();
          s2.dispose();
        }
      } finally {
        core.closeStub();
        await mixed.close();
        await ctl.close(force: true);
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });

    test('F4-09-B/C/D/E: tryParse rejects missing managed, corrupt bindingSlots, checksum tamper, and v1 snapshot', () {
      const validSnap = ImmutableDeploymentSnapshot(
        planId: 'plan-v2',
        profileId: 1,
        profileRevision: 3,
        catalogEpoch: 'epoch-1',
        canonicalConfig: {'mode': 'rule', 'proxies': [], 'proxy-groups': [], 'rules': []},
        bindingSlots: [
          {'slot': 'mixed-port', 'value': 7890},
        ],
        nameByNodeId: {10: 'NodeA'},
        xrayNodeIds: [10],
        managed: ManagedSettings(mixedPort: 7890, mode: 'global', ipv6: false, tunMtu: 1400),
        extraListeners: [
          {'name': 'tun-socks', 'type': 'socks', 'port': 12345},
        ],
        selections: {'PROXY': 'NodeA'},
        deployedConfigHash: 'hash-123',
      );

      final validJson = validSnap.toJson();
      final roundTrip = ImmutableDeploymentSnapshot.tryParse(validJson);
      expect(roundTrip, isNotNull);
      expect(roundTrip!.managed.mode, 'global');
      expect(roundTrip.managed.tunMtu, 1400);
      expect(roundTrip.extraListeners.length, 1);
      expect(roundTrip.selections['PROXY'], 'NodeA');

      // F4-09-B: Missing `managed` is rejected
      final noManaged = Map<String, Object?>.from(validJson)..remove('managed');
      expect(ImmutableDeploymentSnapshot.tryParse(noManaged), isNull);

      // F4-09-C: Invalid element in `bindingSlots` is rejected (NEVER silently filtered!)
      final badSlot = Map<String, Object?>.from(validJson)
        ..['bindingSlots'] = [
          {'slot': 'mixed-port'},
          'corrupt-string-element',
        ];
      expect(ImmutableDeploymentSnapshot.tryParse(badSlot), isNull);

      // Invalid element in `nameByNodeId`, `xrayNodeIds`, `extraListeners`, `selections` are ALL rejected
      final badNames = Map<String, Object?>.from(validJson)
        ..['nameByNodeId'] = {'not-an-int': 'NodeA'};
      expect(ImmutableDeploymentSnapshot.tryParse(badNames), isNull);

      final badXray = Map<String, Object?>.from(validJson)..['xrayNodeIds'] = [10, 'oops'];
      expect(ImmutableDeploymentSnapshot.tryParse(badXray), isNull);

      final badListener = Map<String, Object?>.from(validJson)..['extraListeners'] = ['not-a-map'];
      expect(ImmutableDeploymentSnapshot.tryParse(badListener), isNull);

      final badSelection = Map<String, Object?>.from(validJson)..['selections'] = {'PROXY': 123};
      expect(ImmutableDeploymentSnapshot.tryParse(badSelection), isNull);

      // F4-09-D: Checksum mismatch (tampered field without updating checksum) is rejected
      final tampered = Map<String, Object?>.from(validJson)..['profileRevision'] = 999;
      expect(ImmutableDeploymentSnapshot.tryParse(tampered), isNull);

      // Missing checksum is rejected
      final noChecksum = Map<String, Object?>.from(validJson)..remove('snapshotChecksum');
      expect(ImmutableDeploymentSnapshot.tryParse(noChecksum), isNull);

      // F4-09-E: Unmigrated v1 snapshot is rejected
      final v1 = Map<String, Object?>.from(validJson)..['snapshotVersion'] = 1;
      expect(ImmutableDeploymentSnapshot.tryParse(v1), isNull);
    });
  });
}
