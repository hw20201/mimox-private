// M4-WIN-01: the session host reads the MimoX service's capture back with
// the other resources and records it in its receipts and handoffs. Read
// only: nothing is written to the service, and the capture does not decide
// whether the host may hand the session back yet. The service is a fake.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/session_host.dart';
import 'package:mimox/core_bridge/tun_service.dart';

import 'support/m1_fakes.dart';

/// The fake service, counting status reads; [fails] makes them throw.
class _Svc extends FakeTun {
  var reads = 0;
  bool fails = false;

  @override
  Future<TunStatus> status() async {
    reads++;
    if (fails) throw const ProcessException('mimox-core', ['svc'], 'injected: no answer');
    return current;
  }

  var stops = 0;

  @override
  Future<TunStatus> stop({Duration? budget}) {
    stops++;
    return super.stop(budget: budget);
  }
}

Future<(M1Fixture, _Svc)> _open({bool? tun}) async {
  final f = await openM1(sessionHostSupported: true);
  // The suite may run with the host on already: its hand-back reads the
  // fixture's service, not the one counted here.
  await f.state.disableSessionHost();
  // M4-WIN-01 alone: the suite may run with M4-WIN-02 on, which refuses a
  // hand-back while the capture reads unknown.
  f.state.setSessionHostCapture(false);
  final svc = _Svc();
  f.state.tunService = svc;
  f.state.tunSupportedOverride = tun;
  return (f, svc);
}

void main() {
  for (final (name, status, capture) in [
    ('nothing started', const TunStatus(installed: true, version: 5), 'off'),
    ('not installed', TunStatus.notInstalled, 'off'),
    ('TUN running', const TunStatus(installed: true, running: true, version: 5), 'tun'),
    ('process proxy running', const TunStatus(installed: true, proxify: true, version: 5), 'proxify'),
  ]) {
    test('the takeover records the capture: $name', () async {
      final (f, svc) = await _open(tun: true);
      svc.current = status;
      expect(await f.state.enableSessionHost(), isTrue);
      expect(f.state.sessionHost!.handoffs.last.observed?.capture, capture);
    });
  }

  test('the service does not answer: the capture is unknown, not the last read, '
      'and the hand-back still goes by the core and the system proxy', () async {
    final (f, svc) = await _open(tun: true);
    svc.current = const TunStatus(installed: true, running: true, version: 5);
    expect(await f.state.enableSessionHost(), isTrue);
    expect(f.state.sessionHost!.handoffs.last.observed?.capture, 'tun');
    svc.fails = true;
    final back = await f.state.disableSessionHost();
    expect(back?.observed?.capture, 'unknown');
    expect(
      back?.observed?.captureEvidence,
      contains('injected: no answer'),
      reason: 'the evidence is recorded with it',
    );
    expect(HostObservation.fromJson(back?.observed?.toJson())?.captureEvidence, back?.observed?.captureEvidence);
    expect(f.state.sessionHost, isNull);
  });

  test('a command\'s receipt holds the capture read after it', () async {
    final (f, svc) = await _open(tun: true);
    expect(await f.state.enableSessionHost(), isTrue);
    final s = f.state;
    await s.setActive(f.ids['A']!);
    svc.current = const TunStatus(installed: true, proxify: true, version: 5);
    await s.connect();
    final h = s.sessionHost!;
    expect(h.inspect().observed?.capture, 'proxify');
  });

  test('a capture the app did not start is recorded, and quitting with the host on sends it no stop', () async {
    final (f, svc) = await _open(tun: true);
    svc.current = const TunStatus(installed: true, running: true, version: 5);
    expect(await f.state.enableSessionHost(), isTrue);
    expect(f.state.sessionHost!.handoffs.last.observed?.capture, 'tun');
    expect(f.state.tunStatus.running, isFalse, reason: 'the read-back is recorded, not taken as a capture of the app');
    await f.state.shutdown();
    expect(svc.stops, 0);
  });

  test('no service here: nothing is read and nothing is recorded', () async {
    final (f, svc) = await _open(tun: false);
    expect(await f.state.enableSessionHost(), isTrue);
    expect(f.state.sessionHost!.handoffs.last.observed?.capture, isNull);
    expect(svc.reads, 0);
  });

  test('the host off (the default): the service is not read for the host', () async {
    final (f, svc) = await _open(tun: true);
    await f.state.setActive(f.ids['A']!);
    await f.state.connect();
    await f.state.disconnect();
    expect(f.state.sessionHost, isNull);
    expect(svc.reads, 0);
  });

  test('records without the capture (written before M4-WIN-01) are read as before', () {
    final o = HostObservation.fromJson({
      'core': 'on',
      'deploymentId': 'd1',
      'systemProxy': 'off',
      'osProxyOwner': 'none',
    });
    expect(o?.capture, isNull);
    expect(o?.verified, isTrue);
    expect(o?.toJson().containsKey('capture'), isFalse);
  });
}
