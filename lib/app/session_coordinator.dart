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
  ownershipConflict,
  recoveryRequired,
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

/// Monotonic cross-process fencing token passed into resource-boundary side
/// effects so stale instances/generations are rejected deterministically (AUD-04).
class FencingToken {
  const FencingToken({
    required this.scope,
    required this.instanceId,
    required this.generation,
    required this.operationId,
  });

  final String scope;
  final String instanceId;
  final int generation;
  final String operationId;
}

/// Thrown when a cross-process side effect is fenced because ownership, lease,
/// or generation was lost before execution (AUD-04).
class SessionFencedException implements Exception {
  SessionFencedException(this.message);
  final String message;
  @override
  String toString() => 'SessionFencedException: $message';
}

/// Context passed into an executed session action so it can check fencing.
class SessionExecContext {
  const SessionExecContext({
    required this.instanceId,
    required this.generation,
    required this.operationId,
    required this.isFenced,
    this.verifyOwnership,
    this.runFencedSideEffect,
  });

  final String instanceId;
  final int generation;
  final String operationId;

  /// Returns true if a newer generation, another coordinator instance, or
  /// emergency revoke superseded this operation.
  final bool Function() isFenced;

  /// Async cross-process verification against the durable journal on disk (P2-03).
  final Future<bool> Function()? verifyOwnership;

  /// Executes [action] while holding the cross-process OS session lock after
  /// verifying on-disk generation, owner, and non-expired lease (AUD-04),
  /// eliminating cross-process TOCTOU during resource mutations.
  final Future<T> Function<T>(Future<T> Function(FencingToken token) action)? runFencedSideEffect;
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
    this.leaseDuration = const Duration(seconds: 60),
    DateTime Function()? now,
  })  : _journalFile = File('${dataDir.path}${Platform.pathSeparator}session${Platform.pathSeparator}journal.json'),
        _lockFile = File('${dataDir.path}${Platform.pathSeparator}session${Platform.pathSeparator}session.lock'),
        _catalogEpoch = initialCatalogEpoch,
        _now = now ?? DateTime.now,
        instanceId = _newInstanceId();

  final File _journalFile;
  final File _lockFile;
  final String scope;
  final int maxEventBuffer;
  final int maxRetainedReceipts;
  final Duration leaseDuration;
  final DateTime Function() _now;

  /// Unique ID generated on every coordinator startup (runtime-contract §2).
  final String instanceId;

  /// In-process cross-instance serialization queues & live generation tracker
  /// keyed by normalized journal path so multiple Dart instances in the same
  /// process cannot race or bypass OS lock semantics (P2-03).
  static final _processQueues = <String, Future<void>>{};
  static final _liveGenerations = <String, int>{};
  static final _liveOwners = <String, String?>{};
  static final _liveActiveInstances = <String, Set<String>>{};

  String get _lockKey => _journalFile.absolute.path.toLowerCase();

  static const _allowedCommands = {'connect', 'switch', 'reload', 'disconnect', 'revoke', 'select'};

  String _catalogEpoch;
  int _generation = 0;
  int _eventSeq = 0;
  int _opSeq = 0;
  String? _activeOperationId;
  String? _confirmedDeploymentId;
  String? _activeOwnerInstanceId;
  int _activeOwnerLeaseExpiresAtMs = 0;
  int? _activeOwnerPid;
  bool _leaseExpiryInvalid = false;
  PendingJournalEntry? _pendingRecovery;
  RuntimeFactsSnapshot _snapshot = RuntimeFactsSnapshot.initial();
  bool _journalCorrupt = false;
  String? _journalCorruptionReason;
  bool _leaseLost = false;
  Timer? _heartbeatTimer;
  Future<void>? _heartbeatInFlight;
  bool _closing = false;
  bool _closed = false;
  Future<void>? _shutdownFuture;
  final Set<Future<void>> _inFlightLockOps = <Future<void>>{};

  /// Optional test hook invoked immediately before persisting the journal
  /// temporary file to disk (F4-11-A). Does not alter production execution order.
  Future<void> Function()? onBeforePersistJournal;

  final _receipts = <String, CommandReceipt>{};
  final _receiptOrder = <String>[];
  final _events = <SessionEvent>[];
  Future<void> _serialTail = Future<void>.value();
  bool _loaded = false;

  static const currentJournalFormatVersion = 3;

  String get catalogEpoch => _catalogEpoch;
  int get generation => _generation;
  int get eventSeq => _eventSeq;
  String? get activeOwnerInstanceId => _activeOwnerInstanceId;
  int get activeOwnerLeaseExpiresAtMs => _activeOwnerLeaseExpiresAtMs;
  bool get journalCorrupt => _journalCorrupt;
  String? get journalCorruptionReason => _journalCorruptionReason;
  bool get leaseLost => _leaseLost;
  bool get leaseExpiryInvalid => _leaseExpiryInvalid;
  bool get isHeartbeatActive => _heartbeatTimer != null;
  bool get isShuttingDown => _closing;
  bool get isClosed => _closed;
  String get journalFilePath => _journalFile.path;
  RuntimeFactsSnapshot get snapshot => _snapshot;
  PendingJournalEntry? get pendingRecovery => _pendingRecovery;

  /// Starts periodic session lease renewal (heartbeat interval strictly smaller
  /// than [leaseDuration], AUD-04). If ownership or generation is lost or lease
  /// renewal fails, stops the heartbeat and notifies [onLeaseLost].
  void startLeaseHeartbeat({
    Duration? interval,
    int? expectedGeneration,
    void Function(String reason)? onLeaseLost,
  }) {
    if (_closing) return;
    stopLeaseHeartbeat();
    final period = interval ??
        Duration(milliseconds: (leaseDuration.inMilliseconds ~/ 3).clamp(50, 20000));
    _leaseLost = false;
    _heartbeatTimer = Timer.periodic(period, (_) {
      if (_closing || _heartbeatInFlight != null) return;
      final tick = () async {
        try {
          final ok = await renewLease(expectedGeneration: expectedGeneration);
          if (_closing) return;
          if (!ok) {
            _leaseLost = true;
            stopLeaseHeartbeat();
            onLeaseLost?.call(
              _journalCorrupt
                  ? (_journalCorruptionReason ?? 'session journal corrupt')
                  : 'session ownership lease lost or expired',
            );
          }
        } catch (e) {
          if (_closing) return;
          _leaseLost = true;
          stopLeaseHeartbeat();
          onLeaseLost?.call('session lease heartbeat error: $e');
        }
      }();
      _heartbeatInFlight = tick;
      unawaited(tick.whenComplete(() {
        if (identical(_heartbeatInFlight, tick)) {
          _heartbeatInFlight = null;
        }
      }));
    });
  }

  void stopLeaseHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  /// Idempotent asynchronous shutdown barrier (F4-11):
  /// 1. Stops accepting new commands and stops the lease heartbeat timer.
  /// 2. Awaits any in-flight heartbeat tick, queued/running session commands,
  ///    revoke cleanup, and cross-process lock/journal writes.
  /// 3. Guarantees zero background writes touch the data directory once resolved.
  Future<void> shutdown() => _shutdownFuture ??= _performShutdown();

  Future<void> _performShutdown() async {
    _closing = true;
    stopLeaseHeartbeat();
    _liveActiveInstances[_lockKey]?.remove(instanceId);
    while (true) {
      await _serialTail.catchError((_) {});
      final hb = _heartbeatInFlight;
      if (hb != null) {
        await hb.catchError((_) {});
      }
      final locks = _inFlightLockOps.toList();
      if (locks.isNotEmpty) {
        await Future.wait(locks.map((f) => f.catchError((_) {})));
      }
      if (_heartbeatInFlight == null && _inFlightLockOps.isEmpty) {
        break;
      }
    }
    _closed = true;
  }

  void dispose() {
    _closing = true;
    stopLeaseHeartbeat();
    _liveActiveInstances[_lockKey]?.remove(instanceId);
  }

  /// Executes [fn] under BOTH an in-process per-path mutex AND an OS-level
  /// exclusive file lock (`session.lock`) so concurrent Dart instances and
  /// separate OS processes cannot race on durable session ownership (P2-03).
  Future<T> _withCrossInstanceLock<T>(Future<T> Function() fn) {
    final key = _lockKey;
    final prev = _processQueues[key] ?? Future<void>.value();
    final next = prev.then<T>((_) async {
      await _lockFile.parent.create(recursive: true);
      RandomAccessFile? raf;
      try {
        raf = await _lockFile.open(mode: FileMode.write);
        var locked = false;
        for (var attempt = 0; attempt < 50; attempt++) {
          try {
            await raf.lock(FileLock.exclusive);
            locked = true;
            break;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
        if (!locked) {
          throw StateError('Unable to acquire cross-process session lock: ${_lockFile.path}');
        }
        return await fn();
      } finally {
        if (raf != null) {
          try {
            await raf.unlock();
          } catch (_) {}
          try {
            await raf.close();
          } catch (_) {}
        }
      }
    });
    final tracked = next.then<void>((_) {}, onError: (_) {});
    _inFlightLockOps.add(tracked);
    unawaited(tracked.whenComplete(() => _inFlightLockOps.remove(tracked)));
    _processQueues[key] = tracked;
    return next;
  }

  /// Opens and loads the durable session journal; detects any uncommitted
  /// pending operation from a prior crashed instance (runtime-contract §4).
  Future<void> open() async {
    if (_loaded) return;
    _loaded = true;
    await _withCrossInstanceLock(() async {
      await _reloadFromDiskLocked(isInitialOpen: true);
    });
  }

  static String _computeJournalChecksum(Map<String, Object?> payload) {
    final body = <String, Object?>{
      for (final e in payload.entries)
        if (e.key != 'checksum') e.key: e.value,
    };
    return sha256.convert(utf8.encode(jsonEncode(_canonicalize(body)))).toString();
  }

  /// Reloads and strictly validates durable state from `journal.json` while
  /// holding the cross-instance lock (AUD-04). Corrupt, truncated, or
  /// unsupported-version journals are NEVER silently ignored or overwritten!
  Future<void> _reloadFromDiskLocked({bool isInitialOpen = false}) async {
    if (!await _journalFile.exists()) return;
    try {
      final rawText = await _journalFile.readAsString();
      final raw = jsonDecode(rawText);
      if (raw is! Map) {
        throw const FormatException('session journal root is not a JSON object');
      }
      final m = Map<String, Object?>.from(raw);
      final fmt = m['formatVersion'];
      if (fmt is! int || fmt < 1 || fmt > currentJournalFormatVersion) {
        throw FormatException('unsupported session journal formatVersion: $fmt');
      }
      final fileScope = m['scope'];
      if (fileScope is! String || fileScope != scope) {
        throw FormatException('session journal scope mismatch: expected "$scope", got "$fileScope"');
      }
      final diskGen = m['generation'];
      if (diskGen is! int || diskGen < 0) {
        throw FormatException('invalid session journal generation: $diskGen');
      }
      final epoch = m['catalogEpoch'];
      if (epoch is! String || epoch.isEmpty) {
        throw const FormatException('session journal missing catalogEpoch');
      }
      final ownerVal = m['activeOwnerInstanceId'];
      if (ownerVal != null && (ownerVal is! String || ownerVal.isEmpty)) {
        throw const FormatException('invalid activeOwnerInstanceId in session journal');
      }
      final leaseExp = m['activeOwnerLeaseExpiresAtMs'];
      if (leaseExp != null && (leaseExp is! int || leaseExp < 0)) {
        throw const FormatException('invalid activeOwnerLeaseExpiresAtMs in session journal');
      }
      final rawReceipts = m['receipts'];
      if (rawReceipts is! List) {
        throw const FormatException('session journal receipts must be a list');
      }
      for (final item in rawReceipts) {
        if (item is! Map) {
          throw const FormatException('session journal receipt entry is not an object');
        }
      }
      final rawPending = m['pendingOp'];
      if (rawPending != null) {
        if (rawPending is! Map ||
            rawPending['operationId'] is! String ||
            (rawPending['operationId'] as String).isEmpty ||
            rawPending['command'] is! String ||
            (rawPending['command'] as String).isEmpty ||
            rawPending['ownerInstanceId'] is! String ||
            (rawPending['ownerInstanceId'] as String).isEmpty ||
            rawPending['generation'] is! int) {
          throw const FormatException('session journal pendingOp is malformed');
        }
      }
      if (fmt >= currentJournalFormatVersion) {
        final storedChecksum = m['checksum'];
        if (storedChecksum is! String || storedChecksum.isEmpty) {
          throw const FormatException('session journal v3 missing checksum');
        }
        final expectedChecksum = _computeJournalChecksum(m);
        if (storedChecksum != expectedChecksum) {
          throw const FormatException('session journal checksum mismatch');
        }
      }

      _journalCorrupt = false;
      _journalCorruptionReason = null;
      if (diskGen > _generation) _generation = diskGen;
      _catalogEpoch = epoch;
      _confirmedDeploymentId = m['confirmedDeploymentId'] as String?;
      _activeOwnerInstanceId = ownerVal as String?;
      final parsedExpiry = (leaseExp as int?) ?? 0;
      final parsedPid = m['activeOwnerPid'];
      _activeOwnerPid = parsedPid is int ? parsedPid : null;
      // F4-04-C: Owner non-null MUST carry a valid positive expiry; Owner null MUST have expiry=0.
      if (_activeOwnerInstanceId == null) {
        _activeOwnerLeaseExpiresAtMs = 0;
        _activeOwnerPid = null;
        _leaseExpiryInvalid = false;
      } else if (parsedExpiry <= 0) {
        _activeOwnerLeaseExpiresAtMs = 0;
        _leaseExpiryInvalid = true;
      } else {
        _activeOwnerLeaseExpiresAtMs = parsedExpiry;
        _leaseExpiryInvalid = false;
      }
      _liveGenerations[_lockKey] = _generation;
      _liveOwners[_lockKey] = _activeOwnerInstanceId;

      for (final item in rawReceipts) {
        final rec = CommandReceipt.fromJson(Map<String, Object?>.from(item as Map));
        final key = _dedupKey(rec.clientId, rec.requestId, rec.catalogEpoch);
        if (!_receipts.containsKey(key)) {
          _receiptOrder.add(key);
        }
        _receipts[key] = rec;
      }
      if (rawPending is Map) {
        final pending = PendingJournalEntry.fromJson(Map<String, Object?>.from(rawPending));
        if (isInitialOpen || pending.ownerInstanceId != instanceId) {
          _pendingRecovery = pending;
        }
        if (isInitialOpen) {
          _snapshot = _snapshot.copyWith(
            outcome: SessionOutcome.recovering,
            deploymentPhase: DeploymentPhase.recovering,
            generation: _generation,
            catalogEpoch: _catalogEpoch,
            confirmedDeploymentId: _confirmedDeploymentId,
            activeOperationId: pending.operationId,
          );
        }
      } else {
        if (isInitialOpen) {
          _pendingRecovery = null;
          _snapshot = _snapshot.copyWith(
            generation: _generation,
            catalogEpoch: _catalogEpoch,
            confirmedDeploymentId: _confirmedDeploymentId,
          );
        }
      }
    } catch (e) {
      // AUD-04: NEVER silently ignore or overwrite a corrupt journal!
      _journalCorrupt = true;
      _journalCorruptionReason = 'session journal corrupt: $e';
      _snapshot = _snapshot.copyWith(
        outcome: SessionOutcome.recoveryRequired,
        deploymentPhase: DeploymentPhase.recoveryRequired,
        errors: [
          StructuredRuntimeError(
            stage: 'recovery',
            resource: 'session',
            code: 'SESSION_JOURNAL_CORRUPT',
            message: _journalCorruptionReason!,
            userAction: 'verify_recovery',
          ),
        ],
      );
    }
  }

  /// Verifies against the durable journal whether this coordinator instance
  /// still owns the active takeover lease (P2-03 / AUD-04 / F4-04).
  Future<bool> verifyOwnership({int? expectedGeneration}) async {
    await open();
    return _withCrossInstanceLock(() async {
      await _reloadFromDiskLocked();
      if (_journalCorrupt) return false;
      final nowMs = _now().millisecondsSinceEpoch;
      if (expectedGeneration != null && _generation != expectedGeneration) return false;
      if (_activeOwnerInstanceId != instanceId) return false;
      // F4-04-C: expiry == 0 is NEVER considered valid!
      if (_activeOwnerLeaseExpiresAtMs <= 0 || nowMs > _activeOwnerLeaseExpiresAtMs) return false;
      return true;
    });
  }

  /// Renews this instance's active ownership lease ONLY if it still owns the
  /// session on disk, matches [expectedGeneration], and has a valid unexpired lease (P2-03 / AUD-04 / F4-04).
  Future<bool> renewLease({int? expectedGeneration}) async {
    if (_closing) return false;
    await open();
    if (_closing) return false;
    return _withCrossInstanceLock(() async {
      if (_closing) return false;
      await _reloadFromDiskLocked();
      if (_journalCorrupt) return false;
      final nowMs = _now().millisecondsSinceEpoch;
      if (_activeOwnerInstanceId != instanceId) return false;
      if (expectedGeneration != null && _generation != expectedGeneration) return false;
      if (_activeOwnerLeaseExpiresAtMs <= 0 || nowMs > _activeOwnerLeaseExpiresAtMs) return false;
      _activeOwnerLeaseExpiresAtMs = nowMs + leaseDuration.inMilliseconds;
      _activeOwnerPid = pid;
      _leaseExpiryInvalid = false;
      (_liveActiveInstances[_lockKey] ??= <String>{}).add(instanceId);
      await _persistJournalLocked(pendingOp: _pendingRecovery);
      return true;
    });
  }

  /// Reacquires durable Session ownership for a verified ActiveDeployment after
  /// restart (F4-04). Enforces cross-process lock:
  /// - Never overwrites an unexpired lease held by another LIVE instance/process
  ///   unless [force] is true.
  /// - Safely reclaims after clean exit of prior instance, expired lease, or
  ///   invalid `expiry == 0` lease, advancing generation and issuing a fresh lease.
  Future<({bool claimed, int generation, String? error})> reacquireOwnershipForActiveDeployment({
    required String deploymentId,
    bool force = false,
  }) async {
    if (_closing) {
      return (claimed: false, generation: _generation, error: 'session coordinator is shutting down');
    }
    await open();
    final res = await _withCrossInstanceLock<({bool claimed, int generation, String? error})>(() async {
      await _reloadFromDiskLocked();
      if (_journalCorrupt) {
        return (
          claimed: false,
          generation: _generation,
          error: _journalCorruptionReason ?? 'session journal corrupt',
        );
      }
      final nowMs = _now().millisecondsSinceEpoch;
      final otherOwnerLive = _isLiveOtherOwnerLocked(nowMs);
      if (otherOwnerLive && !force) {
        return (
          claimed: false,
          generation: _generation,
          error: 'active session lease is still held by live instance $_activeOwnerInstanceId',
        );
      }
      _generation++;
      final prevShared = _liveGenerations[_lockKey] ?? 0;
      if (_generation <= prevShared) _generation = prevShared + 1;
      _activeOwnerInstanceId = instanceId;
      _activeOwnerLeaseExpiresAtMs = nowMs + leaseDuration.inMilliseconds;
      _activeOwnerPid = pid;
      _leaseExpiryInvalid = false;
      _confirmedDeploymentId = deploymentId;
      _pendingRecovery = null;
      (_liveActiveInstances[_lockKey] ??= <String>{}).add(instanceId);
      _snapshot = _snapshot.copyWith(
        generation: _generation,
        catalogEpoch: _catalogEpoch,
        confirmedDeploymentId: deploymentId,
        clearOperation: true,
      );
      await _persistJournalLocked(pendingOp: null);
      return (claimed: true, generation: _generation, error: null);
    });
    if (res.claimed) {
      _emitEvent('recovered');
    }
    return res;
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
  /// this coordinator instance and active generation (R4 / P2-03).
  bool acceptCallback({required String fromInstanceId, required int fromGeneration}) {
    final sharedGen = _liveGenerations[_lockKey];
    final sharedOwner = _liveOwners[_lockKey];
    if (sharedGen != null && fromGeneration != sharedGen) return false;
    if (sharedOwner != null && sharedOwner != fromInstanceId) return false;
    return fromInstanceId == instanceId && fromGeneration == _generation;
  }

  /// Resolves an interrupted pending operation after startup inspection (runtime-contract §4).
  Future<void> completeStartupRecovery(RuntimeFactsSnapshot reconciledSnapshot, {String? confirmedDeploymentId}) async {
    await open();
    await _withCrossInstanceLock(() async {
      await _reloadFromDiskLocked();
      if (_journalCorrupt) return;
      _pendingRecovery = null;
      _confirmedDeploymentId = confirmedDeploymentId;
      if (confirmedDeploymentId == null) {
        _activeOwnerInstanceId = null;
        _activeOwnerLeaseExpiresAtMs = 0;
      } else {
        _activeOwnerInstanceId = instanceId;
        _activeOwnerLeaseExpiresAtMs = _now().millisecondsSinceEpoch + leaseDuration.inMilliseconds;
      }
      _snapshot = reconciledSnapshot.copyWith(
        generation: _generation,
        catalogEpoch: _catalogEpoch,
        confirmedDeploymentId: confirmedDeploymentId,
        clearConfirmed: confirmedDeploymentId == null,
        clearOperation: true,
      );
      await _persistJournalLocked(pendingOp: null);
    });
    _emitEvent('recovered');
  }

  /// Advances the catalog epoch (e.g. after backup restore), invalidating all
  /// pre-restore commands and clearing any confirmed deployment pointer (R4 / DATA-07).
  Future<void> advanceCatalogEpoch(String newEpoch) async {
    await open();
    await _withCrossInstanceLock(() async {
      await _reloadFromDiskLocked();
      if (_journalCorrupt) return;
      _catalogEpoch = newEpoch;
      _generation++;
      _confirmedDeploymentId = null;
      _activeOwnerInstanceId = null;
      _activeOwnerLeaseExpiresAtMs = 0;
      _pendingRecovery = null;
      _snapshot = _snapshot.copyWith(
        catalogEpoch: newEpoch,
        generation: _generation,
        clearConfirmed: true,
        clearOperation: true,
      );
      await _persistJournalLocked(pendingOp: null);
    });
    _emitEvent('epoch_changed');
  }

  /// Submits a state-changing command through the single-writer serial loop
  /// AND cross-instance durable file lock + ownership lease check (R4 / P2-03).
  Future<SubmitReply> submit(
    CommandEnvelope envelope,
    Future<SessionExecResult> Function(SessionExecContext ctx) execute,
  ) {
    if (_closing) {
      return Future.value(SubmitReply(
        status: SubmitStatus.rejected,
        currentGeneration: _generation,
        currentEpoch: _catalogEpoch,
        error: 'session coordinator is shutting down',
      ));
    }
    final completer = Completer<SubmitReply>();
    final run = _serialTail.then((_) async {
      try {
        if (_closing) {
          completer.complete(SubmitReply(
            status: SubmitStatus.rejected,
            currentGeneration: _generation,
            currentEpoch: _catalogEpoch,
            error: 'session coordinator is shutting down',
          ));
          return;
        }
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
  /// across instances and runs cleanup.
  Future<SubmitReply> revoke({
    required String clientId,
    required String requestId,
    required Future<SessionExecResult> Function(SessionExecContext ctx) cleanup,
  }) {
    if (_closing) {
      return Future.value(SubmitReply(
        status: SubmitStatus.rejected,
        currentGeneration: _generation,
        currentEpoch: _catalogEpoch,
        error: 'session coordinator is shutting down',
      ));
    }
    // Fence immediately in shared process tracker so any in-flight op sees isFenced() == true.
    _generation++;
    final prevShared = _liveGenerations[_lockKey] ?? 0;
    if (_generation <= prevShared) _generation = prevShared + 1;
    _liveGenerations[_lockKey] = _generation;
    _liveOwners[_lockKey] = null;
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

  bool _isOwnedByOtherLocked(int nowMs) {
    if (_activeOwnerInstanceId == null || _activeOwnerInstanceId == instanceId) return false;
    // F4-04-C: expiry == 0 is NEVER permanently valid; treat as expired/invalid!
    if (_activeOwnerLeaseExpiresAtMs <= 0 || nowMs > _activeOwnerLeaseExpiresAtMs) return false;
    return true;
  }

  /// True when another LIVE instance (either still active in-process or owned by
  /// another OS PID) holds an unexpired valid lease (F4-04-A / F4-04-B).
  bool _isLiveOtherOwnerLocked(int nowMs) {
    if (!_isOwnedByOtherLocked(nowMs)) return false;
    final owner = _activeOwnerInstanceId!;
    if (_activeOwnerPid != null && _activeOwnerPid != pid) {
      return true; // Different OS process with an unexpired lease
    }
    final liveInProc = _liveActiveInstances[_lockKey];
    if (liveInProc != null && liveInProc.contains(owner)) {
      return true; // Concurrent live instance in the same process
    }
    return false;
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

    final digest = env.canonicalDigest;
    final key = _dedupKey(env.clientId, env.requestId, env.catalogEpoch);
    final forceTakeover = env.payload['forceTakeover'] == true || env.payload['force'] == true;

    // Phase A: Acquire cross-instance lock, reload latest disk state, check
    // epoch/idempotency/CAS/cross-instance ownership, and persist WAL atomically!
    late int gen;
    late String opId;
    late CommandReceipt receipt;
    final earlyReply = await _withCrossInstanceLock<SubmitReply?>(() async {
      await _reloadFromDiskLocked();
      if (_journalCorrupt) {
        return SubmitReply(
          status: SubmitStatus.recoveryRequired,
          currentGeneration: _generation,
          currentEpoch: _catalogEpoch,
          error: _journalCorruptionReason ?? 'session journal corrupt; recovery required',
        );
      }
      final nowMs = _now().millisecondsSinceEpoch;

      if (env.catalogEpoch != _catalogEpoch) {
        return SubmitReply(
          status: SubmitStatus.epochMismatch,
          currentGeneration: _generation,
          currentEpoch: _catalogEpoch,
          error: 'catalog epoch mismatch: expected $_catalogEpoch, got ${env.catalogEpoch}',
        );
      }

      // Step 2: Check idempotency BEFORE checking expectedGeneration or dynamic state!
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

      // Step 2.5 (P2-03): Cross-instance active ownership exclusivity & release verification!
      final ownedByOther = _isOwnedByOtherLocked(nowMs);
      if (ownedByOther && env.command != 'revoke') {
        if (env.command == 'disconnect' && !forceTakeover) {
          return SubmitReply(
            status: SubmitStatus.ownershipConflict,
            currentGeneration: _generation,
            currentEpoch: _catalogEpoch,
            error: 'cannot release session owned by another instance ($_activeOwnerInstanceId)',
          );
        }
        if ((env.command == 'connect' || env.command == 'switch' || env.command == 'reload') && !forceTakeover) {
          return SubmitReply(
            status: SubmitStatus.ownershipConflict,
            currentGeneration: _generation,
            currentEpoch: _catalogEpoch,
            error: 'active takeover already owned by another instance ($_activeOwnerInstanceId)',
          );
        }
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

      // Step 4: Increment persisted generation, claim durable owner lease, write WAL.
      gen = ++_generation;
      opId = 'op-$instanceId-${++_opSeq}';
      final prevDeploy = _confirmedDeploymentId;
      final desiredProfile = env.payload['profileId'] is int ? env.payload['profileId'] as int : null;

      if (env.command == 'revoke') {
        _activeOwnerInstanceId = null;
        _activeOwnerLeaseExpiresAtMs = 0;
        _activeOwnerPid = null;
        _liveActiveInstances[_lockKey]?.remove(instanceId);
      } else if (env.command == 'connect' || env.command == 'switch' || env.command == 'reload') {
        _activeOwnerInstanceId = instanceId;
        _activeOwnerLeaseExpiresAtMs = nowMs + leaseDuration.inMilliseconds;
        _activeOwnerPid = pid;
        _leaseExpiryInvalid = false;
        (_liveActiveInstances[_lockKey] ??= <String>{}).add(instanceId);
      }

      receipt = CommandReceipt(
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
      await _persistJournalLocked(pendingOp: pending);
      return null;
    });

    if (earlyReply != null) {
      return earlyReply;
    }
    _emitEvent('accepted', operationId: opId, receipt: receipt);

    // Phase B: Execute side effects with both synchronous & disk-backed fencing.
    bool checkFencedSync() {
      if (_generation != gen) return true;
      final sharedGen = _liveGenerations[_lockKey];
      if (sharedGen != null && sharedGen != gen) return true;
      if (env.command != 'revoke' && env.command != 'disconnect') {
        final sharedOwner = _liveOwners[_lockKey];
        if (sharedOwner != null && sharedOwner != instanceId) return true;
      }
      return false;
    }

    Future<T> runFencedSideEffectImpl<T>(Future<T> Function(FencingToken token) action) {
      return _withCrossInstanceLock<T>(() async {
        await _reloadFromDiskLocked();
        if (_journalCorrupt) {
          throw SessionFencedException(_journalCorruptionReason ?? 'session journal corrupt');
        }
        final nowMs = _now().millisecondsSinceEpoch;
        if (_generation != gen || checkFencedSync()) {
          throw SessionFencedException('fenced: generation $_generation != expected $gen');
        }
        if (env.command != 'revoke' && env.command != 'disconnect') {
          if (_activeOwnerInstanceId != instanceId) {
            throw SessionFencedException('fenced: ownership held by $_activeOwnerInstanceId');
          }
          if (_activeOwnerLeaseExpiresAtMs <= 0 || nowMs > _activeOwnerLeaseExpiresAtMs) {
            throw SessionFencedException('fenced: ownership lease expired or invalid');
          }
        } else if (env.command == 'disconnect') {
          if (_activeOwnerInstanceId != null && _activeOwnerInstanceId != instanceId) {
            throw SessionFencedException('fenced: cannot disconnect session owned by $_activeOwnerInstanceId');
          }
        }
        final token = FencingToken(
          scope: scope,
          instanceId: instanceId,
          generation: gen,
          operationId: opId,
        );
        final out = await action(token);
        if (env.command != 'revoke' && env.command != 'disconnect' && _activeOwnerInstanceId == instanceId) {
          _activeOwnerLeaseExpiresAtMs = _now().millisecondsSinceEpoch + leaseDuration.inMilliseconds;
          await _persistJournalLocked(pendingOp: _pendingRecovery);
        }
        return out;
      });
    }

    final ctx = SessionExecContext(
      instanceId: instanceId,
      generation: gen,
      operationId: opId,
      isFenced: checkFencedSync,
      verifyOwnership: () => verifyOwnership(expectedGeneration: gen),
      runFencedSideEffect: runFencedSideEffectImpl,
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

    // Phase C: Re-acquire cross-instance lock, reload latest disk state, and
    // commit ONLY if neither local generation nor disk ownership was superseded!
    final committedReply = await _withCrossInstanceLock<SubmitReply>(() async {
      await _reloadFromDiskLocked();
      if (_journalCorrupt) {
        return SubmitReply(
          status: SubmitStatus.recoveryRequired,
          currentGeneration: _generation,
          currentEpoch: _catalogEpoch,
          error: _journalCorruptionReason ?? 'session journal corrupt during commit',
        );
      }
      final doneMs = _now().millisecondsSinceEpoch;
      final diskFenced = _generation != gen ||
          checkFencedSync() ||
          (env.command != 'revoke' &&
              env.command != 'disconnect' &&
              _activeOwnerInstanceId != null &&
              _activeOwnerInstanceId != instanceId);

      if (diskFenced) {
        // Superseded by a newer session/instance or revoke: mark ONLY our receipt
        // cancelled without clobbering the newer owner's state!
        receipt = receipt.copyWith(
          state: ReceiptState.cancelled,
          outcome: _snapshot.outcome,
          completedAtMs: doneMs,
        );
        _storeReceipt(key, receipt);
        await _persistJournalLocked(pendingOp: _pendingRecovery);
        return SubmitReply(
          status: SubmitStatus.accepted,
          receipt: receipt,
          currentGeneration: _generation,
          currentEpoch: _catalogEpoch,
        );
      }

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
      if (env.command == 'disconnect' || env.command == 'revoke' || result.deploymentId == null) {
        if (_activeOwnerInstanceId == instanceId || env.command == 'revoke') {
          _activeOwnerInstanceId = null;
          _activeOwnerLeaseExpiresAtMs = 0;
          _activeOwnerPid = null;
          _liveActiveInstances[_lockKey]?.remove(instanceId);
        }
      } else {
        _activeOwnerInstanceId = instanceId;
        _activeOwnerLeaseExpiresAtMs = doneMs + leaseDuration.inMilliseconds;
        _activeOwnerPid = pid;
        _leaseExpiryInvalid = false;
        (_liveActiveInstances[_lockKey] ??= <String>{}).add(instanceId);
      }
      _snapshot = result.snapshot.copyWith(
        generation: _generation,
        catalogEpoch: _catalogEpoch,
        confirmedDeploymentId: result.deploymentId,
        clearConfirmed: result.deploymentId == null,
        clearOperation: true,
      );
      await _persistJournalLocked(pendingOp: null);
      return SubmitReply(
        status: SubmitStatus.accepted,
        receipt: receipt,
        currentGeneration: _generation,
        currentEpoch: _catalogEpoch,
      );
    });

    if (committedReply.receipt?.state != ReceiptState.cancelled) {
      _emitEvent(
        env.command == 'revoke'
            ? 'revoked'
            : (result.state == ReceiptState.failed ? 'failed' : 'committed'),
        operationId: opId,
        receipt: committedReply.receipt,
      );
    }
    return committedReply;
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

  Future<void> _persistJournalLocked({required PendingJournalEntry? pendingOp}) async {
    if (_journalCorrupt) {
      throw StateError('Refusing to overwrite corrupt session journal: ${_journalFile.path}');
    }
    await _journalFile.parent.create(recursive: true);
    _liveGenerations[_lockKey] = _generation;
    _liveOwners[_lockKey] = _activeOwnerInstanceId;
    final payload = <String, Object?>{
      'formatVersion': currentJournalFormatVersion,
      'scope': scope,
      'catalogEpoch': _catalogEpoch,
      'generation': _generation,
      if (_confirmedDeploymentId != null) 'confirmedDeploymentId': _confirmedDeploymentId,
      if (_activeOwnerInstanceId != null) 'activeOwnerInstanceId': _activeOwnerInstanceId,
      if (_activeOwnerInstanceId != null && _activeOwnerLeaseExpiresAtMs > 0)
        'activeOwnerLeaseExpiresAtMs': _activeOwnerLeaseExpiresAtMs,
      if (_activeOwnerInstanceId != null && _activeOwnerPid != null) 'activeOwnerPid': _activeOwnerPid,
      if (pendingOp != null) 'pendingOp': pendingOp.toJson(),
      'receipts': [
        for (final key in _receiptOrder)
          if (_receipts[key] != null) _receipts[key]!.toJson(),
      ],
    };
    payload['checksum'] = _computeJournalChecksum(payload);
    if (onBeforePersistJournal != null) {
      await onBeforePersistJournal!();
    }
    final tmp = File('${_journalFile.path}.tmp.$instanceId.${DateTime.now().microsecondsSinceEpoch}');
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
