// P1-06: a system proxy Set that fails halfway leaves no port in AppState
// but may leave MimoX values (and the core's receipt) in the OS. Every exit
// path releases through the receipt whatever AppState thinks it holds, and
// a release that is not confirmed is reported as unknown, never as off.
// The core is a fake: nothing touches the real system proxy.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';

import 'support/m1_fakes.dart';

Future<M1Fixture> _open({bool proxyOn = true}) async {
  final f = await openM1(
    prefs: {'desktop.sysProxy': proxyOn},
    makeCore: (m) => ScriptedCore(m)..proxySupported = true,
  );
  await f.state.setActive(f.ids['A']!);
  return f;
}

/// Lets the release that a core exit schedules run.
Future<void> _settle() => pumpEventQueue();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a Set that fails halfway is taken back at once and reported as not on', () async {
    final f = await _open();
    f.core.setFailsHalfway = true;

    await f.state.connect();

    expect(f.core.targets, ['start:A', 'proxy:set', 'proxy:release']);
    expect(f.core.receipt, isFalse, reason: 'the partial values were given back');
    final sp = f.state.runtimeFacts.systemProxy;
    expect(sp.requested, isTrue);
    expect(sp.observed, ResourceState.off);
    expect(sp.reason, contains('injected: registry write failed'));
    expect(f.state.runtimeFacts.outcome, SessionOutcome.degraded);
    expect(f.state.systemProxyActive, isFalse);
  });

  test('Set and its clean-up both fail → unknown; disconnect still releases before the core stops', () async {
    // Given a Set that failed halfway and a release that failed after it
    final f = await _open();
    f.core
      ..setFailsHalfway = true
      ..releaseFailures = 1;
    await f.state.connect();
    expect(f.state.systemProxyActive, isFalse, reason: 'no port was confirmed');
    expect(f.core.receipt, isTrue, reason: 'MimoX values may still be in the system proxy');
    var facts = f.state.runtimeFacts;
    expect(facts.systemProxy.observed, ResourceState.unknown, reason: 'not "off": nothing confirmed it');
    expect(facts.systemProxy.reason, contains('access denied'));
    expect(facts.outcome, SessionOutcome.degraded);

    // When disconnecting
    f.core.targets.clear();
    await f.state.disconnect();
    await _settle();

    // Then the receipt is released first, then the core stops
    expect(f.core.targets.take(2), ['proxy:release', 'stop']);
    expect(f.core.receipt, isFalse);
    facts = f.state.runtimeFacts;
    expect(facts.systemProxy.observed, ResourceState.off);
    expect(facts.outcome, SessionOutcome.idle);
  });

  test('without a port (switch off) disconnect and shutdown still release a receipt', () async {
    final f = await _open(proxyOn: false);
    await f.state.connect();
    expect(f.core.targets, ['start:A'], reason: 'the switch is off: no Set');
    // A receipt is there anyway (an earlier Set that failed halfway).
    f.core.receipt = true;

    f.core.targets.clear();
    await f.state.disconnect();
    expect(f.core.targets.take(2), ['proxy:release', 'stop']);
    expect(f.core.receipt, isFalse);

    await f.state.connect();
    f.core.receipt = true;
    f.core.targets.clear();
    await f.state.shutdown();
    expect(f.core.targets.take(2), ['proxy:release', 'stop']);
    expect(f.core.receipt, isFalse);
  });

  test('a release that fails on disconnect is unknown; the core still stops', () async {
    final f = await _open();
    await f.state.connect();
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
    // Both the disconnect's release and the one the core exit schedules fail.
    f.core.releaseFailures = 2;

    await f.state.disconnect();
    await _settle();

    expect(f.core.isRunning, isFalse);
    final facts = f.state.runtimeFacts;
    expect(facts.core, ResourceState.off);
    expect(facts.systemProxy.observed, ResourceState.unknown);
    expect(facts.outcome, SessionOutcome.degraded, reason: 'not idle while the proxy may still point at MimoX');

    // A later disconnect retries and confirms it.
    await f.state.disconnect();
    expect(f.state.runtimeFacts.outcome, SessionOutcome.idle);
    expect(f.core.receipt, isFalse);
  });

  test('repeated disconnect and shutdown are harmless', () async {
    final f = await _open();
    await f.state.connect();
    expect(f.core.receipt, isTrue);

    await f.state.disconnect();
    await f.state.disconnect();
    await f.state.shutdown();
    await f.state.shutdown();
    await _settle();

    expect(f.core.receipt, isFalse);
    expect(f.state.lastError, isNull);
    expect(f.core.targets.where((t) => t == 'proxy:set'), hasLength(1));
    expect(f.state.runtimeFacts.outcome, SessionOutcome.idle);
  });
}
