// The real service read-back of M4-WIN-01: `mimox-core svc {"cmd":"status"}`
// against whatever answers on \\.\pipe\mimox-svc, decoded by captureState.
// Read only (status needs no elevation and changes nothing). Skipped unless
// MIMOX_SVC_LIVE_CORE names a mimox-core.exe to run:
//
//   $env:MIMOX_SVC_LIVE_CORE = 'C:\path\to\mimox-core.exe'
//   flutter test test/core_bridge/tun_service_live_test.dart
//
// It prints the reply and the decision: they are the evidence of the run.
// ignore_for_file: avoid_print
@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/tun_service.dart';

void main() {
  final core = Platform.environment['MIMOX_SVC_LIVE_CORE'];

  test('the service read-back through the real pipe agrees with its raw reply', () async {
    final raw = await Process.run(core!, ['svc', jsonEncode({'cmd': 'status'})], stdoutEncoding: utf8);
    final read = await TunService(startProcess: (_, args) => Process.start(core, args)).captureState();
    // The evidence for the record: what the pipe said and what was decided.
    printOnFailure('exit ${raw.exitCode}: ${raw.stdout}');
    print('raw: exit ${raw.exitCode} ${'${raw.stdout}'.trim()}');
    print('capture: ${read.state} (${read.evidence})');
    expect(read.state, TunService.decodeCapture(raw.exitCode, '${raw.stdout}').state,
        reason: 'captureState decodes what the pipe returns');
    expect(read.state, isNot('unknown'), reason: 'an installed service or a missing pipe both answer');
  }, skip: core == null ? 'set MIMOX_SVC_LIVE_CORE to a mimox-core.exe' : false);
}
