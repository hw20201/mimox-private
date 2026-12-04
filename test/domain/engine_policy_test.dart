// M2-ENG-01 round 10: the engine decision as a pure domain function of the
// node's capability (no database row).
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/domain/engine_issue_presenter.dart';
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

  // Round 11 (P2-01): OnMihomo only when mihomo can run the node.
  test('no backend can run it: refused for every choice, never OnMihomo', () {
    for (final engine in [engineAuto, engineAutoXray, 'mihomo', 'xray']) {
      for (final plugin in [true, false]) {
        final r = decideEngine(NodeCapability(id: 7, engine: engine), xrayPlugin: plugin);
        expect(r, isA<EngineBlocked>(), reason: '$engine, plugin $plugin');
        final issue = (r as EngineBlocked).issue;
        expect(issue.code, EngineIssueCode.noRunnableBackend);
        expect(issue.nodeId, 7);
        expect(issue.usable, isEmpty);
        expect(issue.explain('N'), contains('N'));
      }
    }
  });

  test('locked to a backend that cannot run it: refused, never moved to the other', () {
    final xrayOnly = NodeCapability(id: 7, engine: 'mihomo', xray: xrayOutboundFromMihomo(tcp));
    final r = decideEngine(xrayOnly) as EngineBlocked;
    expect(r.issue.code, EngineIssueCode.engineUnsupported);
    expect(r.issue.backend, Backend.mihomo);
    final mihomoOnly = decideEngine(cap(tcp, 'xray', xray: false)) as EngineBlocked;
    expect(mihomoOnly.issue.code, EngineIssueCode.engineUnsupported);
    expect(mihomoOnly.issue.backend, Backend.xray);
  });

  test('auto, Xray-only: runs on Xray with its outbound, refused without it', () {
    final x = xrayOutboundFromMihomo(tcp)!;
    for (final engine in [engineAuto, engineAutoXray]) {
      final on = decideEngine(NodeCapability(id: 7, engine: engine, xray: x));
      expect((on as OnXray).outbound, same(x));
      final without = decideEngine(NodeCapability(id: 7, engine: engine));
      expect((without as EngineBlocked).issue.code, EngineIssueCode.noRunnableBackend);
    }
  });

  // Round 12 (P3): no runnable backend names no backend, whatever the lock.
  test('the diagnosis of a node no backend can run names no backend', () {
    for (final engine in [engineAuto, engineAutoXray, 'mihomo', 'xray']) {
      final text = (decideEngine(NodeCapability(id: 7, engine: engine)) as EngineBlocked).issue.explain('N');
      expect(text.split('\n'), [
        '节点「N」既没有 mihomo 配置也没有 Xray 出站，没有后端能运行它',
        '后端：无　阶段：检查节点',
        '建议：删除这个节点后重新导入',
      ], reason: engine);
    }
    // Every other issue still names its backend.
    final locked = (decideEngine(cap(tcp, 'xray', xray: false)) as EngineBlocked).issue.explain('N');
    expect(locked, contains('后端：Xray　阶段：检查节点'));
  });

  test('M2-1: canRetryOnXray agrees with single-pass capability and engine policy across cases', () {
    final x = xrayOutboundFromMihomo(tcp)!;
    final cases = <NodeCapability>[
      cap(tcp, engineAuto),
      cap(xhttp, engineAuto),
      cap(tcp, engineAutoXray),
      cap(tcp, 'mihomo'),
      cap(tcp, 'xray'),
      cap(tcp, engineAuto, xray: false),
      cap(tcp, engineAuto, patch: {'dialer-proxy': 'Front'}),
      NodeCapability(id: 7, engine: engineAuto, xray: x), // Xray-only
      NodeCapability(id: 7, engine: engineAuto), // no runnable backend
    ];
    for (final c in cases) {
      for (final plugin in [true, false]) {
        final expected =
            plugin && c.engine == engineAuto && xrayForEdits(c) != null && decideEngine(c, xrayPlugin: plugin) is! OnXray;
        expect(canRetryOnXray(c, xrayPlugin: plugin), expected, reason: 'engine=${c.engine}, plugin=$plugin');
      }
    }
  });
}
