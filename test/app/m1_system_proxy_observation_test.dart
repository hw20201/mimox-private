// Second M1 audit, P2-02: `systemProxy` in the runtime facts is MimoX's own
// takeover (runtime contract §3); what the OS has, whoever set it, is
// observed separately. Another program's proxy is neither shown as off nor
// taken for MimoX's; a failed read is unknown. The core is a fake: nothing
// reads or writes the real system proxy.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';

import 'support/m1_fakes.dart';

Future<M1Fixture> _open({String? osServer, bool proxyOn = false, bool observeFails = false}) async {
  final f = await openM1(
    prefs: {'desktop.sysProxy': proxyOn},
    makeCore: (m) => ScriptedCore(m)
      ..proxySupported = true
      ..osServer = osServer
      ..observeFails = observeFails,
  );
  await f.state.setActive(f.ids['A']!);
  return f;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('no system proxy and no receipt: observed off, MimoX holds nothing', () async {
    final f = await _open();
    await f.state.connect();
    final facts = f.state.runtimeFacts;
    expect(facts.osSystemProxy?.on, isFalse);
    expect(facts.osSystemProxy?.owner, SysProxyOwner.none);
    expect(facts.systemProxy.observed, ResourceState.off);
    expect(facts.outcome, SessionOutcome.active);
  });

  test('another program set the proxy before MimoX started: on, not MimoX\'s, not touched', () async {
    // Given Clash on 127.0.0.1:7890 and no MimoX receipt
    final f = await _open(osServer: '127.0.0.1:7890');
    expect(f.core.observeCalls, greaterThan(0), reason: 'read at start although there is no receipt');

    // When MimoX connects (its own switch off) and disconnects
    await f.state.connect();
    var facts = f.state.runtimeFacts;

    // Then the OS proxy is reported on and external, not off
    expect(facts.osSystemProxy?.on, isTrue);
    expect(facts.osSystemProxy?.owner, SysProxyOwner.external);
    expect(facts.osSystemProxy?.server, '127.0.0.1:7890');
    // MimoX does not take it for its own
    expect(facts.systemProxy.observed, ResourceState.off);
    expect(f.state.systemProxyActive, isFalse);
    expect(f.state.sysProxyConflict, isNull);
    expect(facts.outcome, SessionOutcome.active);

    await f.state.disconnect();
    facts = f.state.runtimeFacts;
    expect(f.core.targets, isNot(contains('proxy:set')));
    expect(f.core.osServer, '127.0.0.1:7890', reason: 'never written');
    expect(facts.osSystemProxy?.owner, SysProxyOwner.external);
    expect(facts.outcome, SessionOutcome.idle, reason: 'MimoX holds nothing of it');
  });

  test('MimoX sets the proxy: observed on and MimoX\'s', () async {
    final f = await _open(proxyOn: true);
    await f.state.connect();
    final facts = f.state.runtimeFacts;
    expect(facts.osSystemProxy?.owner, SysProxyOwner.mimox);
    expect(facts.systemProxy.observed, ResourceState.on);
    expect(facts.outcome, SessionOutcome.active);
  });

  test('another program changes MimoX\'s proxy: not confirmed, degraded, kept', () async {
    final f = await _open(proxyOn: true);
    await f.state.connect();

    // Clash points the system at itself while MimoX is connected.
    f.core.osServer = '127.0.0.1:7890';
    await f.state.refreshSystemProxyObservation();

    var facts = f.state.runtimeFacts;
    expect(facts.osSystemProxy?.owner, SysProxyOwner.external);
    expect(facts.systemProxy.observed, ResourceState.unknown);
    expect(facts.systemProxy.reason, contains('127.0.0.1:7890'));
    expect(facts.outcome, SessionOutcome.degraded);

    // Disconnecting gives back only what the receipt proves (the core keeps it).
    f.core.releaseResult = const SysProxyRelease('kept_external', external: ['ProxyServer']);
    await f.state.disconnect();
    facts = f.state.runtimeFacts;
    expect(f.core.osServer, '127.0.0.1:7890');
    expect(facts.systemProxy.observed, ResourceState.off);
    expect(facts.osSystemProxy?.owner, SysProxyOwner.external);
    expect(facts.outcome, SessionOutcome.idle);
  });

  test('the system proxy cannot be read: unknown, never off', () async {
    final f = await _open(osServer: '127.0.0.1:7890', observeFails: true);
    await f.state.connect();
    var facts = f.state.runtimeFacts;
    expect(facts.osSystemProxy?.on, isNull);
    expect(facts.osSystemProxy?.owner, SysProxyOwner.unknown);
    expect(facts.osSystemProxy?.error, contains('injected: registry read denied'));
    // MimoX holds nothing (no receipt): its own takeover is off; the OS is unknown.
    expect(facts.systemProxy.observed, ResourceState.off);

    // Once MimoX has set it, an unreadable OS means its takeover is unconfirmed.
    await f.state.setSystemProxy(true);
    facts = f.state.runtimeFacts;
    expect(facts.systemProxy.observed, ResourceState.unknown);
    expect(facts.systemProxy.reason, contains('injected: registry read denied'));
    expect(facts.outcome, SessionOutcome.degraded);
  });

  test('the observation JSON of mimox-core sysproxy observe is read as is', () {
    SysProxyObservation parse(Map<String, Object?> j) => SysProxyObservation.fromJson(j);
    const off = {'enabled': false, 'server': '', 'bypass': '', 'pac_url': ''};
    const clash = {'enabled': true, 'server': '127.0.0.1:7890', 'bypass': '', 'pac_url': ''};
    const pac = {'enabled': false, 'server': '', 'bypass': '', 'pac_url': 'http://wpad/p.pac'};
    Map<String, Object?> own(List<String> ours, List<String> ext, [List<String> unk = const []]) =>
        {'ours': ours, 'external': ext, 'unknown': unk};

    expect(parse({'settings': off, 'receipt': false}).owner, SysProxyOwner.none);
    final c = parse({'settings': clash, 'receipt': false});
    expect((c.on, c.owner, c.server), (true, SysProxyOwner.external, '127.0.0.1:7890'));
    final p = parse({'settings': pac, 'receipt': false});
    expect((p.on, p.owner, p.target), (true, SysProxyOwner.external, 'http://wpad/p.pac'));
    expect(parse({'settings': clash, 'receipt': true, 'ownership': own(['ProxyServer'], [])}).owner, SysProxyOwner.mimox);
    expect(parse({'settings': clash, 'receipt': true, 'ownership': own(['ProxyEnable'], ['ProxyServer'])}).owner,
        SysProxyOwner.mixed);
    expect(parse({'settings': clash, 'receipt': true, 'ownership': own([], ['ProxyServer'])}).owner,
        SysProxyOwner.external);
    // MimoX's values equal the user's original: nobody's by field, but applied.
    expect(parse({'settings': clash, 'receipt': true, 'ownership': own([], []), 'applied': true}).owner,
        SysProxyOwner.mimox);
    expect(parse({'settings': clash, 'receipt': true, 'ownership': own([], [])}).owner, SysProxyOwner.external);
    expect(parse({'settings': clash, 'receipt': true, 'ownership': own([], [], ['ProxyServer'])}).owner,
        SysProxyOwner.unknown);
    // A takeover that did not complete: the core reports every changed
    // value as unknown, and it is not counted as applied.
    expect(
        parse({'settings': clash, 'receipt': true, 'stage': 'pending', 'ownership': own([], [], ['ProxyEnable', 'ProxyServer'])})
            .owner,
        SysProxyOwner.unknown);
    final bad = parse({'settings': clash, 'receipt': true, 'receipt_error': 'invalid receipt'});
    expect((bad.on, bad.owner, bad.error), (true, SysProxyOwner.unknown, 'invalid receipt'));
  });
}
