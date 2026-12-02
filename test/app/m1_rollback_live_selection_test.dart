// P1-02: rolling back to A restores the selections the user made while A
// was running (newer than the x-mimox-select in A's deployment), and the
// core and the database agree afterwards.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/domain/member_ref.dart';

import 'support/m1_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<M1Fixture> serveAWithLivePicks() async {
    final f = await openM1(profiles: {'A': richProfile, 'B': richProfile});
    final s = f.state;
    await s.setActive(f.ids['A']!);
    await s.connect();
    expect(s.running, isTrue);
    // A started on the first members (nothing stored yet).
    expect(f.mihomo.state['Proxy']!.$1, s.gen!.nameByNodeId.values.first);

    // While connected the user picks a node, a group, a built-in, and pins
    // the url-test group.
    final a2 = s.gen!.nameByNodeId.values.firstWhere((n) => n.contains('A-2'));
    await s.select('Proxy', a2);
    await s.select('Media', 'Auto');
    await s.select('Final', 'REJECT');
    await s.select('Auto', a2);
    expect(f.mihomo.state['Proxy']!.$1, a2);
    expect(f.mihomo.state['Auto']!.$2, a2);
    f.core.targets.clear();
    return f;
  }

  Future<void> expectAgree(M1Fixture f, String a2) async {
    final s = f.state;
    // The core selects the user's latest choices…
    final live = f.mihomo.state;
    expect(live['Proxy']!.$1, a2);
    expect(live['Media']!.$1, 'Auto');
    expect(live['Final']!.$1, 'REJECT');
    expect(live['Auto']!.$2, a2, reason: 'the pin comes back too');
    // …and the database stores the same (by node id / group / built-in).
    final stored = await s.repo.selections(f.ids['A']!);
    expect(stored['Proxy'], isA<NodeRef>().having((r) => s.gen!.nameByNodeId[r.nodeId], 'name', a2));
    expect(stored['Media'], isA<GroupRef>().having((r) => r.name, 'name', 'Auto'));
    expect(stored['Final'], isA<BuiltinRef>().having((r) => r.name, 'name', 'REJECT'));
    // AppState's view (refreshed from the controller) shows the same.
    await s.refreshGroups();
    expect({for (final g in s.groups) g.name: g.now}, containsPair('Proxy', a2));
  }

  test('B fails to reload → A comes back with the live selections, not the stale YAML ones', () async {
    final f = await serveAWithLivePicks();
    final a2 = f.mihomo.state['Proxy']!.$1!;
    f.core.reloadErrors['B'] = 'B is broken';

    await f.state.setActive(f.ids['B']!);

    expect(f.core.targets, ['reload:B', 'reload:A']);
    final r = f.state.lastRecovery!;
    expect(r.restored, isTrue);
    expect(r.selectionIssues, isEmpty);
    expect(r.complete, isTrue);
    await expectAgree(f, a2);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
  });

  test('B commits but a later step fails → same guarantee on the post-commit rollback', () async {
    final f = await serveAWithLivePicks();
    final a2 = f.mihomo.state['Proxy']!.$1!;
    f.core.unhealthyAfterCommit = 'B';

    await f.state.setActive(f.ids['B']!);

    expect(f.core.targets, ['reload:B', 'reload:A']);
    expect(f.state.applier.lastAttempt!.phase, DeployPhase.rolledBack);
    await expectAgree(f, a2);
  });

  test('a selection that cannot be put back is reported, not hidden', () async {
    final f = await serveAWithLivePicks();
    f.core.reloadErrors['B'] = 'B is broken';
    // The restored core refuses one selection (the controller rejects it).
    f.mihomo.rejectSelect.add('Final');

    await f.state.setActive(f.ids['B']!);

    final r = f.state.lastRecovery!;
    expect(r.restored, isTrue);
    expect(r.selectionIssues, [allOf(startsWith('Final：'), contains('not a member'))]);
    expect(r.complete, isFalse);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.degraded);
  });

  test('a choice made outside the app (card, external controller) is the one restored, and the store mismatch is reported', () async {
    final f = await serveAWithLivePicks();
    final a1 = f.state.gen!.nameByNodeId.values.firstWhere((n) => n.contains('A-1'));
    // Changed in the core only: the database still says A-2.
    await f.mihomo.selectDirect('Proxy', a1);
    f.core.reloadErrors['B'] = 'B is broken';

    await f.state.setActive(f.ids['B']!);

    expect(f.mihomo.state['Proxy']!.$1, a1, reason: 'what the core ran before the switch, not the stored choice');
    final r = f.state.lastRecovery!;
    expect(r.restored, isTrue);
    expect(r.selectionIssues, [allOf(startsWith('Proxy：'), contains('保存的是'))],
        reason: 'core and database disagree and that is said');
    expect(f.state.runtimeFacts.outcome, SessionOutcome.degraded);
  });
}
