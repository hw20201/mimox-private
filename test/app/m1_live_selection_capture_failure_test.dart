// Second M1 audit, P1-03: a capture of the live selections that failed is
// not "no selections". With A serving, a switch whose rollback evidence
// cannot be read stops before the core is touched (fail closed); a restore
// that has to go ahead without it is never reported complete.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/domain/member_ref.dart';

import 'support/m1_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// A serving with Proxy = A-2 picked in the core by another controller
  /// client, while the database still stores A-1.
  Future<(M1Fixture, String, String)> serveAWithExternalPick() async {
    final f = await openM1(profiles: {'A': richProfile, 'B': richProfile});
    final s = f.state;
    await s.setActive(f.ids['A']!);
    await s.connect();
    final names = s.gen!.nameByNodeId;
    final a1 = names.values.firstWhere((n) => n.contains('A-1'));
    final a2 = names.values.firstWhere((n) => n.contains('A-2'));
    await s.select('Proxy', a1);
    await f.mihomo.selectDirect('Proxy', a2);
    final stored = await s.repo.selections(f.ids['A']!);
    expect(stored['Proxy'], isA<NodeRef>().having((r) => names[r.nodeId], 'name', a1));
    f.core.targets.clear();
    return (f, a1, a2);
  }

  test('the groups cannot be read → the switch stops before the core changes', () async {
    // Given A serving A-2 (database: A-1), and a controller that cannot list groups
    final (f, _, a2) = await serveAWithExternalPick();
    final aYaml = f.core.loaded;
    final aRow = f.state.applier.serving!.rowId;
    f.mihomo.failGroups = true;
    // (B would fail too: if the switch went ahead it would need the rollback.)
    f.core.reloadErrors['B'] = 'B is broken';

    // When switching to B
    await f.state.setActive(f.ids['B']!);

    // Then the core was never touched: A runs with A-2 still selected
    expect(f.core.targets, isEmpty);
    expect(f.core.loaded, aYaml);
    expect(f.mihomo.state['Proxy']!.$1, a2);
    final attempt = f.state.applier.lastAttempt!;
    expect(attempt.coreTouched, isFalse);
    expect(attempt.previousLive, isA<LiveUnavailable>()
        .having((u) => u.reason, 'reason', contains('injected: controller failed to list groups')));
    expect(attempt.recovery, isNull, reason: 'nothing to recover');
    // The selection and the record stay on A; the reason is shown
    expect(f.state.active?.id, f.ids['A']);
    expect(f.state.applier.serving?.rowId, aRow);
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'failed')]);
    expect(f.state.lastError, allOf(contains('切换已取消'), contains('injected: controller failed to list groups')));
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active, reason: 'A serves unchanged');

    // Once the controller answers again the switch can go ahead (and roll back exactly).
    f.mihomo.failGroups = false;
    await f.state.setActive(f.ids['B']!);
    expect(f.core.targets, ['reload:B', 'reload:A']);
    expect(f.mihomo.state['Proxy']!.$1, a2, reason: 'the live pick, not the stored A-1');
  });

  test('a switch from a serving deployment captures what runs', () async {
    final f = await openM1();
    await f.state.setActive(f.ids['A']!);
    await f.state.connect();
    f.core.reloadErrors['B'] = 'B is broken';

    await f.state.setActive(f.ids['B']!);

    final attempt = f.state.applier.lastAttempt!;
    expect(attempt.previousLive, isA<LiveCaptured>());
    expect(attempt.recovery?.complete, isTrue);
  });

  test('a captured empty selection is not a failed capture', () async {
    final f = await openM1();
    await f.state.setActive(f.ids['A']!);
    await f.state.connect();
    final a = f.state.applier.serving!;

    final r = await f.state.applier
        .restore(a, live: const LiveCaptured(LiveSelections(now: {}, fixed: {})), managed: f.state.settings.managed);

    expect(r.complete, isTrue, reason: 'nothing was selected and nothing is missing');
  });

  test('a cold start has nothing to capture', () async {
    final f = await openM1();
    await f.state.setActive(f.ids['A']!);
    f.mihomo.failGroups = true;
    await f.state.connect();
    expect(f.state.applier.lastAttempt!.previousLive, isA<LiveNotApplicable>());
    expect(f.state.running, isTrue);
  });

  test('a restore that has to go ahead without the capture falls back to the database but is not complete', () async {
    final (f, a1, _) = await serveAWithExternalPick();
    final a = f.state.applier.serving!;

    final r = await f.state.applier
        .restore(a, live: const LiveUnavailable('injected: timeout'), managed: f.state.settings.managed);

    expect(r.restored, isTrue);
    expect(f.mihomo.state['Proxy']!.$1, a1, reason: 'the stored choice is put back');
    expect(r.complete, isFalse, reason: 'but it is not proven to be what ran before');
    expect(r.selectionIssues.join(), contains('injected: timeout'));
    final facts = RuntimeFacts(
      core: ResourceState.on,
      serving: a,
      systemProxy: ResourceFact.none,
      capture: ResourceFact.none,
      recovery: r,
    );
    expect(facts.outcome, SessionOutcome.degraded);
  });
}
