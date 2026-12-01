import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/session_coordinator.dart';

void main() {
  group('M3 SessionCoordinator (R4: idempotency, CAS, fencing, watch cursors & crash recovery)', () {
    test('R4: idempotent retry after lost response returns original receipt with zero duplicate side effects; mismatched payload returns IdConflict', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-m3-idem-');
      addTearDown(() => dir.delete(recursive: true));

      final coord = SessionCoordinator(dataDir: dir, initialCatalogEpoch: 'e1');
      await coord.open();

      final hello = coord.hello();
      expect(hello.protocolMajor, 1);
      expect(hello.capabilities, containsAll(['exactRollback', 'idempotency', 'durableJournal']));

      var execCount = 0;
      final env = const CommandEnvelope(
        clientId: 'win-ui',
        requestId: 'req-42',
        catalogEpoch: 'e1',
        expectedGeneration: 0,
        command: 'switch',
        payload: {'profileId': 2},
      );

      final r1 = await coord.submit(env, (ctx) async {
        execCount++;
        return SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: 'dep-2',
          snapshot: RuntimeFactsSnapshot.initial(selectedProfileId: 2).copyWith(
            outcome: SessionOutcome.active,
            confirmedProfileId: 2,
            confirmedDeploymentId: 'dep-2',
            core: const ResourceFact(resource: 'core', requested: true, observed: ResourceState.on, source: 'apply'),
          ),
        );
      });
      expect(r1.status, SubmitStatus.accepted);
      expect(r1.receipt?.generation, 1);
      expect(r1.receipt?.deploymentId, 'dep-2');
      expect(execCount, 1);

      // Client didn't receive response and retries the exact same request AFTER generation moved to 1!
      // Dedup MUST run BEFORE expectedGeneration check so retry gets original receipt, NOT staleGeneration.
      final r2 = await coord.submit(env, (ctx) async {
        execCount++;
        return SessionExecResult(state: ReceiptState.failed, snapshot: RuntimeFactsSnapshot.initial());
      });
      expect(r2.status, SubmitStatus.deduplicated);
      expect(r2.receipt?.operationId, r1.receipt?.operationId);
      expect(r2.receipt?.deploymentId, 'dep-2');
      expect(execCount, 1);

      // Same requestId with DIFFERENT payload -> IdConflict (zero side effects)
      final r3 = await coord.submit(
        const CommandEnvelope(
          clientId: 'win-ui',
          requestId: 'req-42',
          catalogEpoch: 'e1',
          command: 'switch',
          payload: {'profileId': 99},
        ),
        (ctx) async {
          execCount++;
          return SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial());
        },
      );
      expect(r3.status, SubmitStatus.idConflict);
      expect(execCount, 1);

      // Simulate coordinator process restart: durable journal preserves receipt & generation!
      final restarted = SessionCoordinator(dataDir: dir, initialCatalogEpoch: 'e1');
      await restarted.open();
      expect(restarted.generation, 1);
      expect(restarted.inspect().snapshot.confirmedDeploymentId, 'dep-2');

      final r4 = await restarted.submit(env, (ctx) async {
        execCount++;
        return SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial());
      });
      expect(r4.status, SubmitStatus.deduplicated);
      expect(r4.receipt?.deploymentId, 'dep-2');
      expect(execCount, 1);
    });

    test('R4: stale generation, stale instance ACK, and catalog epoch mismatch are rejected', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-m3-fence-');
      addTearDown(() => dir.delete(recursive: true));

      final coord = SessionCoordinator(dataDir: dir, initialCatalogEpoch: 'e1');
      await coord.open();

      // Advance to generation 1
      await coord.submit(
        const CommandEnvelope(
          clientId: 'ui',
          requestId: 'req-1',
          catalogEpoch: 'e1',
          expectedGeneration: 0,
          command: 'connect',
        ),
        (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: 'dep-1',
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        ),
      );

      // Old card submits with expectedGeneration=0 -> StaleGeneration
      final stale = await coord.submit(
        const CommandEnvelope(
          clientId: 'card',
          requestId: 'card-1',
          catalogEpoch: 'e1',
          expectedGeneration: 0,
          command: 'select',
          payload: {'group': 'Proxy', 'node': 'HK'},
        ),
        (ctx) async => SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial()),
      );
      expect(stale.status, SubmitStatus.staleGeneration);
      expect(stale.currentGeneration, 1);

      // Old instance ACK or old generation ACK is fenced
      expect(coord.acceptCallback(fromInstanceId: 'old-instance', fromGeneration: 1), isFalse);
      expect(coord.acceptCallback(fromInstanceId: coord.instanceId, fromGeneration: 0), isFalse);
      expect(coord.acceptCallback(fromInstanceId: coord.instanceId, fromGeneration: 1), isTrue);

      // Advance catalog epoch (e.g. restore backup) -> pre-restore request rejected with epochMismatch
      await coord.advanceCatalogEpoch('e2');
      final crossEpoch = await coord.submit(
        const CommandEnvelope(
          clientId: 'tile',
          requestId: 'tile-1',
          catalogEpoch: 'e1',
          command: 'connect',
        ),
        (ctx) async => SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial()),
      );
      expect(crossEpoch.status, SubmitStatus.epochMismatch);
      expect(crossEpoch.currentEpoch, 'e2');
    });

    test('R4: watch cursor detects instance change and buffer gap (SnapshotRequired)', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-m3-watch-');
      addTearDown(() => dir.delete(recursive: true));

      final coord = SessionCoordinator(dataDir: dir, maxEventBuffer: 2);
      await coord.open();

      final startCursor = coord.inspect().cursor;
      for (var i = 0; i < 3; i++) {
        await coord.submit(
          CommandEnvelope(
            clientId: 'ui',
            requestId: 'r-$i',
            catalogEpoch: coord.catalogEpoch,
            command: 'reload',
          ),
          (ctx) async => SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial()),
        );
      }

      // 3 commands emitted 6 events > maxEventBuffer(2): old cursor must get SnapshotRequired
      final gapped = coord.watch(startCursor);
      expect(gapped.snapshotRequired, isTrue);

      // Cursor from another instance -> SnapshotRequired
      final foreign = coord.watch(const SessionCursor(instanceId: 'other-inst', eventSeq: 1));
      expect(foreign.snapshotRequired, isTrue);

      // Current cursor -> up to date, zero events, no SnapshotRequired
      final fresh = coord.watch(coord.inspect().cursor);
      expect(fresh.snapshotRequired, isFalse);
      expect(fresh.events, isEmpty);
    });

    test('R4: emergency revoke fences an in-flight start so late completion cannot resurrect stopped session', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-m3-revoke-');
      addTearDown(() => dir.delete(recursive: true));

      final coord = SessionCoordinator(dataDir: dir);
      await coord.open();

      final started = Completer<void>();
      final finishStart = Completer<void>();

      final startFuture = coord.submit(
        CommandEnvelope(
          clientId: 'ui',
          requestId: 'start-1',
          catalogEpoch: coord.catalogEpoch,
          command: 'connect',
        ),
        (ctx) async {
          started.complete();
          await finishStart.future;
          // Late completion after revoke must observe isFenced() == true
          return SessionExecResult(
            state: ReceiptState.succeeded,
            deploymentId: 'late-dep',
            snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
          );
        },
      );

      await started.future;

      // System revokes while start is in flight!
      final revokeFuture = coord.revoke(
        clientId: 'os',
        requestId: 'revoke-1',
        cleanup: (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: null,
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.idle),
        ),
      );

      // Let the late start complete
      finishStart.complete();

      final startReply = await startFuture;
      final revokeReply = await revokeFuture;

      expect(startReply.receipt?.state, ReceiptState.cancelled);
      expect(revokeReply.receipt?.state, ReceiptState.succeeded);
      expect(coord.inspect().snapshot.outcome, SessionOutcome.idle);
      expect(coord.inspect().snapshot.confirmedDeploymentId, isNull);
    });

    test('R4: crash before commit leaves pendingOp in journal and boots into Recovering state', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-m3-crash-');
      addTearDown(() => dir.delete(recursive: true));

      // Write a journal simulating a process killed mid-operation (pendingOp non-null)
      final journalFile = File('${dir.path}/session/journal.json')..createSync(recursive: true);
      journalFile.writeAsStringSync('''
{
  "formatVersion": 1,
  "scope": "default",
  "catalogEpoch": "e1",
  "generation": 7,
  "confirmedDeploymentId": "dep-A",
  "pendingOp": {
    "operationId": "op-crashed-1",
    "command": "switch",
    "step": "executing",
    "ownerInstanceId": "inst-dead",
    "generation": 7,
    "beforeDeploymentId": "dep-A",
    "desiredProfileId": 2,
    "startedAtMs": 1700000000000
  },
  "receipts": []
}
''');

      final coord = SessionCoordinator(dataDir: dir);
      await coord.open();
      final insp = coord.inspect();
      expect(insp.pendingRecovery, isNotNull);
      expect(insp.pendingRecovery!.operationId, 'op-crashed-1');
      expect(insp.snapshot.outcome, SessionOutcome.recovering);
      expect(insp.generation, 7);

      // After startup reconciliation, state leaves Recovering and clears pendingOp
      await coord.completeStartupRecovery(
        RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.idle),
        confirmedDeploymentId: null,
      );
      expect(coord.inspect().pendingRecovery, isNull);
      expect(coord.inspect().snapshot.outcome, SessionOutcome.idle);
    });
  });
}
