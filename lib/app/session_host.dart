// M3-WIN-01: the single user-mode session host for the Windows ordinary
// proxy (docs/architecture/runtime-contract.md §1, §2, §4). While it owns
// the session, connect, reload, switch, disconnect and every other write of
// the core and the system proxy run in its one serial loop; it keeps the
// generation, the request receipts, the event cursor and the last re-read
// of the resources, and it is the only one that writes them. The side
// effects themselves stay in the existing code (AppState / ConfigApplier),
// which the host calls through [SessionExecutor].
//
// Ownership is exclusive per data directory: a lock file held with an OS
// lock (another process) and a set of held paths (this process). A second
// owner gets [AlreadyOwned]. The journal is a JSON file next to the lock,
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
  const HostObservation({required this.core, this.deploymentId, required this.systemProxy, this.osProxyOwner});

  /// `ResourceState` names.
  final String core;
  final String systemProxy;

  /// `<applied_configs.id>:<content hash>` of the deployment the core serves.
  final String? deploymentId;

  /// Who the OS read says set the system proxy (`SysProxyOwner` name);
  /// null when it was not read (not supported).
  final String? osProxyOwner;

  /// Every resource is known (none `unknown`).
  bool get verified => core != 'unknown' && systemProxy != 'unknown' && osProxyOwner != 'unknown';

  Map<String, Object?> toJson() => {
    'core': core,
    'deploymentId': deploymentId,
    'systemProxy': systemProxy,
    'osProxyOwner': osProxyOwner,
  };

  static HostObservation? fromJson(Object? j) => j is Map
      ? HostObservation(
          core: '${j['core']}',
          deploymentId: j['deploymentId'] as String?,
          systemProxy: '${j['systemProxy']}',
          osProxyOwner: j['osProxyOwner'] as String?,
        )
      : null;

  @override
  String toString() => 'core=$core deployment=$deploymentId systemProxy=$systemProxy os=$osProxyOwner';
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

  Receipt settle(ReceiptStatus s, {required String by, required int at, HostObservation? after, String? error}) =>
      Receipt(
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

class SessionHost {
  SessionHost._(this._dir, this._lockPath, this._lock, this._exec, this._clock, this.instanceId, this._retention);

  static final _held = <String>{};

  static const maxPayloadBytes = 4096;
  static const maxQueue = 64;
  static const maxRetention = Duration(hours: 24);
  static const _maxTombstones = 1024;
  static const _maxHandoffs = 32;
  static const _maxEvents = 256;

  final Directory _dir;
  final String _lockPath;
  final RandomAccessFile _lock;
  final SessionExecutor _exec;
  final DateTime Function() _clock;
  final String instanceId;
  Duration _retention;

  var _state = _State.serving;
  var _generation = 0;
  var _epoch = '';
  final _receipts = <String, Receipt>{};
  final _tombstones = <String, int>{};
  final _handoffs = <HandoffRecord>[];
  HostObservation? _observed;
  String? _currentKey;
  String? journalError;

  final _events = ListQueue<HostEvent>();
  var _seq = 0;
  final _changes = StreamController<HostEvent>.broadcast();

  Future<void> _tail = Future<void>.value();
  var _queued = 0;
  final _waiters = <String, Completer<Receipt>>{};

  /// Results that arrived after this instance was gone and were not recorded.
  @visibleForTesting
  int lateResultsDropped = 0;

  /// Takes the session for [dataDir], recovers what an earlier instance
  /// left, and reads the resources back.
  static Future<SessionHost> open(
    Directory dataDir,
    SessionExecutor exec, {
    DateTime Function()? clock,
    Duration retention = const Duration(minutes: 10),
    String from = 'legacy',
  }) async {
    final dir = Directory('${dataDir.path}${Platform.pathSeparator}session');
    await dir.create(recursive: true);
    final lockPath = File('${dir.path}${Platform.pathSeparator}host.lock').absolute.path;
    if (!_held.add(lockPath)) throw const AlreadyOwned('held by this process');
    RandomAccessFile? lock;
    try {
      lock = await File(lockPath).open(mode: FileMode.append);
      await lock.lock(FileLock.exclusive);
    } catch (e) {
      _held.remove(lockPath);
      try {
        await lock?.close();
      } catch (_) {}
      throw AlreadyOwned('$e');
    }
    final h = SessionHost._(dir, lockPath, lock, exec, clock ?? DateTime.now, _newId(), retention);
    try {
      await h._load();
      await h._recover(from);
    } catch (_) {
      await h._release();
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

  Map<String, Object?> _json() => {
    'format': hostJournalFormat,
    'generation': _generation,
    'catalogEpoch': _epoch,
    'receipts': [for (final r in _receipts.values) r.toJson()],
    'tombstones': [
      for (final e in _tombstones.entries) {'key': e.key, 'generation': e.value},
    ],
    'handoffs': [for (final h in _handoffs) h.toJson()],
  };

  Future<void> _saveTail = Future<void>.value();

  /// Writes the whole journal (in order with other writes). Throws when it
  /// could not be written.
  Future<void> _save() {
    final body = jsonEncode(_json());
    final run = _saveTail.then((_) async {
      final tmp = File('${_journal.path}.tmp');
      await tmp.writeAsString(body, flush: true);
      await tmp.rename(_journal.path);
    });
    _saveTail = run.catchError((_) {});
    return run;
  }

  /// [_save] after the request was accepted: a failure is reported in the
  /// snapshot (after a restart the request reads as interrupted).
  Future<void> _saveLater() async {
    try {
      await _save();
      journalError = null;
    } catch (e) {
      journalError = '$e';
    }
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

  /// Completes with the receipt once the request has a result.
  Future<Receipt> settled(Receipt r) {
    final k = _keyOf(r.clientId, r.requestId, r.catalogEpoch);
    final now = _receipts[k];
    if (now == null) return Future.error(StateError('unknown request ${r.requestId}'));
    if (now.status.settled) return Future.value(now);
    return (_waiters[k] ??= Completer<Receipt>()).future;
  }

  /// Reads the resources back in the host's loop (after what is queued).
  Future<HostSnapshot> refresh() {
    final c = Completer<HostSnapshot>();
    _tail = _tail.then((_) async {
      if (gone) return c.completeError(StateError('host is gone'));
      try {
        _observed = await _inZone('observe', _exec.observe);
        _emit('observed');
      } catch (e) {
        _observed = HostObservation(
          core: _observed?.core ?? 'unknown',
          systemProxy: 'unknown',
          osProxyOwner: 'unknown',
        );
        _emit('observed', label: '$e');
      }
      c.complete(inspect());
    });
    return c.future;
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

  Future<SubmitReply> submit(Envelope e) async {
    Rejected no(RejectCode c, [String? why, int? gen]) => Rejected(c, generation: gen ?? _generation, detail: why);
    if (!accepting) return no(RejectCode.notOwner);
    if (e.clientId.isEmpty || e.requestId.isEmpty) return no(RejectCode.badEnvelope, 'ids');
    final cmd = HostCommand.parse(e.command);
    if (cmd == null) return no(RejectCode.unknownCommand, e.command);
    final payload = _normalize(cmd, e.payload);
    if (payload == null) return no(RejectCode.badEnvelope, 'payload');
    final body = jsonEncode(canonical({'command': cmd.wire, 'payload': payload}));
    try {
      if (utf8.encode(jsonEncode(e.payload)).length > maxPayloadBytes) return no(RejectCode.badEnvelope, 'size');
    } on JsonUnsupportedObjectError {
      return no(RejectCode.badEnvelope, 'payload');
    }
    if (e.catalogEpoch != _epoch) return no(RejectCode.staleEpoch);
    final key = _keyOf(e.clientId, e.requestId, e.catalogEpoch);
    final digest = sha256.convert(utf8.encode(body)).toString();
    // The same request again: its receipt, whatever changed since.
    if (_receipts[key] case final old?) {
      return old.digest == digest ? Accepted(old, replay: true) : no(RejectCode.idConflict, null, old.generation);
    }
    if (_tombstones[key] case final g?) return no(RejectCode.expired, null, g);
    // Only a new request is checked against the current state.
    if (e.expectedGeneration != _generation) return no(RejectCode.staleGeneration);
    if (await _exec.unavailable(cmd, payload) case final why?) return no(RejectCode.unavailable, why);
    // Again after the wait: the same key or another request may have come in.
    if (!accepting) return no(RejectCode.notOwner);
    if (_receipts[key] case final old?) {
      return old.digest == digest ? Accepted(old, replay: true) : no(RejectCode.idConflict, null, old.generation);
    }
    if (e.expectedGeneration != _generation) return no(RejectCode.staleGeneration);
    if (_queued >= maxQueue) return no(RejectCode.unavailable, 'busy');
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
      acceptedAt: _clock().millisecondsSinceEpoch,
      before: _observed,
    );
    _receipts[key] = r;
    _compact();
    try {
      await _save();
    } catch (err) {
      // Not accepted: no receipt survives a restart. The generation stays
      // used.
      _receipts.remove(key);
      return no(RejectCode.unavailable, 'journal: $err');
    }
    _emit('accepted', r: r);
    _queued++;
    _tail = _tail.then((_) => _run(key, cmd));
    return Accepted(r);
  }

  Future<void> _run(String key, HostCommand cmd) async {
    _queued--;
    var r = _receipts[key]!;
    if (gone) return;
    _currentKey = key;
    r = _put(key, r.settle(ReceiptStatus.running, by: instanceId, at: _now));
    await _saveLater();
    _emit('running', r: r);
    String? err;
    HostObservation? after;
    try {
      err = await _inZone('${cmd.wire}#${r.generation}', () => _exec.execute(cmd, r.payload));
    } catch (e) {
      err = '$e';
    }
    try {
      after = await _inZone('observe#${r.generation}', _exec.observe);
    } catch (e) {
      after = const HostObservation(core: 'unknown', systemProxy: 'unknown', osProxyOwner: 'unknown');
      err ??= '$e';
    }
    if (gone) {
      // This instance no longer owns the session: its result is not written.
      lateResultsDropped++;
      return;
    }
    _currentKey = null;
    _observed = after;
    r = _put(
      key,
      r.settle(
        err == null ? ReceiptStatus.succeeded : ReceiptStatus.failed,
        by: instanceId,
        at: _now,
        after: after,
        error: err,
      ),
    );
    await _saveLater();
    _emit('settled', r: r);
    _waiters.remove(key)?.complete(r);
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

  Future<T> _inZone<T>(String label, Future<T> Function() body) =>
      runZoned(body, zoneValues: {sessionWriterKey: 'host:$instanceId:$label'});

  /// A write the app makes on its own (editing the running profile, the
  /// auto engine, restoring a backup): in the same loop, with a generation
  /// of its own.
  Future<T> runInternal<T>(String label, Future<T> Function() body) {
    if (!accepting) return Future.error(StateError('session host is not accepting writes'));
    final gen = ++_generation;
    unawaited(_saveLater());
    _emit('internal', label: label);
    _queued++;
    final c = Completer<T>();
    _tail = _tail.then((_) async {
      _queued--;
      if (gone) return c.completeError(StateError('session host is gone'));
      try {
        c.complete(await _inZone('$label#$gen', body));
      } catch (e, s) {
        c.completeError(e, s);
      }
    });
    return c.future;
  }

  /// A release that cannot wait for the queue (the core exited, the app
  /// quits): runs now, under this host.
  Future<T> emergency<T>(String label, Future<T> Function() body) {
    _emit('emergency', label: label);
    return _inZone('emergency:$label', body);
  }

  /// The profile data were replaced: requests made before can no longer act.
  Future<void> rotateEpoch() async {
    _epoch = _newId();
    _emit('epoch');
    await _saveLater();
  }

  // ------------------------------------------------------------ ownership

  /// Requests an earlier instance accepted and did not finish are not run
  /// again: they become interrupted, and the resources are read back.
  Future<void> _recover(String from) async {
    final open = [
      for (final e in _receipts.entries)
        if (!e.value.status.settled) e.key,
    ];
    HostObservation? obs;
    String? err;
    try {
      obs = await _inZone('recover', _exec.observe);
    } catch (e) {
      err = '$e';
    }
    _observed = obs;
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
    _addHandoff(
      HandoffRecord(
        at: _now,
        from: from,
        to: 'host:$instanceId',
        generation: _generation,
        observed: obs,
        unsettled: open.length,
        error: err,
      ),
    );
    await _save();
    _emit('recovered');
  }

  void _addHandoff(HandoffRecord h) {
    _handoffs.add(h);
    while (_handoffs.length > _maxHandoffs) {
      _handoffs.removeAt(0);
    }
  }

  /// Gives the session back to the old path: stops taking writes, lets
  /// everything accepted run to its end, reads the resources back, records
  /// the handoff and releases the lock.
  Future<HandoffRecord> handBack({String to = 'legacy'}) async {
    if (!accepting) throw StateError('session host is not serving');
    _state = _State.draining;
    _emit('draining');
    await _tail;
    HostObservation? obs;
    String? err;
    try {
      obs = await _inZone('handback', _exec.observe);
    } catch (e) {
      err = '$e';
    }
    _observed = obs ?? _observed;
    final rec = HandoffRecord(
      at: _now,
      from: 'host:$instanceId',
      to: to,
      generation: _generation,
      observed: obs,
      unsettled: _receipts.values.where((r) => !r.status.settled).length,
      error: err,
    );
    _addHandoff(rec);
    await _saveLater();
    _emit('handback');
    await _release();
    return rec;
  }

  /// Lets go of the lock without a handoff (the app ends).
  Future<void> close() => _release();

  /// The process was killed: nothing more is written by this instance.
  @visibleForTesting
  Future<void> abandon() => _release();

  Future<void> _release() async {
    if (gone) return;
    _state = _State.gone;
    for (final w in _waiters.values) {
      w.completeError(StateError('session host is gone'));
    }
    _waiters.clear();
    try {
      await _lock.unlock();
    } catch (_) {}
    try {
      await _lock.close();
    } catch (_) {}
    _held.remove(_lockPath);
    await _changes.close();
  }
}
