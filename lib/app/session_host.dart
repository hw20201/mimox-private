// M3-WIN-01: the single user-mode session host for the Windows ordinary
// proxy (docs/architecture/runtime-contract.md §1, §2, §4). While it owns
// the session, connect, reload, switch, disconnect and every other write of
// the core and the system proxy run in its one serial loop; it keeps the
// generation, the request receipts, the event cursor and the last re-read
// of the resources, and it is the only one that writes them. The side
// effects themselves stay in the existing code (AppState / ConfigApplier),
// which the host calls through [SessionExecutor].
//
// Ownership is exclusive per data directory ([SessionLock]), and one for the
// host and the old path: the app takes it before its startup recovery, and a
// second window gets [AlreadyOwned] and writes nothing. The journal is a JSON file next to the lock,
// written whole to a temporary file and renamed: it survives the process
// being killed; a power loss is not covered (§4).
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../domain/compile_plan.dart' show canonical;

/// Protocol of this host. A client of another major version is refused.
const hostProtocolMajor = 1;
const hostProtocolMinor = 0;

/// Journal format; another value is not read (and not overwritten).
const hostJournalFormat = 1;

/// Zone key: the host operation a write runs under (tests attribute every
/// OS change to its writer with it).
const sessionWriterKey = #mimox.sessionWriter;

/// Zone key: the [CaptureScope] of the running host write.
const _captureScopeKey = #mimox.captureScope;

/// The writes to the MimoX service's capture made by one host write
/// (M4-WIN-02), and the receipt that holds them. Whether a write records
/// them is decided once, when it starts ([SessionHost.recordCapture] then):
/// turning the switch meanwhile applies from the next write.
class CaptureScope {
  CaptureScope._(this._host, this._command, this._generation, [this._key]);

  final SessionHost _host;
  final String _command;
  final int _generation;

  /// The receipt: a command's own; for a write without one (internal,
  /// emergency, exit), the one written pending before its first capture write.
  String? _key;
  final _steps = <Map<String, Object?>>[];

  /// The scope of the host write running in this zone; null outside one,
  /// or when that write does not record its capture writes.
  static CaptureScope? get current => Zone.current[_captureScopeKey] as CaptureScope?;

  /// Before each write to the service. A host write without a receipt of
  /// its own gets one now, pending, on disk before the service is called:
  /// a crash in between leaves it to the next host, which marks it
  /// interrupted. Throws when it cannot be written; the write is then not
  /// made.
  Future<void> beforeWrite() async {
    _key ??= await _host._pendingCaptureReceipt(_command, _generation);
  }

  /// A write made, with its result and the capture read after it.
  void note(Map<String, Object?> step) => _steps.add(Map.unmodifiable(step));

  List<Map<String, Object?>>? get _recorded => _steps.isEmpty ? null : List.unmodifiable(_steps);

  /// Why the capture writes did not do what the last one wanted: its error,
  /// or a read-back after the host write that is not what it wanted.
  String? _failure(HostObservation after) {
    if (_steps.isEmpty) return null;
    final last = _steps.last;
    final why = last['error'] ?? last['serviceError'];
    if (why != null) return 'capture ${last['op']}: $why';
    final want = last['want'];
    if (want != null && after.capture != null && after.capture != want) {
      return 'capture ${last['op']}: reads ${after.capture}, wanted $want';
    }
    return null;
  }
}

/// The commands a client can submit.
enum HostCommand {
  connect('connect'),
  switchProfile('switch'),
  reload('reload'),
  disconnect('disconnect');

  const HostCommand(this.wire);
  final String wire;

  static HostCommand? parse(String s) => values.where((c) => c.wire == s).firstOrNull;
}

enum ReceiptStatus {
  accepted,
  running,
  succeeded,
  failed,

  /// A host instance accepted it and ended before recording its result: it
  /// is not run again (its outcome is unknown); the resources were re-read.
  interrupted;

  bool get settled => this == succeeded || this == failed || this == interrupted;
}

/// What the host read back from the resources.
@immutable
class HostObservation {
  const HostObservation({
    required this.core,
    this.deploymentId,
    required this.systemProxy,
    this.osProxyOwner,
    this.capture,
    this.captureEvidence,
    this.systemProxyReason,
  });

  /// `ResourceState` names.
  final String core;
  final String systemProxy;

  /// `<applied_configs.id>:<content hash>` of the deployment the core serves.
  final String? deploymentId;

  /// Who the OS read says set the system proxy (`SysProxyOwner` name);
  /// null when it was not read (not supported).
  final String? osProxyOwner;

  /// The MimoX service's device capture as its status reports it (M4-WIN-01):
  /// `off`, `tun`, `proxify`, or `unknown` when the service did not answer;
  /// null where there is no service. The v5 service cannot say whose
  /// deployment it captures for, so this is the state only, and it does not
  /// decide [verified] yet.
  final String? capture;

  /// What [capture] was decided on: the decoded service reply, or why
  /// there was none (`TunService.decodeCapture`).
  final String? captureEvidence;
  /// Why [systemProxy] is unknown, as the app states it (a restore that
  /// was not confirmed, a receipt that needs the user's decision); null
  /// otherwise. Evidence only: [verified] does not read it.
  final String? systemProxyReason;

  /// What a read that failed leaves.
  static const unknown = HostObservation(core: 'unknown', systemProxy: 'unknown', osProxyOwner: 'unknown');

  /// Every resource is known (none `unknown`).
  bool get verified => core != 'unknown' && systemProxy != 'unknown' && osProxyOwner != 'unknown';

  Map<String, Object?> toJson() => {
    'core': core,
    'deploymentId': deploymentId,
    'systemProxy': systemProxy,
    'osProxyOwner': osProxyOwner,
    if (capture != null) 'capture': capture,
    if (captureEvidence != null) 'captureEvidence': captureEvidence,
    if (systemProxyReason != null) 'systemProxyReason': systemProxyReason,
  };

  static HostObservation? fromJson(Object? j) => j is Map
      ? HostObservation(
          core: '${j['core']}',
          deploymentId: j['deploymentId'] as String?,
          systemProxy: '${j['systemProxy']}',
          osProxyOwner: j['osProxyOwner'] as String?,
          capture: j['capture'] as String?,
          captureEvidence: j['captureEvidence'] as String?,
          systemProxyReason: j['systemProxyReason'] as String?,
        )
      : null;

  @override
  String toString() =>
      'core=$core deployment=$deploymentId systemProxy=$systemProxy os=$osProxyOwner'
      '${capture == null ? '' : ' capture=$capture'}';
}

/// The host's record of one accepted request.
@immutable
class Receipt {
  Receipt({
    required this.clientId,
    required this.requestId,
    required this.catalogEpoch,
    required this.digest,
    required this.command,
    required Map<String, Object?> payload,
    required this.generation,
    required this.acceptedBy,
    required this.status,
    required this.acceptedAt,
    this.before,
    this.after,
    this.error,
    this.settledBy,
    this.settledAt,
    this.captureWrites,
  }) : payload = Map.unmodifiable(payload);

  final String clientId;
  final String requestId;
  final String catalogEpoch;

  /// SHA-256 of the canonical command and payload.
  final String digest;
  final String command;
  final Map<String, Object?> payload;

  /// The generation this request was given when it was accepted.
  final int generation;
  final String acceptedBy;
  final ReceiptStatus status;
  final int acceptedAt;

  /// The resources as last read before it ran, and after it ended.
  final HostObservation? before;
  final HostObservation? after;
  final String? error;
  final String? settledBy;
  final int? settledAt;

  /// The writes to the service's capture it made, in order, each with its
  /// result and the capture read after it (M4-WIN-02); null when none, or
  /// not recorded.
  final List<Map<String, Object?>>? captureWrites;

  Receipt settle(
    ReceiptStatus s, {
    required String by,
    required int at,
    HostObservation? after,
    String? error,
    List<Map<String, Object?>>? captureWrites,
  }) => Receipt(
        clientId: clientId,
        requestId: requestId,
        catalogEpoch: catalogEpoch,
        digest: digest,
        command: command,
        payload: payload,
        generation: generation,
        acceptedBy: acceptedBy,
        status: s,
        acceptedAt: acceptedAt,
        before: before,
        after: after ?? this.after,
        error: error,
        settledBy: s.settled ? by : null,
        settledAt: s.settled ? at : null,
        captureWrites: captureWrites ?? this.captureWrites,
      );

  Map<String, Object?> toJson() => {
    'clientId': clientId,
    'requestId': requestId,
    'catalogEpoch': catalogEpoch,
    'digest': digest,
    'command': command,
    'payload': payload,
    'generation': generation,
    'acceptedBy': acceptedBy,
    'status': status.name,
    'acceptedAt': acceptedAt,
    'before': before?.toJson(),
    'after': after?.toJson(),
    'error': error,
    'settledBy': settledBy,
    'settledAt': settledAt,
    if (captureWrites != null) 'captureWrites': captureWrites,
  };

  static Receipt fromJson(Map j) => Receipt(
    clientId: j['clientId'] as String,
    requestId: j['requestId'] as String,
    catalogEpoch: j['catalogEpoch'] as String,
    digest: j['digest'] as String,
    command: j['command'] as String,
    payload: Map<String, Object?>.from(j['payload'] as Map),
    generation: j['generation'] as int,
    acceptedBy: j['acceptedBy'] as String,
    status: ReceiptStatus.values.byName(j['status'] as String),
    acceptedAt: j['acceptedAt'] as int,
    before: HostObservation.fromJson(j['before']),
    after: HostObservation.fromJson(j['after']),
    error: j['error'] as String?,
    settledBy: j['settledBy'] as String?,
    settledAt: j['settledAt'] as int?,
    captureWrites: switch (j['captureWrites']) {
      final List l => [for (final w in l) if (w is Map) Map<String, Object?>.from(w)],
      _ => null,
    },
  );
}

/// A change of owner: who took over or gave back the session, at which
/// generation, serving which deployment, with what the resources read.
@immutable
class HandoffRecord {
  const HandoffRecord({
    required this.at,
    required this.from,
    required this.to,
    required this.generation,
    this.observed,
    this.unsettled = 0,
    this.error,
  });

  final int at;

  /// `legacy`, or `host:<instanceId>`.
  final String from;
  final String to;
  final int generation;
  final HostObservation? observed;

  /// Requests that had no result when the owner changed.
  final int unsettled;

  /// The resources could not be re-read.
  final String? error;

  /// The old path can take over again: the journal is a file of its own and
  /// the profile database, settings and system-proxy receipt keep their
  /// formats, so nothing has to be converted back.
  static const compat = 'journal v$hostJournalFormat; database, settings and sysproxy receipt unchanged';

  String? get deploymentId => observed?.deploymentId;
  bool get verified => error == null && (observed?.verified ?? false) && unsettled == 0;

  Map<String, Object?> toJson() => {
    'at': at,
    'from': from,
    'to': to,
    'generation': generation,
    'observed': observed?.toJson(),
    'unsettled': unsettled,
    'error': error,
    'compat': compat,
  };

  static HandoffRecord fromJson(Map j) => HandoffRecord(
    at: j['at'] as int,
    from: j['from'] as String,
    to: j['to'] as String,
    generation: j['generation'] as int,
    observed: HostObservation.fromJson(j['observed']),
    unsettled: (j['unsettled'] as int?) ?? 0,
    error: j['error'] as String?,
  );
}

/// A client's request.
@immutable
class Envelope {
  const Envelope({
    required this.clientId,
    required this.requestId,
    required this.catalogEpoch,
    required this.expectedGeneration,
    required this.command,
    this.payload = const {},
  });

  final String clientId;
  final String requestId;
  final String catalogEpoch;
  final int expectedGeneration;
  final String command;
  final Map<String, Object?> payload;
}

enum RejectCode {
  /// Missing ids, a payload of the wrong shape or too large.
  badEnvelope,
  unknownCommand,

  /// Made before the profile data were restored.
  staleEpoch,

  /// The same request id with different content.
  idConflict,

  /// A retry after its receipt was dropped; [Rejected.generation] is the
  /// generation it had.
  expired,

  /// The client did not read the current generation ([Rejected.generation]).
  staleGeneration,

  /// The command cannot run now (unknown profile, queue full).
  unavailable,

  /// The host no longer takes writes (handing back, handed back).
  notOwner,
}

sealed class SubmitReply {
  const SubmitReply();
}

final class Accepted extends SubmitReply {
  const Accepted(this.receipt, {this.replay = false});
  final Receipt receipt;

  /// A retry: the original receipt, nothing was run again.
  final bool replay;
}

final class Rejected extends SubmitReply {
  const Rejected(this.code, {required this.generation, this.detail});
  final RejectCode code;
  final int generation;
  final String? detail;

  @override
  String toString() => 'Rejected(${code.name}, generation $generation${detail == null ? '' : ', $detail'})';
}

/// Where a reader is in the event stream of one host instance.
typedef HostCursor = ({String instanceId, int seq});

@immutable
class HostEvent {
  const HostEvent(this.instanceId, this.seq, this.kind, this.generation, {this.clientId, this.requestId, this.label});
  final String instanceId;
  final int seq;

  /// recovered, accepted, running, settled, internal, emergency, observed,
  /// epoch, draining, handback.
  final String kind;
  final int generation;
  final String? clientId;
  final String? requestId;
  final String? label;

  HostCursor get cursor => (instanceId: instanceId, seq: seq);
}

sealed class WatchReply {
  const WatchReply();
}

final class HostEvents extends WatchReply {
  const HostEvents(this.events, this.next);
  final List<HostEvent> events;
  final HostCursor next;
}

/// The cursor is from another instance, or older than the events kept:
/// read [snapshot] and watch from its cursor.
final class SnapshotRequired extends WatchReply {
  const SnapshotRequired(this.snapshot);
  final HostSnapshot snapshot;
}

/// One consistent read of the host (taken without awaiting anything).
@immutable
class HostSnapshot {
  const HostSnapshot({
    required this.catalogEpoch,
    required this.instanceId,
    required this.generation,
    required this.current,
    required this.observed,
    required this.cursor,
    required this.accepting,
    required this.journalError,
  });

  final String catalogEpoch;
  final String instanceId;
  final int generation;

  /// The request running now.
  final Receipt? current;

  /// The resources as last read back by the host.
  final HostObservation? observed;
  final HostCursor cursor;
  final bool accepting;

  /// The journal could not be written after a request was accepted.
  final String? journalError;

  /// The deployment last confirmed running.
  String? get confirmedDeploymentId => observed?.core == 'on' ? observed?.deploymentId : null;
}

@immutable
class HelloReply {
  const HelloReply({
    required this.compatible,
    required this.instanceId,
    required this.operations,
    required this.maxPayloadBytes,
    required this.retention,
  });
  final bool compatible;
  final String instanceId;
  final List<String> operations;
  final int maxPayloadBytes;
  final Duration retention;
}

class AlreadyOwned implements Exception {
  const AlreadyOwned(this.detail);
  final String detail;
  @override
  String toString() => 'AlreadyOwned: $detail';
}

/// The journal is unreadable or of another format: the host does not take
/// the session (and leaves the file as it is).
class HostJournalError implements Exception {
  const HostJournalError(this.detail);
  final String detail;
  @override
  String toString() => 'HostJournalError: $detail';
}

/// The existing code that changes and reads the resources.
abstract interface class SessionExecutor {
  /// Why [command] cannot run now; null when it can. Asked only for new
  /// requests, after the duplicate check.
  Future<String?> unavailable(HostCommand command, Map<String, Object?> payload);

  /// Runs one command; the error the user sees, or null.
  Future<String?> execute(HostCommand command, Map<String, Object?> payload);

  /// Reads the resources back (the OS system proxy included).
  Future<HostObservation> observe();
}

enum _State { serving, draining, gone }

/// Who writes the session of one data directory (runtime contract §1): a
/// lock file held with an OS lock (another process) and a set of held paths
/// (this process). The old path and the session host write under the same
/// lock: the app takes it before its startup recovery and keeps it while it
/// runs, whichever of the two writes; a window without it writes nothing.
///
/// The host's journal writes and side effects run through [write]: letting
/// the lock go waits for those running and refuses any later one, so an
/// instance that lost the lock writes nothing after the next owner has it.
/// A write refused because its window let the session lock go: the
/// session is the next owner's.
class SessionLockLost extends StateError {
  SessionLockLost() : super('the session lock was let go');
}

class SessionLock {
  SessionLock._(this.path, this._file);

  static final _held = <String>{};

  final String path;
  final RandomAccessFile _file;
  Future<void>? _release;
  final _writes = <Future<void>>{};

  /// Held, and not being let go.
  bool get held => _release == null;

  /// Runs [body] as a write under this lock; refused once [release] began.
  Future<T> write<T>(Future<T> Function() body) {
    if (!held) return Future.error(SessionLockLost());
    final run = Future.sync(body);
    final ended = run.then<void>((_) {}, onError: (_) {});
    _writes.add(ended);
    ended.whenComplete(() => _writes.remove(ended));
    return run;
  }

  /// [AlreadyOwned] when another window (or this process) holds it.
  static Future<SessionLock> acquire(Directory dataDir) async {
    final dir = Directory('${dataDir.path}${Platform.pathSeparator}session');
    await dir.create(recursive: true);
    final path = File('${dir.path}${Platform.pathSeparator}host.lock').absolute.path;
    if (!_held.add(path)) throw const AlreadyOwned('held by this process');
    RandomAccessFile? f;
    try {
      f = await File(path).open(mode: FileMode.append);
      await f.lock(FileLock.exclusive);
    } catch (e) {
      _held.remove(path);
      try {
        await f?.close();
      } catch (_) {}
      throw AlreadyOwned('$e');
    }
    return SessionLock._(path, f);
  }

  /// Lets the lock go once the writes running under it ended.
  Future<void> release() => _release ??= _letGo(wait: true);

  /// The process was killed: the OS lets the lock go whatever still runs.
  @visibleForTesting
  Future<void> drop() => _release ??= _letGo(wait: false);

  Future<void> _letGo({required bool wait}) async {
    if (wait) await Future.wait(_writes.toList());
    try {
      await _file.unlock();
    } catch (_) {}
    try {
      await _file.close();
    } catch (_) {}
    _held.remove(path);
  }
}

class SessionHost {
  SessionHost._(this._dir, this.lock, this._exec, this._clock, this.instanceId, this._retention);

  static const maxPayloadBytes = 4096;
  static const maxQueue = 64;
  static const maxRetention = Duration(hours: 24);
  static const _maxTombstones = 1024;
  static const _maxHandoffs = 32;
  static const _maxEvents = 256;

  final Directory _dir;

  /// The session's lock: held by the app, which releases it.
  final SessionLock lock;
  final SessionExecutor _exec;
  final DateTime Function() _clock;
  final String instanceId;
  Duration _retention;

  var _state = _State.serving;
  var _closing = false;
  var _generation = 0;
  var _epoch = '';
  final _receipts = <String, Receipt>{};
  final _tombstones = <String, int>{};
  final _handoffs = <HandoffRecord>[];
  HostObservation? _observed;
  String? _currentKey;

  /// A journal write that had to go through did not: the host takes no new
  /// writes until a later write does (results kept back are then recorded).
  String? journalError;

  /// Results whose journal write failed: not published until written.
  final _unrecorded = <String, Receipt>{};

  final _events = ListQueue<HostEvent>();
  var _seq = 0;
  final _changes = StreamController<HostEvent>.broadcast();

  /// Requests are accepted one at a time, up to their receipt on disk.
  Future<void> _admitTail = Future<void>.value();
  Future<void> _tail = Future<void>.value();
  var _queued = 0;
  final _waiters = <String, Completer<Receipt>>{};

  /// Results that arrived after this instance was gone and were not recorded.
  @visibleForTesting
  int lateResultsDropped = 0;

  /// Takes the session for [dataDir] under [lock], recovers what an earlier
  /// instance left, and reads the resources back.
  static Future<SessionHost> open(
    Directory dataDir,
    SessionExecutor exec, {
    required SessionLock lock,
    DateTime Function()? clock,
    Duration retention = const Duration(minutes: 10),
    String from = 'legacy',
  }) async {
    if (!lock.held) throw StateError('the session lock is not held');
    final dir = Directory('${dataDir.path}${Platform.pathSeparator}session');
    final h = SessionHost._(dir, lock, exec, clock ?? DateTime.now, _newId(), retention);
    try {
      await h._load();
      await h._recover(from);
    } catch (_) {
      h._stop();
      rethrow;
    }
    return h;
  }

  static String _newId() {
    final r = Random.secure();
    return [for (var i = 0; i < 8; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }

  File get _journal => File('${_dir.path}${Platform.pathSeparator}host.json');

  int get generation => _generation;
  String get catalogEpoch => _epoch;
  bool get accepting => _state == _State.serving;
  bool get gone => _state == _State.gone;
  List<HandoffRecord> get handoffs => List.unmodifiable(_handoffs);
  Stream<HostEvent> get changes => _changes.stream;

  // ------------------------------------------------------------ journal

  Future<void> _load() async {
    final f = _journal;
    if (!await f.exists()) {
      _epoch = _newId();
      return;
    }
    try {
      final j = jsonDecode(await f.readAsString());
      if (j is! Map || j['format'] != hostJournalFormat) {
        throw HostJournalError('format ${j is Map ? j['format'] : '?'}');
      }
      _generation = j['generation'] as int;
      _epoch = j['catalogEpoch'] as String;
      for (final r in (j['receipts'] as List)) {
        final rec = Receipt.fromJson(r as Map);
        _receipts[_keyOf(rec.clientId, rec.requestId, rec.catalogEpoch)] = rec;
      }
      for (final t in (j['tombstones'] as List)) {
        _tombstones[(t as Map)['key'] as String] = t['generation'] as int;
      }
      for (final h in (j['handoffs'] as List)) {
        _handoffs.add(HandoffRecord.fromJson(h as Map));
      }
    } on HostJournalError {
      rethrow;
    } catch (e) {
      throw HostJournalError('$e');
    }
  }

  Map<String, Object?> _json(Map<String, Receipt> extra, HandoffRecord? handoff, String epoch) => {
    'format': hostJournalFormat,
    'generation': _generation,
    'catalogEpoch': epoch,
    'receipts': [
      for (final r in {..._receipts, ...extra}.values) r.toJson(),
    ],
    'tombstones': [
      for (final e in _tombstones.entries) {'key': e.key, 'generation': e.value},
    ],
    'handoffs': [
      for (final h in [..._handoffs, ?handoff]) h.toJson(),
    ],
  };

  Future<void> _saveTail = Future<void>.value();

  /// Tests: runs before each journal write ([point] names it); throwing
  /// fails the write, a pending future holds it.
  @visibleForTesting
  Future<void> Function(String point)? journalFault;

  /// Commits a change: one journal write at a time, each composed when it
  /// is its turn from what the writes before it published, with [pending]
  /// receipts, [handoff] and a new [epoch]. Once it is on disk these, and
  /// the results kept back before, are published in the same step, before
  /// the next write is composed. When it cannot be written nothing is
  /// published and it throws; with [keep] its receipts are kept back and the
  /// host takes no new writes until a later write records them.
  ///
  /// When [guard] is given, it is checked before writing and immediately
  /// before the atomic rename; if it returns false the write is aborted
  /// without modifying the journal or publishing [handoff], and this returns
  /// false. [onCommitted] runs synchronously right after the rename and
  /// in-memory publish while no other event can interleave.
  Future<bool> _commit(
    String point, {
    Map<String, Receipt> pending = const {},
    HandoffRecord? handoff,
    String? epoch,
    bool keep = false,
    bool Function()? guard,
    void Function()? onCommitted,
  }) {
    final run = _saveTail.then((_) async {
      if (guard != null && !guard()) return false;
      final carried = Map.of(_unrecorded);
      try {
        final body = jsonEncode(_json({...carried, ...pending}, handoff, epoch ?? _epoch));
        return await lock.write(() async {
          await journalFault?.call(point);
          if (guard != null && !guard()) return false;
          final tmp = File('${_journal.path}.tmp');
          await tmp.writeAsString(body, flush: true);
          if (guard != null && !guard()) {
            try {
              await tmp.delete();
            } catch (_) {}
            return false;
          }
          // Synchronous rename after the final guard check keeps the disk
          // publish and [onCommitted] in one isolate turn so no concurrent
          // release or close can invalidate a published handoff record.
          tmp.renameSync(_journal.path);
          journalError = null;
          if (epoch != null) _epoch = epoch;
          if (handoff != null) _addHandoff(handoff);
          for (final MapEntry(:key, :value) in carried.entries) {
            if (identical(_unrecorded[key], value)) {
              _unrecorded.remove(key);
              _publish(key, value);
            }
          }
          pending.forEach(_publish);
          onCommitted?.call();
          return true;
        });
      } catch (e) {
        if (keep) {
          _unrecorded.addAll(pending);
          journalError = '$e';
        }
        rethrow;
      }
    });
    _saveTail = run.then((_) {}, onError: (_) {});
    return run;
  }

  // ------------------------------------------------------------ events

  void _emit(String kind, {Receipt? r, String? label}) {
    final e = HostEvent(
      instanceId,
      ++_seq,
      kind,
      r?.generation ?? _generation,
      clientId: r?.clientId,
      requestId: r?.requestId,
      label: label,
    );
    _events.add(e);
    while (_events.length > _maxEvents) {
      _events.removeFirst();
    }
    if (!_changes.isClosed) _changes.add(e);
  }

  // ------------------------------------------------------------ read

  HelloReply hello({required int major, int minor = 0, Duration? retryWindow}) {
    final ok = major == hostProtocolMajor;
    if (ok && retryWindow != null && retryWindow > _retention) {
      _retention = retryWindow > maxRetention ? maxRetention : retryWindow;
    }
    return HelloReply(
      compatible: ok,
      instanceId: instanceId,
      operations: ok ? ['inspect', 'watch', 'submit', 'getResult', ...HostCommand.values.map((c) => c.wire)] : const [],
      maxPayloadBytes: maxPayloadBytes,
      retention: _retention,
    );
  }

  HostSnapshot inspect() => HostSnapshot(
    catalogEpoch: _epoch,
    instanceId: instanceId,
    generation: _generation,
    current: _currentKey == null ? null : _receipts[_currentKey],
    observed: _observed,
    cursor: (instanceId: instanceId, seq: _seq),
    accepting: accepting,
    journalError: journalError,
  );

  /// Events after [after]; [SnapshotRequired] when the cursor is of another
  /// instance or older than the events kept.
  WatchReply watch(HostCursor? after) {
    final first = _events.isEmpty ? _seq + 1 : _events.first.seq;
    if (after == null || after.instanceId != instanceId || after.seq > _seq || after.seq < first - 1) {
      return SnapshotRequired(inspect());
    }
    return HostEvents(
      [
        for (final e in _events)
          if (e.seq > after.seq) e,
      ],
      (instanceId: instanceId, seq: _seq),
    );
  }

  /// The receipt of a request; `expired` holds the generation of a request
  /// whose receipt was dropped.
  ({Receipt? receipt, int? expired}) getResult(String clientId, String requestId, String catalogEpoch) {
    final k = _keyOf(clientId, requestId, catalogEpoch);
    return (receipt: _receipts[k], expired: _tombstones[k]);
  }

  /// Completes with the receipt once its result is recorded; with an error
  /// when it could not be recorded, or the host is gone.
  Future<Receipt> settled(Receipt r) {
    final k = _keyOf(r.clientId, r.requestId, r.catalogEpoch);
    final now = _receipts[k];
    if (now == null) return Future.error(StateError('unknown request ${r.requestId}'));
    if (now.status.settled) return Future.value(now);
    return (_waiters[k] ??= Completer<Receipt>()).future;
  }

  /// Reads the resources back in the host's loop (after what is queued),
  /// and writes the journal again when a write had failed.
  Future<HostSnapshot> refresh() {
    final c = Completer<HostSnapshot>();
    _tail = _tail.then((_) async {
      if (gone) return c.completeError(StateError('host is gone'));
      await _readBack('observe');
      if (journalError != null) {
        try {
          await _commit('retry');
        } catch (e) {
          journalError = '$e';
        }
      }
      c.complete(inspect());
    });
    return c.future;
  }

  /// Reads the resources back and keeps what it read; a read that fails
  /// leaves them unknown (with why).
  Future<(HostObservation, String?)> _readBack(String label) async {
    HostObservation o;
    String? err;
    try {
      o = await _inZone(label, _exec.observe);
    } catch (e) {
      o = HostObservation.unknown;
      err = '$e';
    }
    if (!gone) {
      _observed = o;
      _emit('observed', label: err);
    }
    return (o, err);
  }

  // ------------------------------------------------------------ write

  static String _keyOf(String clientId, String requestId, String epoch) => '$clientId\u0000$requestId\u0000$epoch';

  /// The fields a command reads, in canonical form; null when malformed.
  /// Fields it does not know are left out (and out of the digest).
  static Map<String, Object?>? _normalize(HostCommand c, Map<String, Object?> p) {
    if (c != HostCommand.switchProfile) return const {};
    final id = p['profileId'];
    final solo = p['solo'];
    if (id is! int || (solo != null && solo is! int)) return null;
    return {'profileId': id, 'solo': solo};
  }

  Rejected _no(RejectCode c, [String? why, int? gen]) => Rejected(c, generation: gen ?? _generation, detail: why);

  /// Accepts a request: its receipt is on disk before [Accepted] is
  /// answered. Requests are taken one at a time: a retry that comes in while
  /// its request is being accepted waits for that receipt.
  Future<SubmitReply> submit(Envelope e) async {
    if (!accepting) return _no(RejectCode.notOwner);
    if (e.clientId.isEmpty || e.requestId.isEmpty) return _no(RejectCode.badEnvelope, 'ids');
    final cmd = HostCommand.parse(e.command);
    if (cmd == null) return _no(RejectCode.unknownCommand, e.command);
    final payload = _normalize(cmd, e.payload);
    if (payload == null) return _no(RejectCode.badEnvelope, 'payload');
    try {
      if (utf8.encode(jsonEncode(e.payload)).length > maxPayloadBytes) return _no(RejectCode.badEnvelope, 'size');
    } on JsonUnsupportedObjectError {
      return _no(RejectCode.badEnvelope, 'payload');
    }
    final body = jsonEncode(canonical({'command': cmd.wire, 'payload': payload}));
    final digest = sha256.convert(utf8.encode(body)).toString();
    final run = _admitTail.then((_) => _admit(e, cmd, payload, digest));
    _admitTail = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<SubmitReply> _admit(Envelope e, HostCommand cmd, Map<String, Object?> payload, String digest) async {
    if (!accepting) return _no(RejectCode.notOwner);
    if (e.catalogEpoch != _epoch) return _no(RejectCode.staleEpoch);
    final key = _keyOf(e.clientId, e.requestId, e.catalogEpoch);
    // The same request again: its receipt, whatever changed since.
    if (_receipts[key] case final old?) {
      return old.digest == digest ? Accepted(old, replay: true) : _no(RejectCode.idConflict, null, old.generation);
    }
    if (_tombstones[key] case final g?) return _no(RejectCode.expired, null, g);
    if (journalError case final j?) return _no(RejectCode.unavailable, 'journal: $j');
    // Only a new request is checked against the current state.
    if (e.expectedGeneration != _generation) return _no(RejectCode.staleGeneration);
    if (await _exec.unavailable(cmd, payload) case final why?) return _no(RejectCode.unavailable, why);
    // Again after the wait: a hand-back, a restore or a write of the app
    // may have come in.
    if (!accepting) return _no(RejectCode.notOwner);
    if (e.catalogEpoch != _epoch) return _no(RejectCode.staleEpoch);
    if (e.expectedGeneration != _generation) return _no(RejectCode.staleGeneration);
    if (_queued >= maxQueue) return _no(RejectCode.unavailable, 'busy');
    final r = Receipt(
      clientId: e.clientId,
      requestId: e.requestId,
      catalogEpoch: e.catalogEpoch,
      digest: digest,
      command: cmd.wire,
      payload: payload,
      generation: ++_generation,
      acceptedBy: instanceId,
      status: ReceiptStatus.accepted,
      acceptedAt: _now,
      before: _observed,
    );
    _compact();
    try {
      await _commit('accept', pending: {key: r});
    } catch (err) {
      // Not accepted: no receipt exists. The generation stays used.
      return _no(RejectCode.unavailable, 'journal: $err');
    }
    _queued++;
    _tail = _tail.then((_) => _run(key, cmd));
    return Accepted(r);
  }

  Future<void> _run(String key, HostCommand cmd) async {
    _queued--;
    if (gone) return;
    var r = _receipts[key]!;
    // Accepted on data that were replaced since, or the app quits: no side
    // effect at all.
    final skip = r.catalogEpoch != _epoch
        ? 'the profile data were restored before its turn; not run'
        : _closing
        ? 'the app quit before its turn; not run'
        : null;
    if (skip != null) {
      return _finish(key, r.settle(ReceiptStatus.failed, by: instanceId, at: _now, after: _observed, error: skip));
    }
    _currentKey = key;
    r = _put(key, r.settle(ReceiptStatus.running, by: instanceId, at: _now));
    _emit('running', r: r);
    String? err;
    final scope = recordCapture ? CaptureScope._(this, cmd.wire, r.generation, key) : null;
    try {
      err = await lock.write(
        () => _inZone('${cmd.wire}#${r.generation}', () => _exec.execute(cmd, r.payload), scope: scope),
      );
    } catch (e) {
      err = '$e';
    }
    final (after, readErr) = await _readBack('observe#${r.generation}');
    if (gone) {
      // This instance no longer owns the session: its result is not written.
      lateResultsDropped++;
      return;
    }
    _currentKey = null;
    err ??= readErr ?? scope?._failure(after);
    await _finish(
      key,
      r.settle(
        err == null ? ReceiptStatus.succeeded : ReceiptStatus.failed,
        by: instanceId,
        at: _now,
        after: after,
        error: err,
        captureWrites: scope?._recorded,
      ),
    );
  }

  /// Records a result; it is published once on disk. When it cannot be
  /// written it is kept back: not published (a waiter learns it was not
  /// recorded) until a later write records it.
  Future<void> _finish(String key, Receipt done) async {
    try {
      await _commit('settle', pending: {key: done}, keep: true);
    } catch (e) {
      _waiters.remove(key)?.completeError(HostJournalError('result not recorded: $e'));
    }
  }

  void _publish(String key, Receipt r) {
    _receipts[key] = r;
    _emit(r.status.settled ? 'settled' : r.status.name, r: r);
    if (r.status.settled) _waiters.remove(key)?.complete(r);
  }

  Receipt _put(String key, Receipt r) => _receipts[key] = r;
  int get _now => _clock().millisecondsSinceEpoch;

  /// Drops the receipts settled longer ago than the retention; a retry of
  /// one of them is rejected with its old generation.
  void _compact() {
    final cut = _now - _retention.inMilliseconds;
    _receipts.removeWhere((k, r) {
      final old = r.status.settled && (r.settledAt ?? r.acceptedAt) < cut;
      if (old) _tombstones[k] = r.generation;
      return old;
    });
    while (_tombstones.length > _maxTombstones) {
      _tombstones.remove(_tombstones.keys.first);
    }
  }

  Future<T> _inZone<T>(String label, Future<T> Function() body, {CaptureScope? scope}) => runZoned(
    body,
    zoneValues: {sessionWriterKey: 'host:$instanceId:$label', _captureScopeKey: ?scope},
  );

  /// M4-WIN-02, off by default: the capture writes of every host write are
  /// recorded in a receipt (commands in their own; internal writes,
  /// emergency releases and the exit in one written pending before their
  /// first capture write), and the session is not handed back while the
  /// capture reads unknown.
  bool recordCapture = false;

  CaptureScope? _scope(String command, [int? generation]) =>
      recordCapture ? CaptureScope._(this, command, generation ?? _generation) : null;
  var _captureReceipts = 0;

  Future<String> _pendingCaptureReceipt(String command, int generation) async {
    // Not [accepting]: releases and the exit write while a hand-back or the
    // exit drains.
    if (gone) throw StateError('session host is gone');
    final r = Receipt(
      clientId: 'host:$instanceId',
      requestId: '$command#${++_captureReceipts}',
      catalogEpoch: _epoch,
      digest: '',
      command: command,
      payload: const {},
      generation: generation,
      acceptedBy: instanceId,
      status: ReceiptStatus.accepted,
      acceptedAt: _now,
      before: _observed,
    );
    final key = _keyOf(r.clientId, r.requestId, r.catalogEpoch);
    _compact();
    await _commit('accept', pending: {key: r});
    return key;
  }

  /// Settles the pending receipt of [scope], if it wrote one: failed with
  /// [error], or with what its capture writes did not do.
  Future<void> _settleCapture(CaptureScope? scope, HostObservation after, String? error) async {
    final key = scope?._key;
    if (scope == null || key == null || gone) return;
    final why = error ?? scope._failure(after);
    await _finish(
      key,
      _receipts[key]!.settle(
        why == null ? ReceiptStatus.succeeded : ReceiptStatus.failed,
        by: instanceId,
        at: _now,
        after: after,
        error: why,
        captureWrites: scope._recorded,
      ),
    );
  }

  /// A write the app makes on its own (the system proxy switch, a reload,
  /// editing the running profile, the auto engine, restoring a backup): in
  /// the same loop, with a generation of its own written before it runs;
  /// the resources are read back before it completes.
  Future<T> runInternal<T>(String label, Future<T> Function() body) {
    if (!accepting) return Future.error(StateError('session host is not accepting writes'));
    if (journalError case final j?) return Future.error(StateError('session host journal: $j'));
    final gen = ++_generation;
    _emit('internal', label: label);
    _queued++;
    final c = Completer<T>();
    _tail = _tail.then((_) async {
      _queued--;
      if (gone || _closing) return c.completeError(StateError('session host is ${gone ? 'gone' : 'closing'}'));
      final scope = _scope('internal:$label', gen);
      try {
        await _commit('internal');
        final v = await lock.write(() => _inZone('$label#$gen', body, scope: scope));
        final (after, readErr) = await _readBack('observe#$gen');
        await _settleCapture(scope, after, readErr);
        c.complete(v);
      } catch (e, s) {
        final (after, _) = await _readBack('observe#$gen');
        await _settleCapture(scope, after, '$e');
        c.completeError(e, s);
      }
    });
    return c.future;
  }

  /// Releases running now ([emergency]); a hand-back waits for them.
  final _releases = <Future<void>>{};
  var _releasesStarted = 0;

  /// A release that cannot wait for the queue (the core exited): runs now,
  /// under this host; the resources are read back after it.
  Future<T> emergency<T>(String label, Future<T> Function() body) {
    _emit('emergency', label: label);
    _releasesStarted++;
    final scope = _scope('emergency:$label');
    final run = () async {
      String? failed;
      try {
        return await lock.write(() => _inZone('emergency:$label', body, scope: scope));
      } catch (e) {
        failed = '$e';
        rethrow;
      } finally {
        if (!gone) {
          final (after, readErr) = await _readBack('observe:$label');
          await _settleCapture(scope, after, failed ?? readErr);
        }
      }
    }();
    final ended = run.then<void>((_) {}, onError: (_) {});
    _releases.add(ended);
    ended.whenComplete(() => _releases.remove(ended));
    return run;
  }

  /// The profile data are about to be replaced: the new epoch is written
  /// first, and only then taken (requests accepted before no longer run,
  /// new ones need it). Throws when it cannot be written: the old epoch
  /// stays, and the data must not be replaced.
  Future<void> rotateEpoch() async {
    await _commit('epoch', epoch: _newId());
    _emit('epoch');
  }

  // ------------------------------------------------------------ ownership

  /// Requests an earlier instance accepted and did not finish are not run
  /// again: they become interrupted, and the resources are read back.
  Future<void> _recover(String from) async {
    final open = [
      for (final e in _receipts.entries)
        if (!e.value.status.settled) e.key,
    ];
    final (obs, err) = await _readBack('recover');
    for (final k in open) {
      _put(
        k,
        _receipts[k]!.settle(
          ReceiptStatus.interrupted,
          by: instanceId,
          at: _now,
          after: obs,
          error: 'the host ended before its result was recorded; not run again',
        ),
      );
    }
    final rec = HandoffRecord(
      at: _now,
      from: from,
      to: 'host:$instanceId',
      generation: _generation,
      observed: obs,
      unsettled: open.length,
      error: err,
    );
    await _commit('recover', handoff: rec);
    _emit('recovered');
  }

  void _addHandoff(HandoffRecord h) {
    _handoffs.add(h);
    while (_handoffs.length > _maxHandoffs) {
      _handoffs.removeAt(0);
    }
  }

  /// Waits for the requests being accepted, everything queued (what those
  /// add included) and the releases running.
  Future<void> _drain() async {
    for (;;) {
      final t = _tail;
      await _admitTail;
      await t;
      await Future.wait(_releases.toList());
      if (identical(t, _tail) && _releases.isEmpty) return;
    }
  }

  int get _unsettled =>
      _receipts.entries.where((e) => !e.value.status.settled && !_unrecorded.containsKey(e.key)).length;

  /// Set while a hand-back runs; [close] waits for it.
  Future<void>? _handingBack;

  /// Gives the session back to the old path: stops taking writes, lets
  /// everything accepted and every release run to its end, reads the
  /// resources back and records the handoff. Unless every resource reads
  /// known and the record is on disk, the host keeps the session (and
  /// throws): what it accepted is done, its journal and the resources stay
  /// as they are.
  Future<HandoffRecord> handBack({String to = 'legacy'}) async {
    if (!accepting) throw StateError('session host is not serving');
    _state = _State.draining;
    _emit('draining');
    final done = Completer<void>();
    _handingBack = done.future;
    try {
      for (;;) {
        await _drain();
        // The app quits meanwhile: its exit runs as the host's last write.
        if (_closing) throw StateError('the app quits; the session is not handed back');
        final started = _releasesStarted;
        final (obs, err) = await _readBack('handback');
        // A release came in while reading: read again after it.
        if (started != _releasesStarted) continue;
        if (err != null || !obs.verified) throw StateError('the resources could not be read back: ${err ?? obs}');
        if (recordCapture && obs.capture == 'unknown') {
          throw StateError('the capture could not be read back: ${obs.captureEvidence}');
        }
        if (_unsettled != 0) throw StateError('unsettled requests remain: $_unsettled');
        final rec = HandoffRecord(
          at: _now,
          from: 'host:$instanceId',
          to: to,
          generation: _generation,
          observed: obs,
          unsettled: _unsettled,
        );
        // Only publish the handoff record if no release or close arrived before
        // the atomic rename; stop in the same turn once it lands so a failed
        // hand-back can never leave a verified `legacy` record behind.
        final committed = await _commit(
          'handoff',
          handoff: rec,
          guard: () => started == _releasesStarted && !_closing,
          onCommitted: () {
            _emit('handback');
            _stop();
          },
        );
        if (!committed) continue;
        return rec;
      }
    } catch (e) {
      if (!gone && !_closing) {
        _state = _State.serving;
        _emit('serving', label: '$e');
      }
      rethrow;
    } finally {
      _handingBack = null;
      done.complete();
    }
  }

  /// The app quits (with [last], the exit's releases) or ends: no new
  /// writes; what was accepted and has not started is not run (recorded as
  /// failed); what runs ends. A hand-back already past its checks ends
  /// first: when it gave the session back, [last] is not run here and this
  /// answers false (the old path owns the exit). Otherwise [last] runs as
  /// the host's last write, the resources are read back and the handoff to
  /// `exit` is recorded when it can be. The lock stays with the app.
  Future<bool> close({Future<void> Function()? last}) async {
    if (gone) return false;
    _closing = true;
    if (_state == _State.serving) _state = _State.draining;
    _emit('closing');
    await _handingBack;
    if (gone) return false;
    final scope = last == null ? null : _scope('exit');
    String? failed;
    try {
      await _drain();
      if (last != null && !gone) await lock.write(() => _inZone('exit', last, scope: scope));
    } catch (e) {
      failed = '$e';
      rethrow;
    } finally {
      if (last != null && !gone) {
        final (obs, err) = await _readBack('exit');
        // Settled before the handoff, which counts what is unsettled.
        try {
          await _settleCapture(scope, obs, failed ?? err);
        } catch (_) {}
        final rec = HandoffRecord(
          at: _now,
          from: 'host:$instanceId',
          to: 'exit',
          generation: _generation,
          observed: obs,
          unsettled: _unsettled,
          error: err,
        );
        try {
          await _commit('handoff', handoff: rec);
        } catch (_) {}
      }
      _stop();
    }
    return last != null;
  }

  /// The process was killed: nothing more is written by this instance.
  @visibleForTesting
  Future<void> abandon() async => _stop();

  void _stop() {
    if (gone) return;
    _state = _State.gone;
    for (final w in _waiters.values) {
      w.completeError(StateError('session host is gone'));
    }
    _waiters.clear();
    unawaited(_changes.close());
  }
}
