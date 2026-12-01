import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/engine_capabilities.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/plan_compiler.dart';
import 'package:mimox/domain/xray.dart';

Map<String, Object?> _vlessXrayOutbound({
  String address = '10.1.1.1',
  int port = 443,
  String uuid = '11111111-1111-1111-1111-111111111111',
  String protocol = 'vless',
  String network = 'tcp',
  String sni = 'example.com',
}) =>
    {
      'protocol': protocol,
      'settings': {
        'vnext': [
          {
            'address': address,
            'port': port,
            'users': [
              {'id': uuid, 'encryption': 'none'},
            ],
          },
        ],
      },
      'streamSettings': {
        'network': network,
        'security': 'tls',
        'tlsSettings': {'serverName': sni},
      },
    };

FrozenCompileInput _compileInput(List<GenNode> nodes) => FrozenCompileInput(
      profileId: 1,
      profileName: 'XrayProfile',
      catalogEpoch: 'epoch-1',
      catalogRevision: 1,
      availability: const BackendAvailability(xrayPluginAvailable: true),
      genInput: GenInput(
        nodes: nodes,
        groups: [
          GenGroup(
            name: 'PROXY',
            spec: const {'type': 'select'},
            members: [for (final n in nodes) NodeRef(n.id)],
          ),
        ],
        rules: const ['MATCH,PROXY'],
      ),
    );

void main() {
  group('AUD-08 Xray Plugin semantics in SemanticPlan planId and diffing', () {
    test('server address, UUID, protocol, transport, and TLS changes MUST change planId and show diff', () async {
      final base = await compileSemanticPlan(_compileInput([
        GenNode(id: 1, spec: const {'name': 'X1'}, displayName: 'X1', xray: _vlessXrayOutbound()),
      ]));
      final diffServer = await compileSemanticPlan(_compileInput([
        GenNode(id: 1, spec: const {'name': 'X1'}, displayName: 'X1', xray: _vlessXrayOutbound(address: '10.2.2.2')),
      ]));
      final diffUuid = await compileSemanticPlan(_compileInput([
        GenNode(
          id: 1,
          spec: const {'name': 'X1'},
          displayName: 'X1',
          xray: _vlessXrayOutbound(uuid: '22222222-2222-2222-2222-222222222222'),
        ),
      ]));
      final diffProtocol = await compileSemanticPlan(_compileInput([
        GenNode(id: 1, spec: const {'name': 'X1'}, displayName: 'X1', xray: _vlessXrayOutbound(protocol: 'vmess')),
      ]));
      final diffTransport = await compileSemanticPlan(_compileInput([
        GenNode(id: 1, spec: const {'name': 'X1'}, displayName: 'X1', xray: _vlessXrayOutbound(network: 'ws')),
      ]));
      final diffTls = await compileSemanticPlan(_compileInput([
        GenNode(id: 1, spec: const {'name': 'X1'}, displayName: 'X1', xray: _vlessXrayOutbound(sni: 'other.example')),
      ]));

      expect(base.canonicalXrayPlugin, isNotNull);
      for (final other in [diffServer, diffUuid, diffProtocol, diffTransport, diffTls]) {
        expect(other.planId, isNot(base.planId));
        final diff = compareSemanticPlans(base, other);
        expect(diff.equivalent, isFalse);
        expect(diff.differences.any((d) => d.startsWith('xrayPlugin')), isTrue);
      }
    });

    test('ephemeral port and random credential changes MUST NOT change planId', () async {
      final input = _compileInput([
        GenNode(id: 1, spec: const {'name': 'X1'}, displayName: 'X1', xray: _vlessXrayOutbound()),
      ]);
      final planA = await compileSemanticPlan(
        input,
        concreteXrayEndpoints: {1: const XrayEndpoint(31001, 'u_aaa', 'p_aaa')},
      );
      final planB = await compileSemanticPlan(
        input,
        concreteXrayEndpoints: {1: const XrayEndpoint(49999, 'u_zzz', 'p_zzz')},
      );

      expect(planA.planId, planB.planId);
      expect(compareSemanticPlans(planA, planB).equivalent, isTrue);
    });

    test('reordering multiple Xray nodes changes planId and reports semantic diff', () async {
      final n1 = GenNode(id: 1, spec: const {'name': 'X1'}, displayName: 'X1', xray: _vlessXrayOutbound(address: '10.1.1.1'));
      final n2 = GenNode(id: 2, spec: const {'name': 'X2'}, displayName: 'X2', xray: _vlessXrayOutbound(address: '10.2.2.2'));

      final order12 = await compileSemanticPlan(_compileInput([n1, n2]));
      final order21 = await compileSemanticPlan(_compileInput([n2, n1]));

      expect(order12.planId, isNot(order21.planId));
      expect(compareSemanticPlans(order12, order21).equivalent, isFalse);
    });
  });
}
