// M2-PLAN-01: every build, driven from the real entries (connect → apply,
// the override editor's preview), also compiles a frozen copy of its input
// and compares the semantic plans. Scripts run once; the shadow replays
// their recorded output. Turning the comparison off changes nothing that
// is deployed, and neither does any failure of the comparison. The core is
// a fake.
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/compile_plan.dart';
import 'package:mimox/domain/generator.dart' show xrayPluginKey;
import 'package:mimox/domain/overrides.dart';
import 'package:mimox/l10n/l10n.dart';

import 'support/m1_fakes.dart';

const _vless = {
  'protocol': 'vless',
  'settings': {
    'vnext': [
      {
        'address': 'x.example.com',
        'port': 443,
        'users': [
          {'id': '00000000-0000-0000-0000-000000000000'},
        ],
      },
    ],
  },
};

/// Makes profile [tag]'s node one that runs on the Xray plugin (as an
/// import of a link mihomo cannot run stores it).
Future<void> makeXray(M1Fixture f, String tag) async {
  final db = f.state.db;
  final n =
      await (db.update(
        db.nodes,
      )..where((n) => n.ownerProfile.equals(f.ids[tag]!))).write(
        NodesCompanion(
          mihomoSpec: const Value(null),
          xrayOutbound: Value(jsonEncode(_vless)),
        ),
      );
  expect(n, 1);
}

/// A core that is already running when the UI opens (attach, not start).
class AttachCore extends ScriptedCore {
  AttachCore(super.mihomo);
  final _status = StreamController<CoreStatus>.broadcast();
  bool live = false;

  @override
  Stream<CoreStatus> get status => _status.stream;
  @override
  bool get isRunning => live || super.isRunning;
  @override
  Future<ControllerEndpoint?> endpoint() async => live
      ? TcpEndpoint('127.0.0.1', mihomo.port, 'test-secret')
      : super.endpoint();

  void emitRunning() {
    live = true;
    _status.add(const CoreStatus(CoreState.running));
  }
}

/// A core that runs script overrides: each run adds a rule and a value
/// that changes every time (a clock, a counter).
class ScriptCore extends ScriptedCore {
  ScriptCore(super.mihomo);
  int scriptRuns = 0;

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async {
    if (request['method'] != 'script') return super.call(request);
    scriptRuns++;
    final cfg = Map<String, Object?>.from(request['config'] as Map);
    return {
      'config': {
        ...cfg,
        'rules': [
          'DOMAIN,script.example.com,DIRECT',
          ...(cfg['rules'] as List),
        ],
        'x-run': scriptRuns,
      },
      'logs': ['run $scriptRuns'],
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'connect: the deployed plan is the shadow plan; bindings proven apart',
    () async {
      final f = await openM1();
      await f.state.setActive(f.ids['A']!);
      await f.state.connect();

      final s = await f.state.applier.shadowSettled;
      expect(s, isNotNull);
      expect(f.state.applier.lastShadow, same(s));
      await f.state.applier.lastAttempt!.planSettled;
      expect(s!.agrees, isTrue, reason: '$s');
      expect(s.bindingIndependence, BindingIndependence.proven);
      expect(s.bindingIssues, isEmpty);
      expect(
        f.state.applier.lastAttempt?.planId,
        s.oldPlanId,
        reason: 'the attempt carries the plan id',
      );
      expect(f.core.targets, contains('start:A'));
    },
  );

  test(
    'a script override: the shadow adds no run, it replays the recording',
    () async {
      Future<(M1Fixture, ScriptCore)> open({required bool shadow}) async {
        final f = await openM1(makeCore: ScriptCore.new);
        f.state.applier.shadowPlans = shadow;
        await f.state.repo.saveOverride(
          name: 'clock',
          kind: OverrideKind.script,
          content: 'function main(c){return c}',
        );
        await f.state.setActive(f.ids['A']!);
        return (f, f.core as ScriptCore);
      }

      final (on, onCore) = await open(shadow: true);
      final (off, offCore) = await open(shadow: false);
      await on.state.connect();
      await off.state.connect();
      await on.state.applier.shadowSettled;
      expect(onCore.scriptRuns, greaterThan(0));
      expect(
        onCore.scriptRuns,
        offCore.scriptRuns,
        reason: 'the old path runs it; the shadow never does',
      );
      var s = on.state.applier.lastShadow!;
      expect(s.agrees, isTrue, reason: '$s');
      expect(
        s.scriptsRecorded,
        1,
        reason: 'one script, one recorded run in this build',
      );

      // Another build runs the script again and gets another output; it is
      // compared with its own recording.
      final before = s.oldPlanId;
      final runs = onCore.scriptRuns;
      await on.state.reapply();
      expect(onCore.scriptRuns, greaterThan(runs));
      s = (await on.state.applier.shadowSettled)!;
      expect(s.agrees, isTrue, reason: '$s');
      expect(
        s.oldPlanId,
        isNot(before),
        reason: 'x-run differs, and the plan says so',
      );
    },
  );

  test(
    'the override editor preview is compared too, with the unsaved overrides',
    () async {
      final f = await openM1();
      await f.state.setActive(f.ids['A']!);
      final out = await f.state.preview(
        overrides: const [
          OverrideItem(
            id: -1,
            name: 'draft',
            kind: OverrideKind.merge,
            content: 'prepend-rules: [DOMAIN,draft.example.com,DIRECT]',
          ),
        ],
      );
      expect(out?.ok, isTrue);
      final s = await out?.shadow;
      expect(s?.agrees, isTrue, reason: '$s');
      expect(s?.differences, isEmpty);
      expect(
        f.core.targets,
        isEmpty,
        reason: 'a preview never touches the core',
      );
    },
  );

  test(
    'shadow comparison off: nothing compared, the same deployment',
    () async {
      final on = await openM1();
      await on.state.setActive(on.ids['A']!);
      await on.state.connect();
      await on.state.applier.shadowSettled;

      final off = await openM1();
      off.state.applier.shadowPlans = false;
      await off.state.setActive(off.ids['A']!);
      await off.state.connect();

      expect(await off.state.applier.shadowSettled, isNull);
      expect(off.state.applier.lastShadow, isNull);
      expect(off.core.targets, on.core.targets);
      expect(
        off.state.applier.lastAttempt?.planId,
        isNull,
        reason: 'nothing computed with the comparison off',
      );
      await on.state.applier.lastAttempt!.planSettled;
      expect(on.state.applier.lastAttempt?.planId, isNotNull);
      expect(await appliedRows(off), await appliedRows(on));
    },
  );

  group('P2-04: more real entries', () {
    test('a profile with an Xray node: Xray endpoints bound, rebound and proven apart', () async {
      final f = await openM1(
        profiles: const {'A': simpleProfile, 'C': simpleProfile},
      );
      await makeXray(f, 'C');
      await f.state.setActive(f.ids['C']!);
      await f.state.connect();
      expect(f.core.targets, contains('start:C'));
      expect(f.core.loaded, contains(xrayPluginKey));

      final s = (await f.state.applier.shadowSettled)!;
      expect(s.agrees, isTrue, reason: '$s');
      expect(s.bindingIndependence, BindingIndependence.proven);
      expect(s.checkedBindings, ['managed', 'xray']);
      expect(s.unperturbed, isEmpty);
      expect(s.unbound, isEmpty);
      expect(s.compatReason, isNull);
      expect(
        f.state.applier.attemptSeq,
        1,
        reason: 'no second apply behind the test',
      );
      await f.state.applier.lastAttempt!.planSettled;
      expect(f.state.applier.lastAttempt?.planId, s.oldPlanId);
    });

    test('round 4, P1-03: a comparison that ends after the deployment: the plan id of that attempt, once settled', () async {
      final f = await openM1(
        profiles: const {'A': simpleProfile, 'C': simpleProfile},
      );
      await makeXray(f, 'C');
      final release = Completer<void>();
      f.state.applier.runShadow = (job) async {
        await release.future;
        return job.run();
      };
      await f.state.setActive(f.ids['C']!);
      await f.state.connect();
      final attempt = f.state.applier.lastAttempt!;
      expect(
        f.core.targets,
        contains('start:C'),
        reason: 'the deployment never waits for the comparison',
      );
      expect(attempt.planId, isNull, reason: 'not compared yet');
      release.complete();
      await attempt.planSettled;
      expect(attempt.planId, isNotNull);
      expect(attempt.planId, (await f.state.applier.shadowSettled)!.oldPlanId);
      expect(f.state.applier.lastAttempt, same(attempt));
    });

    test(
      'a visual override from the store: compared, and what it removed is gone',
      () async {
        final f = await openM1(profiles: const {'A': richProfile});
        await f.state.repo.saveOverride(
          name: 'drop',
          kind: OverrideKind.visual,
          content: 'deleteGroups: [Media]',
        );
        await f.state.setActive(f.ids['A']!);
        await f.state.connect();
        expect(f.core.loaded, isNot(contains('Media')));
        final s = (await f.state.applier.shadowSettled)!;
        expect(s.agrees, isTrue, reason: '$s');
        expect(s.bindingIndependence, BindingIndependence.proven);
      },
    );

    test('a script override with an Xray node: the compatible path, managed bindings still proven', () async {
      final f = await openM1(
        profiles: const {'A': simpleProfile, 'C': simpleProfile},
        makeCore: ScriptCore.new,
      );
      await makeXray(f, 'C');
      await f.state.repo.saveOverride(
        name: 'clock',
        kind: OverrideKind.script,
        content: 'function main(c){return c}',
      );
      await f.state.setActive(f.ids['C']!);
      await f.state.connect();
      final s = (await f.state.applier.shadowSettled)!;
      expect(s.compatReason, contains('Xray local endpoints'));
      expect(s.checkedBindings, ['managed']);
      expect(s.bindingIndependence, BindingIndependence.proven);
      expect(s.agrees, isTrue, reason: '$s');
    });

    test(
      'attach to a running core and the offline groups build without comparing',
      () async {
        final f = await openM1(makeCore: AttachCore.new);
        var jobs = 0;
        f.state.applier.runShadow = (job) {
          jobs++;
          return job.run();
        };
        await f.state.setActive(f.ids['A']!);
        await f.state.loadOfflineGroups();
        expect(f.state.groups, isNotEmpty, reason: 'the offline build ran');
        expect(jobs, 0);

        (f.core as AttachCore).emitRunning();
        for (var i = 0; i < 100 && f.state.api == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(f.state.api, isNotNull, reason: 'attached');
        expect(f.state.gen, isNotNull, reason: 'the attach build ran');
        expect(
          f.core.targets,
          isEmpty,
          reason: 'attach neither starts nor reloads',
        );
        expect(jobs, 0, reason: 'compare: false on attach and offline builds');
        expect(f.state.applier.lastShadow, isNull);
        expect(await f.state.applier.shadowSettled, isNull);
      },
    );
  });

  group(
    'fault injection: a failing comparison never changes the deployment',
    () {
      Future<(M1Fixture, ScriptCore)> open() async {
        final f = await openM1(makeCore: ScriptCore.new);
        await f.state.repo.saveOverride(
          name: 'clock',
          kind: OverrideKind.script,
          content: 'function main(c){return c}',
        );
        await f.state.setActive(f.ids['A']!);
        return (f, f.core as ScriptCore);
      }

      final faults = <String, void Function(M1Fixture f)>{
        'freezing throws': (f) => f.state.applier.shadowFault = (s) {
          if (s == 'freeze') throw StateError('injected: freeze');
        },
        'recording the script throws': (f) =>
            f.state.applier.shadowFault = (s) {
              if (s == 'record') throw StateError('injected: record');
            },
        'starting the job throws': (f) => f.state.applier.shadowFault = (s) {
          if (s == 'job') throw StateError('injected: job');
        },
        'the runner throws at once': (f) =>
            f.state.applier.runShadow = (job) =>
                throw StateError('injected: runner'),
        'the comparison fails later': (f) =>
            f.state.applier.runShadow = (job) =>
                Future.error(StateError('injected: isolate died')),
      };

      for (final e in faults.entries) {
        test(e.key, () async {
          final (clean, cleanCore) = await open();
          await clean.state.connect();
          expect((await clean.state.applier.shadowSettled)!.agrees, isTrue);

          final (f, core) = await open();
          e.value(f);
          await f.state.connect();
          final s = (await f.state.applier.shadowSettled)!;
          expect(s.error, contains('injected'), reason: '$s');
          expect(s.agrees, isFalse);

          expect(f.core.targets, clean.core.targets);
          expect(await appliedRows(f), await appliedRows(clean));
          expect(
            core.scriptRuns,
            cleanCore.scriptRuns,
            reason: 'the script still ran exactly as often',
          );
          expect(f.state.lastError, isNull);
          await f.state.applier.lastAttempt!.planSettled;
          expect(
            f.state.applier.lastAttempt?.planId,
            isNull,
            reason: 'no plan id from a failed comparison',
          );
          expect(
            f.state.applier.lastAttempt?.phase,
            clean.state.applier.lastAttempt?.phase,
          );
        });
      }
    },
  );

  test(
    'English UI: a failing preview compares alike on the other isolate',
    () async {
      final f = await openM1();
      addTearDown(() => L10n.english = false);
      L10n.english = true;
      await f.state.setActive(f.ids['A']!);
      final out = await f.state.preview(
        overrides: const [
          OverrideItem(
            id: -1,
            name: 'draft',
            kind: OverrideKind.merge,
            content: 'rules: [unclosed',
          ),
        ],
      );
      expect(out?.ok, isFalse);
      expect(out?.layer, 'Overrides', reason: 'worded in English');
      final s = await out?.shadow;
      expect(s?.error, isNull);
      expect(s?.failedAlike, isTrue, reason: '$s');
      expect(s?.agrees, isFalse);
      expect(L10n.english, isTrue);
    },
  );
}
