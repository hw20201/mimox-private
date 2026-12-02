// M2-PLAN-01: every build, driven from the real entries (connect → apply,
// the override editor's preview), also compiles a frozen copy of its input
// and compares the semantic plans. Scripts run once; the shadow replays
// their recorded output. Turning the comparison off changes nothing that
// is deployed. The core is a fake.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/domain/compile_plan.dart';
import 'package:mimox/domain/overrides.dart';

import 'support/m1_fakes.dart';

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
        'rules': ['DOMAIN,script.example.com,DIRECT', ...(cfg['rules'] as List)],
        'x-run': scriptRuns,
      },
      'logs': ['run $scriptRuns'],
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('connect: the deployed plan is the shadow plan; bindings proven apart', () async {
    final f = await openM1();
    await f.state.setActive(f.ids['A']!);
    await f.state.connect();

    final s = await f.state.applier.shadowSettled;
    expect(s, isNotNull);
    expect(f.state.applier.lastShadow, same(s));
    expect(s!.agrees, isTrue, reason: '$s');
    expect(s.bindingIndependence, BindingIndependence.proven);
    expect(s.bindingIssues, isEmpty);
    expect(f.state.applier.lastAttempt?.planId, s.oldPlanId, reason: 'the attempt carries the plan id');
    expect(f.core.targets, contains('start:A'));
  });

  test('a script override: the shadow adds no run, it replays the recording', () async {
    Future<(M1Fixture, ScriptCore)> open({required bool shadow}) async {
      final f = await openM1(makeCore: ScriptCore.new);
      f.state.applier.shadowPlans = shadow;
      await f.state.repo.saveOverride(name: 'clock', kind: OverrideKind.script, content: 'function main(c){return c}');
      await f.state.setActive(f.ids['A']!);
      return (f, f.core as ScriptCore);
    }

    final (on, onCore) = await open(shadow: true);
    final (off, offCore) = await open(shadow: false);
    await on.state.connect();
    await off.state.connect();
    await on.state.applier.shadowSettled;
    expect(onCore.scriptRuns, greaterThan(0));
    expect(onCore.scriptRuns, offCore.scriptRuns, reason: 'the old path runs it; the shadow never does');
    var s = on.state.applier.lastShadow!;
    expect(s.agrees, isTrue, reason: '$s');
    expect(s.scriptsRecorded, 1, reason: 'one script, one recorded run in this build');

    // Another build runs the script again and gets another output; it is
    // compared with its own recording.
    final before = s.oldPlanId;
    final runs = onCore.scriptRuns;
    await on.state.reapply();
    expect(onCore.scriptRuns, greaterThan(runs));
    s = (await on.state.applier.shadowSettled)!;
    expect(s.agrees, isTrue, reason: '$s');
    expect(s.oldPlanId, isNot(before), reason: 'x-run differs, and the plan says so');
  });

  test('the override editor preview is compared too, with the unsaved overrides', () async {
    final f = await openM1();
    await f.state.setActive(f.ids['A']!);
    final out = await f.state.preview(overrides: const [
      OverrideItem(id: -1, name: 'draft', kind: OverrideKind.merge, content: 'prepend-rules: [DOMAIN,draft.example.com,DIRECT]'),
    ]);
    expect(out?.ok, isTrue);
    final s = await out?.shadow;
    expect(s?.agrees, isTrue, reason: '$s');
    expect(s?.differences, isEmpty);
    expect(f.core.targets, isEmpty, reason: 'a preview never touches the core');
  });

  test('shadow comparison off: nothing compared, the same deployment', () async {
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
    expect(off.state.applier.lastAttempt?.planId, isNull, reason: 'nothing computed with the comparison off');
    expect(on.state.applier.lastAttempt?.planId, isNotNull);
    expect(await appliedRows(off), await appliedRows(on));
  });
}
