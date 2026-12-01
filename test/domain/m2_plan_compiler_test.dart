import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/borrow.dart';
import 'package:mimox/domain/engine_capabilities.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/overrides.dart';
import 'package:mimox/domain/plan_compiler.dart';
import 'package:mimox/domain/xray.dart';

void main() {
  group('M2 Semantic Plan Compiler (D2, D3, DATA-03..DATA-05)', () {
    test('D2 / DATA-03: identical semantic input yields identical planId across changing ports & credentials, preserving order and tie-breaking equal-priority overrides', () async {
      final nodes = [
        const GenNode(
          id: 1,
          displayName: 'HK-1',
          spec: {'type': 'ss', 'server': '1.1.1.1', 'port': 443, 'cipher': 'aes-128-gcm', 'password': 'p1'},
        ),
        const GenNode(
          id: 2,
          displayName: 'Xray-Node',
          spec: {'type': 'vless', 'server': '2.2.2.2', 'port': 443, 'uuid': '11111111-1111-1111-1111-111111111111'},
          xray: {
            'protocol': 'vless',
            'settings': {
              'vnext': [
                {'address': '2.2.2.2', 'port': 443, 'users': [{'id': '11111111-1111-1111-1111-111111111111'}]},
              ],
            },
          },
        ),
      ];
      final groups = const [
        GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(1), NodeRef(2)]),
      ];
      final rules = const ['DOMAIN,a.example,Proxy', 'DOMAIN,b.example,DIRECT', 'MATCH,Proxy'];

      // Two overrides with IDENTICAL priority=10: must be ordered deterministically by id regardless of input list order!
      final ovrA = const OverrideItem(
        id: 101,
        name: 'OvrA',
        kind: OverrideKind.merge,
        priority: 10,
        content: 'prepend-rules:\n  - DOMAIN,first.example,DIRECT\nexternal-controller: 0.0.0.0:9090\nsecret: evil',
      );
      final ovrB = const OverrideItem(
        id: 102,
        name: 'OvrB',
        kind: OverrideKind.merge,
        priority: 10,
        content: 'prepend-rules:\n  - DOMAIN,second.example,REJECT',
      );

      final input1 = FrozenCompileInput(
        profileId: 1,
        profileName: 'Test',
        catalogEpoch: 'e1',
        catalogRevision: 5,
        genInput: GenInput(
          nodes: nodes,
          groups: groups,
          rules: rules,
          managed: const ManagedSettings(mixedPort: 7897, lanUser: 'u1', lanPassword: 'p1'),
        ),
        overrides: [ovrB, ovrA], // intentionally reversed
      );

      final input2 = FrozenCompileInput(
        profileId: 1,
        profileName: 'Test',
        catalogEpoch: 'e1',
        catalogRevision: 5,
        genInput: GenInput(
          nodes: nodes,
          groups: groups,
          rules: rules,
          managed: const ManagedSettings(mixedPort: 17897, lanUser: 'u2', lanPassword: 'p2'),
        ),
        overrides: [ovrA, ovrB],
      );

      final plan1 = await compileSemanticPlan(
        input1,
        concreteXrayEndpoints: {2: const XrayEndpoint(21001, 'xrU1', 'xrP1')},
      );
      final plan2 = await compileSemanticPlan(
        input2,
        concreteXrayEndpoints: {2: const XrayEndpoint(29009, 'xrU2', 'xrP2')},
      );

      expect(plan1.ok, isTrue);
      expect(plan2.ok, isTrue);
      // Same planId despite different mixedPort, LAN creds, Xray loopback port/creds, and input override list order!
      expect(plan1.planId, plan2.planId);
      expect(compareSemanticPlans(plan1, plan2).equivalent, isTrue);

      // Managed keys injected by override must be stripped
      expect(plan1.canonicalConfig.containsKey('external-controller'), isFalse);
      expect(plan1.canonicalConfig.containsKey('secret'), isFalse);

      // Rule order must be deterministic: ovrA (id 101) runs before ovrB (id 102), so ovrB's prepend lands first
      final compiledRules = (plan1.canonicalConfig['rules'] as List).cast<String>();
      expect(compiledRules[0], 'DOMAIN,second.example,REJECT');
      expect(compiledRules[1], 'DOMAIN,first.example,DIRECT');
      expect(compiledRules.last, 'MATCH,Proxy');

      // Materialize with concrete bindings via typed slots
      final mat = materializePlan(
        plan1,
        RuntimeBindings(
          managed: const ManagedSettings(mixedPort: 8899),
          xrayEndpoints: {2: const XrayEndpoint(24567, 'liveUser', 'livePass')},
          selections: const {'Proxy': 'HK-1'},
        ),
      );
      expect(mat.ok, isTrue);
      expect(mat.config['mixed-port'], 8899);
      expect(mat.yaml, contains('24567'));
      expect(mat.yaml, contains('liveUser'));
      expect(mat.yaml, contains('x-mimox-select'));
    });

    test('DATA-03: mixed borrow four modes preserve DIRECT/REJECT targets and rule order', () async {
      final skel = LenderSkeleton(
        groups: const [
          GenGroup(name: 'Proxy', spec: {'type': 'select'}, members: [NodeRef(10)]),
          GenGroup(name: 'Domestic', spec: {'type': 'select'}, members: [BuiltinRef('DIRECT'), GroupRef('Proxy')]),
          GenGroup(name: 'AdBlock', spec: {'type': 'select'}, members: [BuiltinRef('REJECT')]),
          GenGroup(name: 'Custom', spec: {'type': 'select'}, members: [NodeRef(10)]),
        ],
        rules: const [
          'DOMAIN,ads.example,AdBlock',
          'DOMAIN,cn.example,Domestic',
          'DOMAIN,custom.example,Custom',
          'MATCH,Proxy',
        ],
        ruleProviders: const {},
        extra: const {},
      );
      final myNodes = const [
        GenNode(id: 50, displayName: 'MyNode', spec: {'type': 'ss', 'server': '3.3.3.3', 'port': 443, 'cipher': 'aes-128-gcm', 'password': 'p'}),
        GenNode(id: 51, displayName: 'MyNode', spec: {'type': 'ss', 'server': '4.4.4.4', 'port': 443, 'cipher': 'aes-128-gcm', 'password': 'p'}),
      ];
      final borrowed = borrow(skel, myNodes, const {
        'Proxy': BorrowEntry(BorrowMode.allNodes),
        'Domestic': BorrowEntry(BorrowMode.asIs),
        'AdBlock': BorrowEntry(BorrowMode.asIs),
        'Custom': BorrowEntry(BorrowMode.pick, nodeIds: [51]),
      });

      final plan = await compileSemanticPlan(
        FrozenCompileInput(
          profileId: 2,
          profileName: 'Library',
          catalogEpoch: 'e1',
          catalogRevision: 1,
          genInput: GenInput(
            nodes: myNodes,
            groups: borrowed.groups,
            rules: borrowed.rules,
          ),
        ),
      );
      expect(plan.ok, isTrue);
      // Duplicate display name 'MyNode' gets disambiguated deterministically
      expect(plan.gen.nameByNodeId[50], 'MyNode');
      expect(plan.gen.nameByNodeId[51], isNot('MyNode'));
      final outRules = (plan.canonicalConfig['rules'] as List).cast<String>();
      expect(outRules, [
        'DOMAIN,ads.example,AdBlock',
        'DOMAIN,cn.example,Domestic',
        'DOMAIN,custom.example,Custom',
        'MATCH,Proxy',
      ]);
      // Domestic (asIs) preserves DIRECT, AdBlock (asIs) preserves REJECT, Custom (pick) keeps only node 51
      final outGroups = {
        for (final g in (plan.canonicalConfig['proxy-groups'] as List))
          if (g is Map) '${g['name']}': (g['proxies'] as List).cast<String>(),
      };
      expect(outGroups['Domestic'], contains('DIRECT'));
      expect(outGroups['AdBlock'], ['REJECT']);
      expect(outGroups['Custom'], [plan.gen.nameByNodeId[51]]);
    });

    test('DATA-04: script reading mixed-port or time runs on compatBound path with preview diff notice', () async {
      final baseInput = GenInput(
        nodes: const [
          GenNode(id: 1, displayName: 'A', spec: {'type': 'ss', 'server': '1.1.1.1', 'port': 443, 'cipher': 'aes-128-gcm', 'password': 'p'}),
        ],
        groups: const [
          GenGroup(name: 'G', spec: {'type': 'select'}, members: [NodeRef(1)]),
        ],
        rules: const ['MATCH,G'],
      );

      final portReadingScript = const OverrideItem(
        id: 1,
        name: 'ReadPort',
        kind: OverrideKind.script,
        content: 'function main(config) { config["x-port-copy"] = config["mixed-port"]; return config; }',
      );
      final timeVaryingScript = const OverrideItem(
        id: 2,
        name: 'TimeScript',
        kind: OverrideKind.script,
        content: 'function main(config) { config["x-ts"] = Date.now(); return config; }',
      );

      final plan1 = await compileSemanticPlan(
        FrozenCompileInput(
          profileId: 1,
          profileName: 'P',
          catalogEpoch: 'e1',
          catalogRevision: 1,
          genInput: baseInput,
          overrides: [portReadingScript],
        ),
        scriptRunner: (js, cfg, name) async => ScriptOutcome(config: {...cfg, 'x-port-copy': 7897}),
      );
      expect(plan1.scriptMode, ScriptCompatMode.compatBound);
      expect(plan1.previewMayDifferReason, isNotNull);

      final plan2 = await compileSemanticPlan(
        FrozenCompileInput(
          profileId: 1,
          profileName: 'P',
          catalogEpoch: 'e1',
          catalogRevision: 1,
          genInput: baseInput,
          overrides: [timeVaryingScript],
        ),
        scriptRunner: (js, cfg, name) async => ScriptOutcome(config: {...cfg, 'x-ts': 123456}),
      );
      expect(plan2.scriptMode, ScriptCompatMode.compatBound);
      expect(plan2.diagnostics.any((d) => d.code == 'SCRIPT_COMPAT_BOUND'), isTrue);
    });

    test('D3 / DATA-05: manual engine locks are never silently overridden, missing plugin & port collisions are diagnosed, wgbridge stays opt-in', () async {
      // 1. Manual lock to mihomo on Xray-only node -> error, never silently switched to xray
      final r1 = resolveNodeEngine(
        nodeId: 1,
        nodeName: 'XHTTP-Only',
        requestedEngine: enginePrefMihomo,
        hasMihomoSpec: false,
        hasXrayOutbound: true,
        nodeType: 'vless',
        availability: const BackendAvailability(xrayPluginAvailable: true),
      );
      expect(r1.ok, isFalse);
      expect(r1.manualLock, isTrue);
      expect(r1.errorCode, 'MANUAL_ENGINE_UNSUPPORTED');

      // 2. Manual lock to xray when plugin binary is missing -> PLUGIN_MISSING
      final r2 = resolveNodeEngine(
        nodeId: 2,
        nodeName: 'VLESS-1',
        requestedEngine: enginePrefXray,
        hasMihomoSpec: true,
        hasXrayOutbound: true,
        nodeType: 'vless',
        availability: const BackendAvailability(xrayPluginAvailable: false),
      );
      expect(r2.ok, isFalse);
      expect(r2.errorCode, 'PLUGIN_MISSING');

      // 3. Experimental wgbridge disabled by default -> never silently promoted
      final r3 = resolveNodeEngine(
        nodeId: 3,
        nodeName: 'WG-1',
        requestedEngine: 'wgbridge',
        hasMihomoSpec: true,
        hasXrayOutbound: false,
        nodeType: 'wireguard',
        availability: const BackendAvailability(wgBridgeEnabled: false),
      );
      expect(r3.ok, isFalse);
      expect(r3.errorCode, 'EXPERIMENTAL_DISABLED');
      expect(EngineRegistry.wgbridge.experimental, isTrue);
      expect(EngineRegistry.wgbridge.canRoute, isFalse);

      // 4. Local port collision during materialization -> PORT_COLLISION diagnostic
      final plan = await compileSemanticPlan(
        FrozenCompileInput(
          profileId: 1,
          profileName: 'P',
          catalogEpoch: 'e1',
          catalogRevision: 1,
          genInput: const GenInput(
            nodes: [
              GenNode(
                id: 9,
                displayName: 'XR',
                spec: {'type': 'vless', 'server': '2.2.2.2', 'port': 443, 'uuid': '11111111-1111-1111-1111-111111111111'},
                xray: {
                  'protocol': 'vless',
                  'settings': {
                    'vnext': [
                      {'address': '2.2.2.2', 'port': 443, 'users': [{'id': '11111111-1111-1111-1111-111111111111'}]},
                    ],
                  },
                },
              ),
            ],
            groups: [GenGroup(name: 'G', spec: {'type': 'select'}, members: [NodeRef(9)])],
            rules: ['MATCH,G'],
          ),
        ),
      );
      expect(plan.ok, isTrue);

      final collided = materializePlan(
        plan,
        const RuntimeBindings(
          managed: ManagedSettings(mixedPort: 7897),
          xrayEndpoints: {9: XrayEndpoint(7897, 'u', 'p')}, // collides with mixedPort!
        ),
      );
      expect(collided.ok, isFalse);
      expect(collided.diagnostics.any((d) => d.code == 'PORT_COLLISION' && d.resource == '127.0.0.1:7897'), isTrue);
    });
  });
}
