import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'runtime_facts.dart';

/// Protocol version negotiated via [SessionCoordinator.hello] (runtime-contract §2).
const sessionProtocolMajor = 1;
const sessionProtocolMinor = 0;

/// Negotiated capabilities exposed by the user-mode session coordinator.
class SessionHello {
  const SessionHello({
    required this.protocolMajor,
    required this.protocolMinor,
    required this.instanceId,
    required this.capabilities,
    required this.allowedCommands,
    required this.maxMessageBytes,
  });

  final int protocolMajor;
  final int protocolMinor;
  final String instanceId;
  final Set<String> capabilities;
  final Set<String> allowedCommands;
  final int maxMessageBytes;
}

/// Cursor uniquely identifying a position in a coordinator instance's event stream.
class SessionCursor {
  const SessionCursor({required this.instanceId, required this.eventSeq});
  final String instanceId;
  final int eventSeq;

  Map<String, Object?> toJson() => {'instanceId': instanceId, 'eventSeq': eventSeq};
}

/// Control-plane event emitted by [SessionCoordinator] (bounded, recoverable via Inspect).
class SessionEvent {
  const SessionEvent({
    required this.instanceId,
    required this.eventSeq,
    required this.generation,
    required this.kind,
    required this.snapshot,
    this.operationId,
    this.receipt,
  });

  final String instanceId;
  final int eventSeq;
  final int generation;

  /// 'accepted' | 'committed' | 'failed' | 'revoked' | 'recovered' | 'epoch_changed'
  final String kind;
  final RuntimeFactsSnapshot snapshot;
  final String? operationId;
  final CommandReceipt? receipt;
}

/// Result of [SessionCoordinator.watch].
class WatchBatch {
  const WatchBatch({
    required this.snapshotRequired,
    required this.events,
    required this.cursor,
  });

  final bool snapshotRequired;
  final List<SessionEvent> events;
  final SessionCursor cursor;
}

/// Atomic state view returned by [SessionCoordinator.inspect] (runtime-contract §2).
class SessionInspect {
  const SessionInspect({
    required this.catalogEpoch,
    required this.instanceId,
    required this.generation,
    required this.cursor,
    required this.snapshot,
    this.activeOperationId,
    this.pendingRecovery,
  });

  final String catalogEpoch;
  final String instanceId;
  final int generation;
  final SessionCursor cursor;
  final RuntimeFactsSnapshot snapshot;
  final String? activeOperationId;
  final PendingJournalEntry? pendingRecovery;
}

/// Command submission envelope (runtime-contract §2).
class CommandEnvelope {
  const CommandEnvelope({
    required this.clientId,
    required this.requestId,
    required this.catalogEpoch,
    required this.command,
    this.expectedGeneration,
    this.payload = const {},
    this.strictRollback = false,
  });

  final String clientId;
  final String requestId;
  final String catalogEpoch;
  final int? expectedGeneration;

  /// 'connect' | 'switch' | 'reload' | 'disconnect' | 'revoke' | 'select'
  final String command;
  final Map<String, Object?> payload;

  /// When true, a takeover failure rolls back the entire deployment instead of
  /// preserving partial local-proxy availability (runtime-contract §3).
  final bool strictRollback;

  /// Canonical SHA-256 digest of command + payload (excludes transport metadata).
  String get canonicalDigest {
    final normalized = _canonicalize({
      'command': command,
      'payload': payload,
      'strictRollback': strictRollback,
    });
    return sha256.convert(utf8.encode(jsonEncode(normalized))).toString();
  }
}

/// Outcome of [SessionCoordinator.submit] before/after execution.
enum SubmitStatus {
  accepted,
  deduplicated,
  idConflict,
  staleGeneration,
  epochMismatch,
  rejected,
}

/// Lifecycle state of an accepted command receipt.
enum ReceiptState {
  accepted,
  succeeded,
  degraded,
  failed,
  cancelled,
}

/// Durable command receipt persisted in the session journal (separate from catalog DB).
class CommandReceipt {
  const CommandReceipt({
    required this.clientId,
    required this.requestId,
    required this.catalogEpoch,
    required this.command,
    required this.requestDigest,
    required this.generation,
    required this.operationId,
    required this.state,
    required this.outcome,
    this.deploymentId,
    this.previousDeploymentId,
    this.rollback,
    this.errors = const [],
    required this.createdAtMs,
    this.completedAtMs,
  });

  final String clientId;
  final String requestId;
  final String catalogEpoch;
  final String command;
  final String requestDigest;
  final int generation;
  final String operationId;
  final ReceiptState state;
  final SessionOutcome outcome;
  final String? deploymentId;
  final String? previousDeploymentId;
  final RollbackEvidence? rollback;
  final List<StructuredRuntimeError> errors;
  final int createdAtMs;
  final int? completedAtMs;

  bool get isTerminal => state != ReceiptState.accepted;

  CommandReceipt copyWith({
    ReceiptState? state,
    SessionOutcome? outcome,
    String? deploymentId,
    String? previousDeploymentId,
    RollbackEvidence? rollback,
    List<StructuredRuntimeError>? errors,
    int? completedAtMs,
  }) =>
      CommandReceipt(
        clientId: clientId,
        requestId: requestId,
        catalogEpoch: catalogEpoch,
        command: command,
        requestDigest: requestDigest,
        generation: generation,
        operationId: operationId,
        state: state ?? this.state,
        outcome: outcome ?? this.outcome,
        deploymentId: deploymentId ?? this.deploymentId,
        previousDeploymentId: previousDeploymentId ?? this.previousDeploymentId,
        rollback: rollback ?? this.rollback,
        errors: errors ?? this.errors,
        createdAtMs: createdAtMs,
        completedAtMs: completedAtMs ?? this.completedAtMs,
      );

  Map<String, Object?> toJson() => {
        'clientId': clientId,
        'requestId': requestId,
        'catalogEpoch': catalogEpoch,
        'command': command,
        'requestDigest': requestDigest,
        'generation': generation,
        'operationId': operationId,
        'state': state.name,
        'outcome': outcome.name,
        if (deploymentId != null) 'deploymentId': deploymentId,
        if (previousDeploymentId != null) 'previousDeploymentId': previousDeploymentId,
        if (rollback != null) 'rollback': rollback!.toJson(),
        if (errors.isNotEmpty) 'errors': [for (final e in errors) e.toJson()],
        'createdAtMs': createdAtMs,
        if (completedAtMs != null) 'completedAtMs': completedAtMs,
      };

  factory CommandReceipt.fromJson(Map<String, Object?> json) {
    final rawErrs = json['errors'];
    final rawRb = json['rollback'];
    return CommandReceipt(
      clientId: '${json['clientId'] ?? ''}',
      requestId: '${json['requestId'] ?? ''}',
      catalogEpoch: '${json['catalogEpoch'] ?? ''}',
      command: '${json['command'] ?? ''}',
      requestDigest: '${json['requestDigest'] ?? ''}',
      generation: (json['generation'] as num?)?.toInt() ?? 0,
      operationId: '${json['operationId'] ?? ''}',
      state: ReceiptState.values.firstWhere(
        (s) => s.name == json['state'],
        orElse: () => ReceiptState.failed,
      ),
      outcome: SessionOutcome.values.firstWhere(
        (o) => o.name == json['outcome'],
        orElse: () => SessionOutcome.degraded,
      ),
      deploymentId: json['deploymentId'] as String?,
      previousDeploymentId: json['previousDeploymentId'] as String?,
      rollback: rawRb is Map
          ? RollbackEvidence(
              attempted: rawRb['attempted'] == true,
              succeeded: rawRb['succeeded'] == true,
              targetDeploymentId: rawRb['targetDeploymentId'] as String?,
              targetProfileId: (rawRb['targetProfileId'] as num?)?.toInt(),
              error: rawRb['error'] as String?,
              coreStillRunning: rawRb['coreStillRunning'] == true,
            )
          : null,
      errors: rawErrs is List
          ? [
              for (final e in rawErrs)
                if (e is Map)
                  StructuredRuntimeError(
                    stage: '${e['stage'] ?? 'unknown'}',
                    resource: '${e['resource'] ?? 'unknown'}',
                    code: '${e['code'] ?? 'UNKNOWN'}',
                    message: '${e['message'] ?? ''}',
                    retryable: e['retryable'] == true,
                    userAction: e['userAction'] as String?,
                  ),
            ]
          : const [],
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      completedAtMs: (json['completedAtMs'] as num?)?.toInt(),
    );
  }
}

/// Write-ahead pending operation entry persisted before OS/core side effects
/// (runtime-contract §4).
class PendingJournalEntry {
  const PendingJournalEntry({
    required this.operationId,
    required this.command,
    required this.step,
    required this.ownerInstanceId,
    required this.generation,
    this.beforeDeploymentId,
    this.desiredProfileId,
    required this.startedAtMs,
  });

  final String operationId;
  final String command;
  final String step;
  final String ownerInstanceId;
  final int generation;
  final String? beforeDeploymentId;
  final int? desiredProfileId;
  final int startedAtMs;

  Map<String, Object?> toJson() => {
        'operationId': operationId,
        'command': command,
        'step': step,
        'ownerInstanceId': ownerInstanceId,
        'generation': generation,
        if (beforeDeploymentId != null) 'beforeDeploymentId': beforeDeploymentId,
        if (desiredProfileId != null) 'desiredProfileId': desiredProfileId,
        'startedAtMs': startedAtMs,
      };

  factory PendingJournalEntry.fromJson(Map<String, Object?> json) => PendingJournalEntry(
        operationId: '${json['operationId'] ?? ''}',
        command: '${json['command'] ?? ''}',
        step: '${json['step'] ?? ''}',
        ownerInstanceId: '${json['ownerInstanceId'] ?? ''}',
        generation: (json['generation'] as num?)?.toInt() ?? 0,
        beforeDeploymentId: json['beforeDeploymentId'] as String?,
        desiredProfileId: (json['desiredProfileId'] as num?)?.toInt(),
        startedAtMs: (json['startedAtMs'] as num?)?.toInt() ?? 0,
      );
}

/// Result returned by [SessionCoordinator.submit].
class SubmitReply {
  const SubmitReply({
    required this.status,
    this.receipt,
    this.currentGeneration,
    this.currentEpoch,
    this.error,
  });

  final SubmitStatus status;
  final CommandReceipt? receipt;
  final int? currentGeneration;
  final String? currentEpoch;
  final String? error;

  bool get accepted => status == SubmitStatus.accepted || status == SubmitStatus.deduplicated;
}

/// Context passed into an executed session action so it can check fencing.
class SessionExecContext {
  const SessionExecContext({
    required this.instanceId,
    required this.generation,
    required this.operationId,
    required this.isFenced,
  });

  final String instanceId;
  final int generation;
  final String operationId;

  /// Returns true if a newer generation or emergency revoke superseded this op.
  final bool Function() isFenced;
}

/// Result returned by the side-effect executor to [SessionCoordinator].
class SessionExecResult {
  const SessionExecResult({
    required this.state,
    required this.snapshot,
    this.deploymentId,
    this.rollback,
    this.errors = const [],
  });

  final ReceiptState state;
  final RuntimeFactsSnapshot snapshot;
  final String? deploymentId;
  final RollbackEvidence? rollback;
  final List<StructuredRuntimeError> errors;
}

/// Single-writer user-mode session coordinator with:
/// - Durable separate WAL/receipt journal (survives process restarts)
/// - Idempotent command deduplication & conflict detection (`IdConflict`)
/// - Optimistic CAS generation & catalog-epoch fencing (`StaleGeneration`, `EpochMismatch`)
/// - Instance-scoped monotonic event stream with gap detection (`SnapshotRequired`)
/// - Emergency `revoke` / `disconnect` fencing so late callbacks cannot resurrect stopped resources
///
/// Implements M3 / runtime-contract §1–§4 / R4.
class SessionCoordinator {
  SessionCoordinator({
    required Directory dataDir,
    this.scope = 'default',
    String initialCatalogEpoch = 'epoch-1',
    this.maxEventBuffer = 256,
    this.maxRetainedReceipts = 128,
  })  : _journalFile = File('${dataDir.path}${Platform.pathSeparator}session${Platform.pathSeparator}journal.json'),
        _catalogEpoch = initialCatalogEpoch,
        instanceId = _newInstanceId();

  final File _journalFile;
  final String scope;
  final int maxEventBuffer;
  final int maxRetainedReceipts;

  /// Unique ID generated on every coordinator startup (runtime-contract §2).
  final String instanceId;

  static const _allowedCommands = {'connect', 'switch', 'reload', 'disconnect', 'revoke', 'select'};

  String _catalogEpoch;
  int _generation = 0;
  int _eventSeq = 0;
  int _opSeq = 0;
  String? _activeOperationId;
  String? _confirmedDeploymentId;
  PendingJournalEntry? _pendingRecovery;
  RuntimeFactsSnapshot _snapshot = RuntimeFactsSnapshot.initial();

  final _receipts = <String, CommandReceipt>{};
  final _receiptOrder = <String>[];
  final _events = <SessionEvent>[];
  Future<void> _serialTail = Future<void>.value();
  bool _loaded = false;

  String get catalogEpoch => _catalogEpoch;
  int get generation => _generation;
  int get eventSeq => _eventSeq;
  RuntimeFactsSnapshot get snapshot => _snapshot;
  PendingJournalEntry? get pendingRecovery => _pendingRecovery;

  /// Opens and loads the durable session journal; detects any uncommitted
  /// pending operation from a prior crashed instance (runtime-contract §4).
  Future<void> open() async {
    if (_loaded) return;
    _loaded = true;
    if (!await _journalFile.exists()) return;
    try {
      final raw = jsonDecode(await _journalFile.readAsString());
      if (raw is! Map) return;
      _generation = (raw['generation'] as num?)?.toInt() ?? 0;
      if (raw['catalogEpoch'] is String && (raw['catalogEpoch'] as String).isNotEmpty) {
        _catalogEpoch = raw['catalogEpoch'] as String;
      }
      _confirmedDeploymentId = raw['confirmedDeploymentId'] as String?;
      final rawReceipts = raw['receipts'];
      if (rawReceipts is List) {
        for (final item in rawReceipts) {
          if (item is Map) {
            final rec = CommandReceipt.fromJson(Map<String, Object?>.from(item));
            final key = _dedupKey(rec.clientId, rec.requestId, rec.catalogEpoch);
            _receipts[key] = rec;
            _receiptOrder.add(key);
          }
        }
      }
      final rawPending = raw['pendingOp'];
      if (rawPending is Map) {
        _pendingRecovery = PendingJournalEntry.fromJson(Map<String, Object?>.from(rawPending));
        // Crash occurred before commit: mark Recovering until explicitly reconciled!
        _snapshot = _snapshot.copyWith(
          outcome: SessionOutcome.recovering,
          generation: _generation,
          catalogEpoch: _catalogEpoch,
          confirmedDeploymentId: _confirmedDeploymentId,
          activeOperationId: _pendingRecovery!.operationId,
        );
      } else {
        _snapshot = _snapshot.copyWith(
          generation: _generation,
          catalogEpoch: _catalogEpoch,
          confirmedDeploymentId: _confirmedDeploymentId,
        );
      }
    } catch (_) {
      // Corrupt journal: fail safe to unknown/degraded recovery state.
      _snapshot = _snapshot.copyWith(outcome: SessionOutcome.degraded);
    }
  }

  /// Protocol handshake (runtime-contract §2).
  SessionHello hello() => SessionHello(
        protocolMajor: sessionProtocolMajor,
        protocolMinor: sessionProtocolMinor,
        instanceId: instanceId,
        capabilities: const {
          'exactRollback',
          'sysproxyReconcile',
          'durableJournal',
          'idempotency',
          'watchCursor',
        },
        allowedCommands: _allowedCommands,
        maxMessageBytes: 1 << 20,
      );

  /// Atomic snapshot + cursor read (runtime-contract §2).
  SessionInspect inspect() => SessionInspect(
        catalogEpoch: _catalogEpoch,
        instanceId: instanceId,
        generation: _generation,
        cursor: SessionCursor(instanceId: instanceId, eventSeq: _eventSeq),
        snapshot: _snapshot,
        activeOperationId: _activeOperationId,
        pendingRecovery: _pendingRecovery,
      );

  /// Reads events strictly after [after]; signals [WatchBatch.snapshotRequired]
  /// if [after] came from another instance or fell off the bounded buffer (R4).
  WatchBatch watch(SessionCursor after) {
    final cur = SessionCursor(instanceId: instanceId, eventSeq: _eventSeq);
    if (after.instanceId != instanceId) {
      return WatchBatch(snapshotRequired: true, events: const [], cursor: cur);
    }
    if (after.eventSeq > _eventSeq) {
      return WatchBatch(snapshotRequired: true, events: const [], cursor: cur);
    }
    if (after.eventSeq == _eventSeq) {
      return WatchBatch(snapshotRequired: false, events: const [], cursor: cur);
    }
    if (_events.isEmpty || after.eventSeq < _events.first.eventSeq - 1) {
      return WatchBatch(snapshotRequired: true, events: const [], cursor: cur);
    }
    final batch = [for (final e in _events) if (e.eventSeq > after.eventSeq) e];
    return WatchBatch(snapshotRequired: false, events: batch, cursor: cur);
  }

  /// Looks up a previously accepted receipt by `(clientId, requestId, catalogEpoch)`.
  CommandReceipt? getResult(String clientId, String requestId, {String? catalogEpoch}) =>
      _receipts[_dedupKey(clientId, requestId, catalogEpoch ?? _catalogEpoch)];

  /// Verifies whether an incoming asynchronous ACK/callback still belongs to
  /// this coordinator instance and active generation (R4).
  bool acceptCallback({required String fromInstanceId, required int fromGeneration}) =>
      fromInstanceId == instanceId && fromGeneration == _generation;

  /// Resolves an interrupted pending operation after startup inspection (runtime-contract §4).
  Future<void> completeStartupRecovery(RuntimeFactsSnapshot reconciledSnapshot, {String? confirmedDeploymentId}) async {
    await open();
    _pendingRecovery = null;
    _confirmedDeploymentId = confirmedDeploymentId;
    _snapshot = reconciledSnapshot.copyWith(
      generation: _generation,
      catalogEpoch: _catalogEpoch,
      confirmedDeploymentId: confirmedDeploymentId,
      clearConfirmed: confirmedDeploymentId == null,
      clearOperation: true,
    );
    await _persistJournal(pendingOp: null);
    _emitEvent('recovered');
  }

  /// Advances the catalog epoch (e.g. after backup restore), invalidating all
  /// pre-restore commands and clearing any confirmed deployment pointer (R4 / DATA-07).
  Future<void> advanceCatalogEpoch(String newEpoch) async {
    await open();
    _catalogEpoch = newEpoch;
    _generation++;
    _confirmedDeploymentId = null;
    _pendingRecovery = null;
    _snapshot = _snapshot.copyWith(
      catalogEpoch: newEpoch,
      generation: _generation,
      clearConfirmed: true,
      clearOperation: true,
    );
    await _persistJournal(pendingOp: null);
    _emitEvent('epoch_changed');
  }

  /// Submits a state-changing command through the single-writer serial loop (R4).
  ///
  /// Ordering per runtime-contract §2:
  /// 1. Validate envelope command & catalogEpoch.
  /// 2. Check idempotency key `(scope, clientId, requestId, catalogEpoch)`:
  ///    - Same digest -> return original receipt (`deduplicated`), ZERO duplicate side effects!
  ///    - Different digest -> return `idConflict`!
  /// 3. For new requests only, check `expectedGeneration` CAS (bypassed for emergency `revoke`).
  /// 4. Persist `pendingOp` + `accepted` receipt with incremented `generation` BEFORE executing.
  /// 5. Execute and atomically commit terminal receipt + active pointer.
  Future<SubmitReply> submit(
    CommandEnvelope envelope,
    Future<SessionExecResult> Function(SessionExecContext ctx) execute,
  ) {
    final completer = Completer<SubmitReply>();
    final run = _serialTail.then((_) async {
      try {
        final reply = await _handleSubmit(envelope, execute);
        completer.complete(reply);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _serialTail = run.catchError((_) {});
    return completer.future;
  }

  /// Emergency system revocation (independent of client CAS, runtime-contract §2):
  /// immediately bumps generation to fence any in-flight start/switch callback
  /// and runs cleanup.
  Future<SubmitReply> revoke({
    required String clientId,
    required String requestId,
    required Future<SessionExecResult> Function(SessionExecContext ctx) cleanup,
  }) {
    // Fence immediately before entering serial loop so an in-flight start sees isFenced() == true.
    _generation++;
    return submit(
      CommandEnvelope(
        clientId: clientId,
        requestId: requestId,
        catalogEpoch: _catalogEpoch,
        command: 'revoke',
      ),
      cleanup,
    );
  }

  Future<SubmitReply> _handleSubmit(
    CommandEnvelope env,
    Future<SessionExecResult> Function(SessionExecContext ctx) execute,
  ) async {
    await open();

    if (!_allowedCommands.contains(env.command) || env.clientId.trim().isEmpty || env.requestId.trim().isEmpty) {
      return SubmitReply(
        status: SubmitStatus.rejected,
        currentGeneration: _generation,
        currentEpoch: _catalogEpoch,
        error: 'invalid command envelope',
      );
    }

    if (env.catalogEpoch != _catalogEpoch) {
      return SubmitReply(
        status: SubmitStatus.epochMismatch,
        currentGeneration: _generation,
        currentEpoch: _catalogEpoch,
        error: 'catalog epoch mismatch: expected $_catalogEpoch, got ${env.catalogEpoch}',
      );
    }

    // Step 2: Check idempotency BEFORE checking expectedGeneration or dynamic state!
    final digest = env.canonicalDigest;
    final key = _dedupKey(env.clientId, env.requestId, env.catalogEpoch);
    final existing = _receipts[key];
    if (existing != null) {
      if (existing.requestDigest == digest) {
        return SubmitReply(
          status: SubmitStatus.deduplicated,
          receipt: existing,
          currentGeneration: _generation,
          currentEpoch: _catalogEpoch,
        );
      }
      return SubmitReply(
        status: SubmitStatus.idConflict,
        receipt: existing,
        currentGeneration: _generation,
        currentEpoch: _catalogEpoch,
        error: 'requestId ${env.requestId} reused with different payload',
      );
    }

    // Step 3: CAS check on expectedGeneration (emergency revoke bypasses client CAS).
    if (env.command != 'revoke' && env.expectedGeneration != null && env.expectedGeneration != _generation) {
      return SubmitReply(
        status: SubmitStatus.staleGeneration,
        currentGeneration: _generation,
        currentEpoch: _catalogEpoch,
        error: 'stale generation: expected $_generation, got ${env.expectedGeneration}',
      );
    }

    // Step 4: Increment persisted generation, record write-ahead pending op & accepted receipt.
    final gen = ++_generation;
    final opId = 'op-$instanceId-${++_opSeq}';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final prevDeploy = _confirmedDeploymentId;
    final desiredProfile = env.payload['profileId'] is int ? env.payload['profileId'] as int : null;

    var receipt = CommandReceipt(
      clientId: env.clientId,
      requestId: env.requestId,
      catalogEpoch: env.catalogEpoch,
      command: env.command,
      requestDigest: digest,
      generation: gen,
      operationId: opId,
      state: ReceiptState.accepted,
      outcome: SessionOutcome.recovering,
      previousDeploymentId: prevDeploy,
      createdAtMs: nowMs,
    );
    _storeReceipt(key, receipt);
    _activeOperationId = opId;

    final pending = PendingJournalEntry(
      operationId: opId,
      command: env.command,
      step: 'executing',
      ownerInstanceId: instanceId,
      generation: gen,
      beforeDeploymentId: prevDeploy,
      desiredProfileId: desiredProfile,
      startedAtMs: nowMs,
    );
    await _persistJournal(pendingOp: pending);
    _emitEvent('accepted', operationId: opId, receipt: receipt);

    // Step 5: Execute side effects with generation fencing.
    final ctx = SessionExecContext(
      instanceId: instanceId,
      generation: gen,
      operationId: opId,
      isFenced: () => _generation != gen,
    );

    SessionExecResult result;
    try {
      result = await execute(ctx);
    } catch (e) {
      result = SessionExecResult(
        state: ReceiptState.failed,
        snapshot: _snapshot.copyWith(
          outcome: SessionOutcome.degraded,
          generation: gen,
          errors: [
            StructuredRuntimeError(
              stage: env.command,
              resource: 'session',
              code: 'EXECUTION_EXCEPTION',
              message: '$e',
            ),
          ],
          clearOperation: true,
        ),
        errors: [
          StructuredRuntimeError(
            stage: env.command,
            resource: 'session',
            code: 'EXECUTION_EXCEPTION',
            message: '$e',
          ),
        ],
      );
    }

    // Step 6: Fence check — if revoked/superseded during execution, never resurrect!
    if (ctx.isFenced()) {
      receipt = receipt.copyWith(
        state: ReceiptState.cancelled,
        outcome: _snapshot.outcome,
        completedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      _storeReceipt(key, receipt);
      await _persistJournal(pendingOp: null);
      return SubmitReply(
        status: SubmitStatus.accepted,
        receipt: receipt,
        currentGeneration: _generation,
        currentEpoch: _catalogEpoch,
      );
    }

    // Step 7: Atomically commit terminal receipt + active deployment pointer + clear pendingOp.
    final doneMs = DateTime.now().millisecondsSinceEpoch;
    receipt = receipt.copyWith(
      state: result.state,
      outcome: result.snapshot.outcome,
      deploymentId: result.deploymentId,
      rollback: result.rollback,
      errors: result.errors,
      completedAtMs: doneMs,
    );
    _storeReceipt(key, receipt);
    _activeOperationId = null;
    _pendingRecovery = null;
    _confirmedDeploymentId = result.deploymentId;
    _snapshot = result.snapshot.copyWith(
      generation: _generation,
      catalogEpoch: _catalogEpoch,
      confirmedDeploymentId: result.deploymentId,
      clearConfirmed: result.deploymentId == null,
      clearOperation: true,
    );
    await _persistJournal(pendingOp: null);
    _emitEvent(
      env.command == 'revoke'
          ? 'revoked'
          : (result.state == ReceiptState.failed ? 'failed' : 'committed'),
      operationId: opId,
      receipt: receipt,
    );

    return SubmitReply(
      status: SubmitStatus.accepted,
      receipt: receipt,
      currentGeneration: _generation,
      currentEpoch: _catalogEpoch,
    );
  }

  String _dedupKey(String clientId, String requestId, String epoch) => '$scope\x00$clientId\x00$requestId\x00$epoch';

  void _storeReceipt(String key, CommandReceipt receipt) {
    if (!_receipts.containsKey(key)) {
      _receiptOrder.add(key);
      while (_receiptOrder.length > maxRetainedReceipts) {
        final evict = _receiptOrder.removeAt(0);
        _receipts.remove(evict);
      }
    }
    _receipts[key] = receipt;
  }

  void _emitEvent(String kind, {String? operationId, CommandReceipt? receipt}) {
    final ev = SessionEvent(
      instanceId: instanceId,
      eventSeq: ++_eventSeq,
      generation: _generation,
      kind: kind,
      snapshot: _snapshot,
      operationId: operationId,
      receipt: receipt,
    );
    _events.add(ev);
    while (_events.length > maxEventBuffer) {
      _events.removeAt(0);
    }
  }

  Future<void> _persistJournal({required PendingJournalEntry? pendingOp}) async {
    await _journalFile.parent.create(recursive: true);
    final payload = {
      'formatVersion': 1,
      'scope': scope,
      'catalogEpoch': _catalogEpoch,
      'generation': _generation,
      if (_confirmedDeploymentId != null) 'confirmedDeploymentId': _confirmedDeploymentId,
      if (pendingOp != null) 'pendingOp': pendingOp.toJson(),
      'receipts': [
        for (final key in _receiptOrder)
          if (_receipts[key] != null) _receipts[key]!.toJson(),
      ],
    };
    final tmp = File('${_journalFile.path}.tmp.$instanceId');
    await tmp.writeAsString(jsonEncode(payload), flush: true);
    await tmp.rename(_journalFile.path);
  }

  static String _newInstanceId() {
    final r = Random.secure();
    final hex = List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    return 'inst-$hex';
  }
}

Object? _canonicalize(Object? v) {
  if (v is Map) {
    final keys = [for (final k in v.keys) '$k']..sort();
    return <String, Object?>{for (final k in keys) k: _canonicalize(v[k])};
  }
  if (v is List) {
    return [for (final x in v) _canonicalize(x)];
  }
  return v;
}
