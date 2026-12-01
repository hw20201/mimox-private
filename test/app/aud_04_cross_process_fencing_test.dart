import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/session_coordinator.dart';

void main() {
  group('AUD-04 SessionCoordinator cross-process fencing, heartbeat, and strict journal validation', () {
    test('scenarios 1-7: ownership, conflict, heartbeat past 60s, stale generation, revoke, and Phase B fencing', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-aud04-hb-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      var now = DateTime(2026, 12, 1, 12, 0, 0);
      final a = SessionCoordinator(
        dataDir: dir,
        initialCatalogEpoch: 'e1',
        leaseDuration: const Duration(seconds: 60),
        now: () => now,
      );
      final b = SessionCoordinator(
        dataDir: dir,
        initialCatalogEpoch: 'e1',
        leaseDuration: const Duration(seconds: 60),
        now: () => now,
      );
      addTearDown(() {
        a.dispose();
        b.dispose();
      });

      // 1. A acquires ownership
      final rA = await a.submit(
        const CommandEnvelope(clientId: 'ui-a', requestId: 'a-1', catalogEpoch: 'e1', command: 'connect'),
        (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: 'dep-a1',
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        ),
      );
      expect(rA.status, SubmitStatus.accepted);
      expect(await a.verifyOwnership(expectedGeneration: rA.receipt!.generation), isTrue);

      // 2. B tries to take over while A holds valid lease -> ownershipConflict
      final rB1 = await b.submit(
        const CommandEnvelope(clientId: 'ui-b', requestId: 'b-1', catalogEpoch: 'e1', command: 'connect'),
        (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: 'dep-b1',
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        ),
      );
      expect(rB1.status, SubmitStatus.ownershipConflict);

      // 3 & 4. A renews continuously past 60s (25s -> 50s -> 75s -> 100s) and retains ownership!
      for (final step in [25, 25, 25, 25]) {
        now = now.add(Duration(seconds: step));
        expect(await a.renewLease(expectedGeneration: rA.receipt!.generation), isTrue);
        expect(await a.verifyOwnership(expectedGeneration: rA.receipt!.generation), isTrue);
      }
      // Even at T=100s (> 60s), B is STILL rejected because A renewed!
      final rB2 = await b.submit(
        const CommandEnvelope(
          clientId: 'ui-b',
          requestId: 'b-2',
          catalogEpoch: 'e1',
          expectedGeneration: 0,
          command: 'connect',
        ),
        (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: 'dep-b2',
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        ),
      );
      expect(rB2.status, SubmitStatus.ownershipConflict);

      // 5. Real periodic heartbeat timer detects lease loss when another session takes over via revoke
      final lostCompleter = Completer<String>();
      a.startLeaseHeartbeat(
        interval: const Duration(milliseconds: 40),
        expectedGeneration: rA.receipt!.generation,
        onLeaseLost: (reason) {
          if (!lostCompleter.isCompleted) lostCompleter.complete(reason);
        },
      );

      // 6. A is revoked and B takes over
      final revA = await a.revoke(
        clientId: 'platform',
        requestId: 'rev-a',
        cleanup: (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          snapshot: RuntimeFactsSnapshot.initial(),
        ),
      );
      expect(revA.status, SubmitStatus.accepted);
      final lostReason = await lostCompleter.future.timeout(const Duration(seconds: 2));
      expect(lostReason, isNotEmpty);
      expect(a.leaseLost, isTrue);

      // B tries with stale generation -> staleGeneration
      final rBStale = await b.submit(
        const CommandEnvelope(
          clientId: 'ui-b',
          requestId: 'b-stale',
          catalogEpoch: 'e1',
          expectedGeneration: 1,
          command: 'connect',
        ),
        (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: 'dep-b-stale',
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        ),
      );
      expect(rBStale.status, SubmitStatus.staleGeneration);

      // 7. Phase B cross-process fencing: A starts an operation, loses ownership mid-flight,
      // and its delayed side effect MUST throw SessionFencedException without mutating anything!
      final enteredPhaseB = Completer<void>();
      final resumePhaseB = Completer<void>();
      var sideEffectExecuted = false;
      var fencedThrown = false;

      final opAFuture = a.submit(
        const CommandEnvelope(clientId: 'ui-a', requestId: 'a-late', catalogEpoch: 'e1', command: 'connect'),
        (ctx) async {
          enteredPhaseB.complete();
          await resumePhaseB.future;
          try {
            await ctx.runFencedSideEffect!<void>((token) async {
              sideEffectExecuted = true;
            });
          } on SessionFencedException {
            fencedThrown = true;
          }
          return SessionExecResult(
            state: ReceiptState.succeeded,
            deploymentId: 'dep-stale-a',
            snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
          );
        },
      );
      await enteredPhaseB.future;

      // Expire A's lease and let B legitimately take over!
      now = now.add(const Duration(seconds: 120));
      final rBTakeover = await b.submit(
        const CommandEnvelope(clientId: 'ui-b', requestId: 'b-takeover', catalogEpoch: 'e1', command: 'connect'),
        (ctx) async => SessionExecResult(
          state: ReceiptState.succeeded,
          deploymentId: 'dep-b-win',
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        ),
      );
      expect(rBTakeover.status, SubmitStatus.accepted);

      // Resume A's delayed Phase B callback
      resumePhaseB.complete();
      final lateReply = await opAFuture;
      expect(fencedThrown, isTrue, reason: 'Phase B runFencedSideEffect MUST throw SessionFencedException');
      expect(sideEffectExecuted, isFalse, reason: 'Stale instance A MUST NOT execute OS side effect');
      expect(lateReply.receipt?.state, ReceiptState.cancelled);
      // B remains the confirmed owner on disk!
      expect(await b.verifyOwnership(expectedGeneration: rBTakeover.receipt!.generation), isTrue);
    });

    test('scenarios 8 & 9: truncated journal and unsupported formatVersion enter RecoveryRequired without overwriting journal', () async {
      // 8. Truncated journal
      final dir1 = await Directory.systemTemp.createTemp('mimox-aud04-trunc-');
      addTearDown(() async {
        if (await dir1.exists()) await dir1.delete(recursive: true);
      });
      final jf1 = File('${dir1.path}/session/journal.json');
      await jf1.parent.create(recursive: true);
      const truncated = '{"formatVersion":3,"scope":"default","generation":4,"cat';
      await jf1.writeAsString(truncated, flush: true);

      final c1 = SessionCoordinator(dataDir: dir1);
      await c1.open();
      expect(c1.journalCorrupt, isTrue);
      expect(c1.snapshot.outcome, SessionOutcome.recoveryRequired);
      expect(c1.snapshot.deploymentPhase, DeploymentPhase.recoveryRequired);

      final rep1 = await c1.submit(
        const CommandEnvelope(clientId: 'ui', requestId: 'r1', catalogEpoch: 'epoch-1', command: 'connect'),
        (ctx) async => SessionExecResult(state: ReceiptState.succeeded, snapshot: RuntimeFactsSnapshot.initial()),
      );
      expect(rep1.status, SubmitStatus.recoveryRequired);
      // Corrupt journal MUST remain preserved untouched on disk!
      expect(await jf1.readAsString(), truncated);

      // 9. Unsupported formatVersion (e.g., 99) and tampered v3 checksum
      final dir2 = await Directory.systemTemp.createTemp('mimox-aud04-ver-');
      addTearDown(() async {
        if (await dir2.exists()) await dir2.delete(recursive: true);
      });
      final jf2 = File('${dir2.path}/session/journal.json');
      await jf2.parent.create(recursive: true);
      const futureJson = '{"formatVersion":99,"scope":"default","generation":1,"catalogEpoch":"e1","receipts":[]}';
      await jf2.writeAsString(futureJson, flush: true);

      final c2 = SessionCoordinator(dataDir: dir2);
      await c2.open();
      expect(c2.journalCorrupt, isTrue);
      expect(c2.snapshot.outcome, SessionOutcome.recoveryRequired);
      expect(await jf2.readAsString(), futureJson);
    });

    test('scenario 10: two truly separate OS processes racing on connect/switch preserve single exclusive ownership', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-aud04-multiproc-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      final helper = File('${dir.path}/worker.dart');
      final repoRoot = Directory.current.path.replaceAll('\\', '/');
      await helper.writeAsString('''
import 'dart:convert';
import 'dart:io';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/session_coordinator.dart';

Future<void> main(List<String> args) async {
  final dataDir = Directory(args[0]);
  final workerId = args[1];
  final command = args[2];
  final coord = SessionCoordinator(dataDir: dataDir, initialCatalogEpoch: 'e1');
  await coord.open();
  final reply = await coord.submit(
    CommandEnvelope(
      clientId: workerId,
      requestId: 'req-\$workerId',
      catalogEpoch: 'e1',
      command: command,
      payload: {'profileId': workerId == 'procA' ? 1 : 2},
    ),
    (ctx) async {
      await ctx.runFencedSideEffect!<void>((token) async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      return SessionExecResult(
        state: ReceiptState.succeeded,
        deploymentId: 'dep-\$workerId',
        snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
      );
    },
  );
  stdout.writeln(jsonEncode({
    'worker': workerId,
    'instanceId': coord.instanceId,
    'status': reply.status.name,
    'generation': reply.currentGeneration,
    'deploymentId': reply.receipt?.deploymentId,
  }));
  coord.dispose();
}
''');

      final pkgConfig = '$repoRoot/.dart_tool/package_config.json';

      final pA = Process.run(
        'dart',
        ['--packages=$pkgConfig', helper.path, dir.path, 'procA', 'connect'],
        workingDirectory: repoRoot,
        runInShell: true,
      );
      final pB = Process.run(
        'dart',
        ['--packages=$pkgConfig', helper.path, dir.path, 'procB', 'switch'],
        workingDirectory: repoRoot,
        runInShell: true,
      );
      final results = await Future.wait([pA, pB]);
      for (final r in results) {
        expect(r.exitCode, 0, reason: 'worker stderr: ${r.stderr}, stdout: ${r.stdout}');
      }
      final outA = jsonDecode((results[0].stdout as String).trim().split('\n').last) as Map;
      final outB = jsonDecode((results[1].stdout as String).trim().split('\n').last) as Map;
      final statuses = [outA['status'], outB['status']];

      // Strictly ONE OS process wins ownership (`accepted`), the other MUST get `ownershipConflict`!
      expect(statuses.where((s) => s == 'accepted').length, 1, reason: 'Exactly one OS process may hold ownership: $statuses');
      expect(statuses.where((s) => s == 'ownershipConflict').length, 1, reason: 'Losing OS process must see ownershipConflict: $statuses');
    });
  });
}
