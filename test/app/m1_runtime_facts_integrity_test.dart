// P1-05: "Active" only when every resource is proven to match the request;
// a resource requested off that is still on or unknown keeps the session
// degraded, and idle needs every resource proven off.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/tun_service.dart';

import 'support/m1_fakes.dart';

const _deployment = Deployment(rowId: 1, profileId: 1, contentHash: 'h', yaml: '');

RuntimeFacts _serving({ResourceFact systemProxy = ResourceFact.none, ResourceFact capture = ResourceFact.none}) =>
    RuntimeFacts(core: ResourceState.on, serving: _deployment, systemProxy: systemProxy, capture: capture);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('requested × observed, core serving', () {
    const cases = <(bool, ResourceState, SessionOutcome)>[
      (true, ResourceState.on, SessionOutcome.active),
      (true, ResourceState.off, SessionOutcome.degraded),
      (true, ResourceState.unknown, SessionOutcome.degraded),
      (false, ResourceState.off, SessionOutcome.active),
      (false, ResourceState.on, SessionOutcome.degraded),
      (false, ResourceState.unknown, SessionOutcome.degraded),
    ];
    for (final (requested, observed, want) in cases) {
      final fact = ResourceFact(requested: requested, observed: observed);
      test('requested ${requested ? 'on' : 'off'}, observed ${observed.name} → ${want.name}', () {
        expect(_serving(systemProxy: fact).outcome, want, reason: 'system proxy');
        expect(_serving(capture: fact).outcome, want, reason: 'capture');
      });
    }
  });

  test('idle needs everything proven off', () {
    expect(RuntimeFacts.idle.outcome, SessionOutcome.idle);
    for (final left in [ResourceState.on, ResourceState.unknown, ResourceState.stopping]) {
      final f = RuntimeFacts(
        core: ResourceState.off,
        serving: null,
        systemProxy: ResourceFact(requested: false, observed: left),
        capture: ResourceFact.none,
      );
      expect(f.outcome, SessionOutcome.degraded, reason: 'system proxy ${left.name} after the core stopped');
    }
    expect(
      const RuntimeFacts(core: ResourceState.unknown, serving: null, systemProxy: ResourceFact.none, capture: ResourceFact.none).outcome,
      SessionOutcome.degraded,
    );
  });

  test('a restore that left selections unverified is not active', () {
    const r = RecoveryResult.restored(_deployment, selectionIssues: ['Proxy']);
    const f = RuntimeFacts(
        core: ResourceState.on, serving: _deployment, systemProxy: ResourceFact.none, capture: ResourceFact.none, recovery: r);
    expect(f.outcome, SessionOutcome.degraded);
  });

  group('AppState', () {
    Future<M1Fixture> open({SysProxyRelease stale = SysProxyRelease.nothing}) async {
      final f = await openM1(makeCore: (m) => ScriptedCore(m)
        ..proxySupported = true
        ..stale = stale);
      await f.state.setActive(f.ids['A']!);
      return f;
    }

    test('core healthy, system proxy left in conflict → degraded, unknown, with the fields', () async {
      final f = await open(stale: const SysProxyRelease('conflict', ours: ['ProxyServer'], external: ['ProxyOverride']));
      await f.state.connect();
      final facts = f.state.runtimeFacts;
      expect(facts.core, ResourceState.on);
      expect(facts.serving, isNotNull);
      expect(facts.systemProxy.requested, isFalse);
      expect(facts.systemProxy.observed, ResourceState.unknown);
      expect(facts.systemProxy.reason, allOf(contains('ProxyServer'), contains('ProxyOverride')));
      expect(facts.outcome, SessionOutcome.degraded);
      expect(f.state.sysProxyConflict, isNotNull);
    });

    test('an old backup that cannot prove ownership → degraded until the user decides', () async {
      final f = await open(stale: const SysProxyRelease('unknown_owner', unknown: ['ProxyEnable', 'ProxyServer']));
      await f.state.connect();
      var facts = f.state.runtimeFacts;
      expect(facts.systemProxy.observed, ResourceState.unknown);
      expect(facts.systemProxy.reason, contains('ProxyServer'));
      expect(facts.outcome, SessionOutcome.degraded);
      expect(f.state.sysProxyConflict?.unknownOwner, isTrue);

      await f.state.repairSystemProxy(restoreOriginal: false);
      facts = f.state.runtimeFacts;
      expect(f.state.sysProxyConflict, isNull);
      expect(facts.outcome, SessionOutcome.active);
    });

    test('a takeover that never completed → unresolved, degraded until the user decides', () async {
      final f = await open(
          stale: SysProxyRelease.parse(jsonEncode({
        'outcome': 'unresolved',
        'ours': [],
        'external': [],
        'unknown': ['ProxyEnable', 'ProxyServer'],
        'reason': 'another program changed the system proxy while MimoX was setting it (ProxyServer)',
      })));
      await f.state.connect();
      var facts = f.state.runtimeFacts;
      final c = f.state.sysProxyConflict;
      expect(c?.unresolved, isTrue);
      expect(c?.needsDecision, isTrue);
      expect(c?.unknownOwner, isFalse);
      expect(facts.systemProxy.observed, ResourceState.unknown, reason: 'never shown as off or as MimoX\'s');
      expect(facts.systemProxy.reason, allOf(contains('another program changed'), contains('ProxyServer')));
      expect(facts.outcome, SessionOutcome.degraded);
      expect(f.core.targets, isNot(contains('proxy:set')));

      await f.state.repairSystemProxy(restoreOriginal: false);
      facts = f.state.runtimeFacts;
      expect(f.state.sysProxyConflict, isNull);
      expect(facts.outcome, SessionOutcome.active);
    });

    test('core healthy, TUN not wanted but its stop fails → capture unknown, degraded', () async {
      final f = await open();
      final tun = f.state.tunService as FakeTun;
      f.state
        ..tunSupportedOverride = true
        ..tunStatus = const TunStatus(installed: true, running: true, version: TunStatus.wantVersion);
      tun.stopFails = true;

      await f.state.connect();

      final facts = f.state.runtimeFacts;
      expect(facts.core, ResourceState.on);
      expect(facts.capture.requested, isFalse);
      expect(facts.capture.observed, ResourceState.unknown);
      expect(facts.capture.reason, contains('service did not answer'));
      expect(facts.outcome, SessionOutcome.degraded);

      // Once the service confirms the stop, the session is active.
      tun.stopFails = false;
      await f.state.reapply();
      expect(f.state.runtimeFacts.capture.observed, ResourceState.off);
      expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
    });

    test('TUN stop fails on disconnect → not idle', () async {
      final f = await open();
      await f.state.connect();
      final tun = f.state.tunService as FakeTun;
      f.state
        ..tunSupportedOverride = true
        ..tunStatus = const TunStatus(installed: true, running: true, version: TunStatus.wantVersion);
      tun.stopFails = true;

      await f.state.disconnect();
      await pumpEventQueue();

      final facts = f.state.runtimeFacts;
      expect(facts.core, ResourceState.off);
      expect(facts.capture.observed, ResourceState.unknown);
      expect(facts.outcome, SessionOutcome.degraded);
    });

    test('recovery failed → core unknown, degraded', () async {
      final f = await open();
      await f.state.connect();
      // B loads but never answers the health check; restoring A fails too.
      f.core.unhealthy.add('B');
      f.core.reloadErrors['A'] = 'A cannot come back';

      await f.state.setActive(f.ids['B']!);

      final facts = f.state.runtimeFacts;
      expect(facts.recovery?.attempted, isTrue);
      expect(facts.recovery?.restored, isFalse);
      expect(facts.core, ResourceState.unknown);
      expect(facts.serving, isNull);
      expect(facts.outcome, SessionOutcome.degraded);
    });

    test('disconnected cleanly → idle', () async {
      final f = await open();
      await f.state.connect();
      expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
      await f.state.disconnect();
      await pumpEventQueue();
      expect(f.state.runtimeFacts.outcome, SessionOutcome.idle);
    });
  });
}
