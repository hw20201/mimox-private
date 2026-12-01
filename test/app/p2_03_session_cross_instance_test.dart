import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/session_coordinator.dart';

void main() {
  test('P2-03: two Dart instances concurrently deploying cannot both acquire takeover', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p203-race-');
    addTearDown(() => dir.delete(recursive: true));

    final instA = SessionCoordinator(dataDir: dir);
    final instB = SessionCoordinator(dataDir: dir);
    await instA.open();
    await instB.open();

    var sideEffects = 0;
    final gate = Completer<void>();

    final fA = instA.submit(
      const CommandEnvelope(
        clientId: 'ui-A',
        requestId: 'req-A1',
        catalogEpoch: 'epoch-1',
        command: 'connect',
        payload: {'profileId': 1},
      ),
      (ctx) async {
        sideEffects++;
        await gate.future;
        return SessionExecResult(
          state: ReceiptState.succeeded,
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
          deploymentId: 'dep-A',
        );
      },
    );

    // Give A a tick to claim the durable lock/lease, then B races to deploy simultaneously.
    await Future<void>.delayed(const Duration(milliseconds: 25));
    final replyB = await instB.submit(
      const CommandEnvelope(
        clientId: 'ui-B',
        requestId: 'req-B1',
        catalogEpoch: 'epoch-1',
        command: 'connect',
        payload: {'profileId': 2},
      ),
      (ctx) async {
        sideEffects++;
        return SessionExecResult(
          state: ReceiptState.succeeded,
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
          deploymentId: 'dep-B',
        );
      },
    );

    expect(replyB.status, SubmitStatus.ownershipConflict);
    expect(sideEffects, 1, reason: 'second instance must NOT execute side effects while first owns session');

    gate.complete();
    final replyA = await fA;
    expect(replyA.status, SubmitStatus.accepted);
    expect(replyA.receipt?.deploymentId, 'dep-A');
    expect(await instA.verifyOwnership(), isTrue);
    expect(await instB.verifyOwnership(), isFalse);
  });

  test('P2-03: forced takeover by Session B fences in-flight Session A delayed callback', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p203-takeover-');
    addTearDown(() => dir.delete(recursive: true));

    final instA = SessionCoordinator(dataDir: dir);
    final instB = SessionCoordinator(dataDir: dir);

    final aEntered = Completer<void>();
    final aRelease = Completer<void>();
    var aSawFencedSync = false;
    var aSawOwnershipLostDisk = false;

    final fA = instA.submit(
      const CommandEnvelope(
        clientId: 'ui-A',
        requestId: 'req-A1',
        catalogEpoch: 'epoch-1',
        command: 'connect',
        payload: {'profileId': 1},
      ),
      (ctx) async {
        aEntered.complete();
        await aRelease.future;
        aSawFencedSync = ctx.isFenced();
        aSawOwnershipLostDisk = !(await ctx.verifyOwnership!());
        return SessionExecResult(
          state: ReceiptState.succeeded,
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
          deploymentId: 'dep-A-stale',
        );
      },
    );

    await aEntered.future;

    // Session B forcibly takes over while Session A is still in-flight!
    final replyB = await instB.submit(
      const CommandEnvelope(
        clientId: 'ui-B',
        requestId: 'req-B-takeover',
        catalogEpoch: 'epoch-1',
        command: 'connect',
        payload: {'profileId': 2, 'forceTakeover': true},
      ),
      (ctx) async => SessionExecResult(
        state: ReceiptState.succeeded,
        snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        deploymentId: 'dep-B-winner',
      ),
    );
    expect(replyB.status, SubmitStatus.accepted);
    expect(replyB.receipt?.deploymentId, 'dep-B-winner');

    // Now Session A's delayed callback returns!
    aRelease.complete();
    final replyA = await fA;

    expect(aSawFencedSync, isTrue);
    expect(aSawOwnershipLostDisk, isTrue);
    expect(replyA.receipt?.state, ReceiptState.cancelled);

    // Durable journal on disk MUST still belong to Session B with dep-B-winner!
    final verifier = SessionCoordinator(dataDir: dir);
    await verifier.open();
    expect(verifier.inspect().snapshot.confirmedDeploymentId, 'dep-B-winner');
    expect(verifier.activeOwnerInstanceId, instB.instanceId);
  });

  test('P2-03: Session A cannot release Session B after B took over; expired lease allows takeover', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p203-release-');
    addTearDown(() => dir.delete(recursive: true));

    var clock = DateTime.utc(2026, 12, 1, 12, 0, 0);
    final instA = SessionCoordinator(
      dataDir: dir,
      leaseDuration: const Duration(seconds: 30),
      now: () => clock,
    );
    final instB = SessionCoordinator(
      dataDir: dir,
      leaseDuration: const Duration(seconds: 30),
      now: () => clock,
    );

    // A connects, then cleanly disconnects
    await instA.submit(
      const CommandEnvelope(clientId: 'a', requestId: 'r1', catalogEpoch: 'epoch-1', command: 'connect'),
      (_) async => SessionExecResult(
        state: ReceiptState.succeeded,
        snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        deploymentId: 'dep-A1',
      ),
    );
    final discA = await instA.submit(
      const CommandEnvelope(clientId: 'a', requestId: 'r2', catalogEpoch: 'epoch-1', command: 'disconnect'),
      (_) async => SessionExecResult(
        state: ReceiptState.succeeded,
        snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.idle),
        deploymentId: null,
      ),
    );
    expect(discA.status, SubmitStatus.accepted);

    // B now acquires cleanly
    final connB = await instB.submit(
      const CommandEnvelope(clientId: 'b', requestId: 'r3', catalogEpoch: 'epoch-1', command: 'connect'),
      (_) async => SessionExecResult(
        state: ReceiptState.succeeded,
        snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        deploymentId: 'dep-B1',
      ),
    );
    expect(connB.status, SubmitStatus.accepted);

    // A attempts to disconnect/release B's active session -> MUST be rejected!
    var staleReleaseRan = false;
    final badDiscA = await instA.submit(
      const CommandEnvelope(clientId: 'a', requestId: 'r4', catalogEpoch: 'epoch-1', command: 'disconnect'),
      (_) async {
        staleReleaseRan = true;
        return SessionExecResult(
          state: ReceiptState.succeeded,
          snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.idle),
        );
      },
    );
    expect(badDiscA.status, SubmitStatus.ownershipConflict);
    expect(staleReleaseRan, isFalse);
    expect(await instB.verifyOwnership(), isTrue);

    // Advance clock past B's 30s lease without renewal -> A can now cleanly take over!
    clock = clock.add(const Duration(seconds: 45));
    final connA2 = await instA.submit(
      const CommandEnvelope(clientId: 'a', requestId: 'r5', catalogEpoch: 'epoch-1', command: 'connect'),
      (_) async => SessionExecResult(
        state: ReceiptState.succeeded,
        snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
        deploymentId: 'dep-A2',
      ),
    );
    expect(connA2.status, SubmitStatus.accepted);
    expect(await instA.verifyOwnership(), isTrue);
    expect(await instB.verifyOwnership(), isFalse);
  });
}
