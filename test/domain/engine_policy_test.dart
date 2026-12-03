// M2-ENG-01 round 10: the engine decision as a pure domain function of the
// node's capability (no database row).
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/domain/engine_policy.dart';
import 'package:mimox/domain/xray.dart';

void main() {
  final tcp = {
    'name': 'V',
    'type': 'vless',
    'server': 'v.example',
    'port': 443,
    'uuid': 'b831381d-6324-4d53-ad4f-8cda48b30811',
    'tls': true,
    'servername': 'v.example',
  };
  final xhttp = {
    ...tcp,
    'network': 'xhttp',
    'xhttp-opts': {'path': '/x'},
  };
  NodeCapability cap(Map<String, Object?>? spec, String engine, {Map<String, Object?>? patch, bool xray = true}) =>
      NodeCapability(
        id: 7,
        engine: engine,
        mihomoSpec: spec,
        userPatch: patch,
        xray: xray && spec != null ? xrayOutboundFromMihomo(spec) : null,
      );

  test('the auto engines choose; manual choices run there or are refused', () {
    expect(decideEngine(cap(tcp, engineAuto)), isA<OnMihomo>());
    expect(decideEngine(cap(xhttp, engineAuto)), isA<OnXray>(), reason: 'XHTTP prefers Xray');
    expect(decideEngine(cap(tcp, engineAutoXray)), isA<OnXray>());
    expect(decideEngine(cap(xhttp, 'mihomo')), isA<OnMihomo>(), reason: 'locked: never moved');
    expect(decideEngine(cap(tcp, 'xray')), isA<OnXray>());
    final refused = decideEngine(cap(tcp, 'xray', xray: false)) as EngineBlocked;
    expect(refused.issue.code, EngineIssueCode.engineUnsupported);
    expect(refused.issue.nodeId, 7);
  });

  test('plugin missing: auto falls back to mihomo; Xray only or locked to Xray is refused, never DIRECT', () {
    expect(decideEngine(cap(xhttp, engineAuto), xrayPlugin: false), isA<OnMihomo>());
    for (final c in [cap(tcp, 'xray'), NodeCapability(id: 7, engine: engineAuto, xray: xrayOutboundFromMihomo(tcp))]) {
      final r = decideEngine(c, xrayPlugin: false) as EngineBlocked;
      expect(r.issue.code, EngineIssueCode.pluginMissing);
      expect(r.issue.stage, EngineStage.preflight);
    }
  });

  test('a dialer-proxy or an edit Xray cannot carry keeps the node off Xray, never on the old outbound', () {
    final chained = cap(tcp, 'xray', patch: {'dialer-proxy': 'Front'});
    expect(xrayForEdits(chained), isNull);
    expect((decideEngine(chained) as EngineBlocked).issue.field, 'dialer-proxy');
    // A stored outbound next to a mihomo map that is already chained.
    for (final patch in [
      null,
      <String, Object?>{'name': 'V2'},
    ]) {
      final c = NodeCapability(
        id: 7,
        engine: engineAuto,
        mihomoSpec: {...tcp, 'dialer-proxy': 'Front'},
        userPatch: patch,
        xray: xrayOutboundFromMihomo(tcp),
      );
      expect(xrayForEdits(c), isNull, reason: 'patch $patch');
      expect(decideEngine(c), isA<OnMihomo>());
    }
    final moved = cap(tcp, engineAuto, patch: {'port': 8443});
    expect((xrayForEdits(moved)!['settings'] as Map).toString(), contains('8443'), reason: 'rebuilt from the edit');
  });

  test('AmneziaWG never runs on Xray', () {
    final wg = {
      'name': 'W',
      'type': 'wireguard',
      'server': '1.2.3.4',
      'port': 51820,
      'ip': '10.0.0.2/32',
      'private-key': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
      'public-key': 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=',
    };
    final awg = cap(
      wg,
      'xray',
      patch: {
        'amnezia-wg-option': {'jc': 4},
      },
    );
    final r = decideEngine(awg) as EngineBlocked;
    expect(r.issue.code, EngineIssueCode.engineUnsupported);
    expect(r.issue.field, 'amnezia-wg-option');
    expect(
      decideEngine(
        cap(
          wg,
          engineAuto,
          patch: {
            'amnezia-wg-option': {'jc': 4},
          },
        ),
      ),
      isA<OnMihomo>(),
    );
  });
}
