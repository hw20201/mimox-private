// M2-PLAN-01 round 2, P2-02: what the shadow comparison costs the UI
// isolate on a large config. Everything ConfigApplier.build does on the
// main isolate for the comparison is timed together: freezing the input,
// recording each script call (input digest + output copy) and starting the
// job (Isolate.run copies the job synchronously). The comparison itself
// runs on another isolate and is timed apart.
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/compile_plan.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/overrides.dart';

GenInput large({int nodes = 2000, int rules = 5000}) => GenInput(
  nodes: [
    for (var i = 1; i <= nodes; i++)
      GenNode(
        id: i,
        displayName: 'N$i',
        spec: {
          'name': 'N$i',
          'type': 'trojan',
          'server': 's$i.example.com',
          'port': 443,
          'password': 'p$i',
        },
      ),
  ],
  groups: [
    GenGroup(
      name: 'P',
      spec: const {'type': 'select'},
      members: [for (var i = 1; i <= nodes; i++) NodeRef(i)],
    ),
  ],
  rules: [
    for (var i = 0; i < rules; i++) 'DOMAIN-SUFFIX,d$i.example.com,P',
    'MATCH,P',
  ],
  managed: const ManagedSettings(
    mixedPort: 7890,
    allowLan: true,
    lanUser: 'u',
    lanPassword: 'p',
  ),
);

void main() {
  final input = large();
  final results = <String>[];
  tearDownAll(() {
    for (final r in results) {
      // ignore: avoid_print
      print(r);
    }
  });

  for (final scripts in const [0, 1, 10]) {
    test('2000 nodes, 5001 rules, $scripts script override(s): main-isolate cost', () async {
      final overrides = [
        for (var i = 1; i <= scripts; i++)
          OverrideItem(
            id: i,
            name: 's$i',
            kind: OverrideKind.script,
            content: 'js$i',
          ),
      ];
      // The old path's own work (not shadow cost): generation and the real
      // script runs, which here return their input unchanged.
      final gen = generateConfig(input);
      final main = Stopwatch();

      main.start();
      var frozen = FrozenCompile.freeze(input, input.managed);
      if (scripts > 0) frozen = frozen.withOverrides(overrides, 'P');
      main.stop();
      final freezeMs = main.elapsedMilliseconds;

      final tape = ScriptTape();
      var realMs = 0;
      final recorded = tape.record((js, cfg, name) async {
        final sw = Stopwatch()..start();
        final out = ScriptOutcome(config: cfg);
        realMs += sw.elapsedMilliseconds;
        return out;
      });
      final recordWatch = Stopwatch()..start();
      if (scripts > 0) {
        await applyOverrides(
          gen.config,
          overrides,
          profileName: 'P',
          script: recorded,
        );
      }
      recordWatch.stop();
      final applyAlone = Stopwatch()..start();
      if (scripts > 0) {
        await applyOverrides(
          gen.config,
          overrides,
          profileName: 'P',
          script: (js, cfg, name) async => ScriptOutcome(config: cfg),
        );
      }
      applyAlone.stop();
      final recordMs =
          (recordWatch.elapsedMilliseconds -
                  applyAlone.elapsedMilliseconds -
                  realMs)
              .clamp(0, 1 << 30);
      expect(tape.length, scripts);

      final job = ShadowJob(
        frozen: frozen,
        tape: tape,
        oldGen: gen,
        oldLayer: null,
        xray: null,
        staticLayer: 's',
        overrideLayer: 'o',
        finalLayer: 'f',
        english: false,
      );
      final startWatch = Stopwatch()..start();
      final pending = Isolate.run(job.run);
      startWatch.stop();
      final whole = Stopwatch()..start();
      final report = await pending;
      whole.stop();

      final mainMs = freezeMs + recordMs + startWatch.elapsedMilliseconds;
      results.add(
        'scripts=$scripts freeze=${freezeMs}ms record=${recordMs}ms '
        'job-start=${startWatch.elapsedMilliseconds}ms main-isolate=${mainMs}ms '
        '| other isolate=${whole.elapsedMilliseconds}ms agrees=${report.agrees}',
      );
      expect(report.agrees, isTrue, reason: '$report');
      expect(report.scriptsReplayed, scripts);
      // A ceiling far above what was measured, to catch a regression (an
      // accidental full compile on the main isolate) without timing flakes.
      expect(mainMs, lessThan(1500 + 250 * scripts));
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
