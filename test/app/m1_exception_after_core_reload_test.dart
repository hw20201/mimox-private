// P1-01: a switch whose core reload succeeded but whose next step failed
// must be compensated: the core, ConfigApplier.serving, AppState and the
// database all come back to A, decided from recorded phases.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';

import 'support/m1_fakes.dart';

/// SQLite trigger: committing any row as 'last_good' fails.
Future<void> _injectCommitFailure(M1Fixture f) => f.state.db.customStatement('''
  CREATE TRIGGER fail_commit BEFORE UPDATE OF status ON applied_configs
  WHEN NEW.status = 'last_good'
  BEGIN SELECT RAISE(ABORT, 'injected commit failure'); END;
''');

Future<String> _serveA(M1Fixture f) async {
  await f.state.setActive(f.ids['A']!);
  await f.state.connect();
  expect(f.state.running, isTrue);
  expect(tagOf(f.core.loaded!), 'A');
  final a = f.core.loaded!;
  f.core.targets.clear();
  return a;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('B reloads and is healthy, the database commit fails → A everywhere', () async {
    // Given A serving
    final f = await openM1();
    final aYaml = await _serveA(f);
    final aRow = f.state.applier.serving!.rowId;
    await _injectCommitFailure(f);

    // When switching to B, whose commit fails after the core took it
    await f.state.setActive(f.ids['B']!);

    // Then the core was compensated back to the exact A
    expect(f.core.targets, ['reload:B', 'reload:A']);
    expect(f.core.loaded, aYaml);
    final attempt = f.state.applier.lastAttempt!;
    expect(attempt.phase, DeployPhase.rolledBack);
    expect(attempt.recovery?.restored, isTrue);
    // serving, AppState and the database agree on A
    expect(f.state.applier.serving?.rowId, aRow);
    expect(f.state.active?.id, f.ids['A']);
    expect(f.state.profiles.where((p) => p.isActive).map((p) => p.id), [f.ids['A']]);
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'failed')]);
    final facts = f.state.runtimeFacts;
    expect(facts.serving?.profileId, f.ids['A']);
    expect(facts.core, ResourceState.on);
    expect(facts.outcome, SessionOutcome.active);
    expect(f.state.lastError, contains('injected commit failure'));
  });

  test('reload changes the core and then the bridge call throws → A comes back', () async {
    final f = await openM1();
    final aYaml = await _serveA(f);
    f.core.reloadThrowsAfterLoad.add('B');

    await f.state.setActive(f.ids['B']!);

    expect(f.core.targets, ['reload:B', 'reload:A'], reason: 'the side effect is assumed, not ruled out');
    expect(f.core.loaded, aYaml);
    expect(f.state.applier.lastAttempt!.phase, DeployPhase.rolledBack);
    expect(f.state.applier.serving?.profileId, f.ids['A']);
    expect(f.state.active?.id, f.ids['A']);
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'failed')]);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
  });

  test('commit fails and restoring A fails too → unknown, nothing claims A', () async {
    final f = await openM1();
    await _serveA(f);
    await _injectCommitFailure(f);
    f.core.reloadErrors['A'] = 'A cannot come back';

    await f.state.setActive(f.ids['B']!);

    expect(f.core.targets, ['reload:B', 'reload:A']);
    expect(tagOf(f.core.loaded!), 'B', reason: 'the core really still runs B');
    expect(f.state.applier.lastAttempt!.phase, DeployPhase.rollbackFailed);
    expect(f.state.applier.serving, isNull);
    final facts = f.state.runtimeFacts;
    expect(facts.core, ResourceState.unknown);
    expect(facts.serving, isNull);
    expect(facts.outcome, SessionOutcome.degraded);
    expect(f.state.lastError, allOf(contains('injected commit failure'), contains('A cannot come back')));
  });

  test('a step after the commit throws → committed attempt rolled back with its row marked', () async {
    final f = await openM1();
    final aYaml = await _serveA(f);
    // The proxy port is unreachable after B loads: _syncSystemProxy is not
    // involved here; make attaching to B fail instead.
    f.core.unhealthyAfterCommit = 'B';

    await f.state.setActive(f.ids['B']!);

    expect(f.core.targets, ['reload:B', 'reload:A']);
    expect(f.core.loaded, aYaml);
    expect(f.state.applier.lastAttempt!.phase, DeployPhase.rolledBack);
    expect(f.state.active?.id, f.ids['A']);
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'rolled_back')]);
    expect(f.state.runtimeFacts.serving?.profileId, f.ids['A']);
  });
}
