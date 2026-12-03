// M1/M2 final audit, item 4: the release receipt of
// `mimox-core sysproxy restore|repair` is read once, at the protocol
// boundary (SysProxyRelease.parse). Output with no receipt, or one without
// a known outcome, proves nothing: the app keeps its hold and reports the
// system proxy as unknown, never as given back. The core is a fake:
// nothing touches the real system proxy.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';

import 'support/m1_fakes.dart';

/// Connected with the system proxy set by MimoX.
Future<M1Fixture> _serving() async {
  final f = await openM1(prefs: {'desktop.sysProxy': true}, makeCore: (m) => ScriptedCore(m)..proxySupported = true);
  await f.state.setActive(f.ids['A']!);
  await f.state.connect();
  expect(f.state.systemProxyActive, isTrue);
  return f;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SysProxyRelease.parse', () {
    for (final (name, out) in [
      ('empty output', ''),
      ('only log lines', 'restoring system proxy\n'),
      ('no outcome', '{"ours":["ProxyEnable"]}'),
      ('outcome not a string', '{"outcome":1}'),
      ('unknown outcome', '{"outcome":"done"}'),
      ('not an object', '{'),
    ]) {
      test('$name proves nothing', () {
        expect(() => SysProxyRelease.parse(out), throwsFormatException);
      });
    }

    test('success, after log lines', () {
      final r = SysProxyRelease.parse('log line\n{"outcome":"restored","ours":["ProxyEnable","ProxyServer"]}\n');
      expect(r.outcome, 'restored');
      expect(r.ours, ['ProxyEnable', 'ProxyServer']);
      expect(r.needsDecision, isFalse);
    });

    test('conflict keeps who holds what', () {
      final r = SysProxyRelease.parse('{"outcome":"conflict","ours":["ProxyServer"],"external":["ProxyEnable"]}');
      expect(r.conflict, isTrue);
      expect(r.ours, ['ProxyServer']);
      expect(r.external, ['ProxyEnable']);
      expect(r.needsDecision, isTrue);
    });

    test('legacy backup: unknown owner, values it cannot attribute', () {
      final r = SysProxyRelease.parse('{"outcome":"unknown_owner","unknown":["ProxyServer"]}');
      expect(r.unknownOwner, isTrue);
      expect(r.unknown, ['ProxyServer']);
      expect(r.ours, isEmpty);
    });

    test('unresolved carries its reason', () {
      final r = SysProxyRelease.parse('{"outcome":"unresolved","reason":"killed during Set"}');
      expect(r.unresolved, isTrue);
      expect(r.reason, 'killed during Set');
    });
  });

  group('disconnect with a release receipt that proves nothing', () {
    for (final (name, out) in [
      ('empty output', ''),
      ('no outcome', '{"ours":[]}'),
      ('unknown outcome', '{"outcome":"done"}'),
    ]) {
      test('$name: unknown, hold kept, not "off"', () async {
        final f = await _serving();
        f.core.releaseOutput = out;
        await f.state.disconnect();
        final sp = f.state.runtimeFacts.systemProxy;
        expect(sp.observed, ResourceState.unknown);
        expect(sp.reason, contains('系统代理没有确认恢复'));
        expect(f.core.receipt, isTrue, reason: 'the fake core still holds its receipt');
        expect(f.state.sysProxyConflict, isNull);

        // A later release with a real receipt settles it.
        f.core.releaseOutput = '{"outcome":"restored"}';
        await f.state.connect();
        await f.state.disconnect();
        expect(f.state.runtimeFacts.systemProxy.observed, ResourceState.off);
      });
    }
  });

  group('disconnect with a valid receipt', () {
    test('restored: off', () async {
      final f = await _serving();
      f.core.releaseOutput = '{"outcome":"restored","ours":["ProxyEnable"]}';
      await f.state.disconnect();
      expect(f.state.runtimeFacts.systemProxy.observed, ResourceState.off);
      expect(f.state.sysProxyConflict, isNull);
    });

    test('conflict: nothing written, the decision is the user\'s', () async {
      final f = await _serving();
      f.core.releaseOutput = '{"outcome":"conflict","ours":["ProxyServer"],"external":["ProxyEnable"]}';
      await f.state.disconnect();
      expect(f.state.sysProxyConflict?.conflict, isTrue);
      final sp = f.state.runtimeFacts.systemProxy;
      expect(sp.observed, ResourceState.unknown);
      expect(sp.reason, allOf(contains('ProxyServer'), contains('ProxyEnable')));
    });

    test('legacy backup (unknown owner): nothing written, reported as unproven', () async {
      final f = await _serving();
      f.core.releaseOutput = '{"outcome":"unknown_owner","unknown":["ProxyServer"]}';
      await f.state.disconnect();
      expect(f.state.sysProxyConflict?.unknownOwner, isTrue);
      final sp = f.state.runtimeFacts.systemProxy;
      expect(sp.observed, ResourceState.unknown);
      expect(sp.reason, contains('旧版备份'));
    });
  });
}
