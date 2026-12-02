// Second M1 audit, P1-02: the core is back on A but the database cannot
// record it. The core restore is reported as it is (A runs and serves),
// the record as not done: the recovery is not complete, the session is
// degraded, nothing is half written, and the record can be retried.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';

import 'support/m1_fakes.dart';

Future<(String, int)> _serveA(M1Fixture f) async {
  await f.state.setActive(f.ids['A']!);
  await f.state.connect();
  expect(tagOf(f.core.loaded!), 'A');
  f.core.targets.clear();
  return (f.core.loaded!, f.state.applier.serving!.rowId);
}

/// The database refuses to write [status] into the history row [rowExpr].
Future<void> _failWrite(M1Fixture f, String rowExpr, String status) => f.state.db.customStatement('''
  CREATE TRIGGER fail_record BEFORE UPDATE OF status ON applied_configs
  WHEN NEW.id = ($rowExpr) AND NEW.status = '$status'
  BEGIN SELECT RAISE(ABORT, 'injected: database refused the restore record'); END;
''');

Future<void> _repairDatabase(M1Fixture f) => f.state.db.customStatement('DROP TRIGGER fail_record');

const _lastRow = 'SELECT max(id) FROM applied_configs';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('same profile re-applied: A2 committed, then fails; A1 is back in the core, its last_good record fails',
      () async {
    // Given A1 serving. Re-applying A records A2 and supersedes A1.
    final f = await openM1();
    final (a1Yaml, a1Row) = await _serveA(f);
    await _failWrite(f, '$a1Row', 'last_good');
    // A2 loads, is healthy and is committed; attaching to it then fails.
    f.core.unhealthyAfterCommit = 'A';

    // When A is applied again (a new history row of the same profile)
    await f.state.setActive(f.ids['A']!);

    // Then the core really runs A1 and serves it
    expect(f.core.targets, ['reload:A', 'reload:A']);
    expect(f.core.loaded, a1Yaml);
    expect(f.state.applier.serving?.rowId, a1Row);
    final r = f.state.lastRecovery!;
    expect(r.restored, isTrue, reason: 'the core restore is not denied');
    expect(r.target?.rowId, a1Row);
    // ...but the record is not claimed: incomplete, with the cause
    expect(r.recorded, isFalse);
    expect(r.complete, isFalse);
    expect(r.recordError, contains('injected: database refused the restore record'));
    // Nothing half written: A2 was not marked rolled_back without A1.
    expect(await appliedRows(f), [('A', 'superseded'), ('A', 'last_good')]);
    final facts = f.state.runtimeFacts;
    expect(facts.core, ResourceState.on);
    expect(facts.serving?.rowId, a1Row);
    expect(facts.recoveryUnresolved, isTrue);
    expect(facts.outcome, SessionOutcome.degraded);
    expect(facts.recovery?.recordError, contains('injected'));

    // When the database works again the record is retried; the core is not touched.
    await _repairDatabase(f);
    f.core.targets.clear();
    await f.state.retryRecoveryRecord();

    expect(f.core.targets, isEmpty);
    expect(f.state.lastRecovery!.complete, isTrue);
    expect(await appliedRows(f), [('A', 'last_good'), ('A', 'rolled_back')]);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
  });

  test('switch to B: B committed, a later step fails, A is back; recording it fails', () async {
    final f = await openM1();
    final (aYaml, aRow) = await _serveA(f);
    // B's row is the last one inserted when the restore records it.
    await _failWrite(f, _lastRow, 'rolled_back');
    f.core.unhealthyAfterCommit = 'B';

    await f.state.setActive(f.ids['B']!);

    expect(f.core.targets, ['reload:B', 'reload:A']);
    expect(f.core.loaded, aYaml);
    expect(f.state.applier.serving?.rowId, aRow);
    final r = f.state.lastRecovery!;
    expect(r.restored, isTrue);
    expect(r.complete, isFalse);
    expect(r.recordError, contains('injected'));
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'last_good')], reason: 'unchanged, not half written');
    expect(f.state.active?.id, f.ids['A']);
    final facts = f.state.runtimeFacts;
    expect(facts.serving?.profileId, f.ids['A']);
    expect(facts.outcome, SessionOutcome.degraded);
    // Diagnosable: the switch's own cause, and the record's in the facts.
    expect(f.state.lastError, contains('controller of B went away'));

    await _repairDatabase(f);
    await f.state.retryRecoveryRecord();
    expect(f.state.lastRecovery!.complete, isTrue);
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'rolled_back')]);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
  });

  test('B fails its health check, A is back, the record fails → incomplete until retried', () async {
    final f = await openM1();
    final (aYaml, _) = await _serveA(f);
    await _failWrite(f, _lastRow, 'failed');
    f.core.unhealthy.add('B');

    await f.state.setActive(f.ids['B']!);

    expect(f.core.loaded, aYaml);
    final r = f.state.lastRecovery!;
    expect(r.restored, isTrue);
    expect(r.complete, isFalse);
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'candidate')]);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.degraded);
    expect(f.state.lastError, contains('injected'));

    // Retrying while the database still refuses keeps it incomplete.
    await f.state.retryRecoveryRecord();
    expect(f.state.lastRecovery!.complete, isFalse);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.degraded);

    await _repairDatabase(f);
    await f.state.retryRecoveryRecord();
    expect(f.state.lastRecovery!.complete, isTrue);
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'failed')]);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
  });

  test('a retry after another deployment took over does nothing', () async {
    final f = await openM1();
    await _serveA(f);
    await _failWrite(f, _lastRow, 'failed');
    f.core.unhealthy.add('B');
    await f.state.setActive(f.ids['B']!);
    final stale = f.state.applier.lastAttempt!;
    expect(stale.recovery!.complete, isFalse);

    // The user disconnects; the old attempt no longer describes the core.
    await f.state.disconnect();
    await _repairDatabase(f);
    final r = await f.state.applier.retryRecord(stale);

    expect(r!.complete, isFalse, reason: 'A no longer serves: nothing to record');
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'candidate')]);
  });

  test('B fails and A cannot come back: B is still recorded failed, A is not claimed', () async {
    final f = await openM1();
    await _serveA(f);
    f.core.unhealthy.add('B');
    f.core.reloadErrors['A'] = 'A cannot come back';

    await f.state.setActive(f.ids['B']!);

    final r = f.state.lastRecovery!;
    expect(r.restored, isFalse);
    expect(r.complete, isFalse);
    expect(f.state.applier.serving, isNull);
    expect(await appliedRows(f), [('A', 'last_good'), ('B', 'failed')]);
    expect(f.state.runtimeFacts.core, ResourceState.unknown);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.degraded);
  });
}
