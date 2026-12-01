import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Durable, fail-closed recovery barrier stored on disk (`recovery-barrier.json`).
///
/// Once activated, new deployment takeovers MUST be refused until actual system
/// state is verified clean and [RecoveryBarrier.clear] is explicitly called with
/// `verified: true`.
///
/// Corrupt or tampered barrier files are NEVER deleted automatically; they fail
/// closed as active (`BARRIER_CORRUPT`) and preserve the original file on disk
/// for diagnosis (P1-04).
class RecoveryBarrierRecord {
  const RecoveryBarrierRecord({
    required this.version,
    required this.active,
    required this.reason,
    required this.message,
    required this.source,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.journalPath,
    this.details = const {},
    this.corrupt = false,
  });

  static const currentVersion = 1;

  final int version;
  final bool active;

  /// Stable machine code: 'RESTORE_IN_PROGRESS' | 'JOURNAL_CORRUPT' |
  /// 'BACKUP_CORRUPT' | 'RESTORE_FAILED' | 'RESTORE_VERIFICATION_FAILED' |
  /// 'SYSPROXY_RECOVERY_FAILED' | 'TUN_RECOVERY_FAILED' |
  /// 'DEPLOYMENT_INCONSISTENT' | 'BARRIER_CORRUPT'
  final String reason;
  final String message;
  final String source;
  final int createdAtMs;
  final int updatedAtMs;
  final String? journalPath;
  final Map<String, Object?> details;
  final bool corrupt;

  Map<String, Object?> _canonicalBody() => {
        'version': version,
        'active': active,
        'reason': reason,
        'message': message,
        'source': source,
        'createdAtMs': createdAtMs,
        'updatedAtMs': updatedAtMs,
        if (journalPath != null) 'journalPath': journalPath,
        'details': _canonicalize(details),
      };

  Map<String, Object?> toJson() {
    final body = _canonicalBody();
    final checksum = sha256.convert(utf8.encode(jsonEncode(body))).toString();
    return {
      ...body,
      'checksum': checksum,
    };
  }

  static RecoveryBarrierRecord? tryParseVerified(String rawText, {String? filePath}) {
    final Object? decoded;
    try {
      decoded = jsonDecode(rawText);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final map = Map<String, Object?>.from(decoded);
    final ver = map['version'];
    final active = map['active'];
    final reason = map['reason'];
    final message = map['message'];
    final source = map['source'];
    final createdAtMs = map['createdAtMs'];
    final updatedAtMs = map['updatedAtMs'];
    final checksum = map['checksum'];
    if (ver is! int ||
        ver != currentVersion ||
        active is! bool ||
        reason is! String ||
        reason.isEmpty ||
        message is! String ||
        source is! String ||
        createdAtMs is! num ||
        updatedAtMs is! num ||
        checksum is! String ||
        checksum.isEmpty) {
      return null;
    }
    final rawDetails = map['details'];
    final details = rawDetails is Map ? Map<String, Object?>.from(rawDetails) : const <String, Object?>{};
    final record = RecoveryBarrierRecord(
      version: ver,
      active: active,
      reason: reason,
      message: message,
      source: source,
      createdAtMs: createdAtMs.toInt(),
      updatedAtMs: updatedAtMs.toInt(),
      journalPath: map['journalPath'] as String?,
      details: details,
    );
    final expected = sha256.convert(utf8.encode(jsonEncode(record._canonicalBody()))).toString();
    if (expected != checksum) return null;
    return record;
  }

  Map<String, Object?> toDiagnosticsJson() => {
        'version': version,
        'active': active,
        'reason': reason,
        'message': message,
        'source': source,
        'createdAtMs': createdAtMs,
        'updatedAtMs': updatedAtMs,
        if (journalPath != null) 'journalPath': journalPath,
        if (details.isNotEmpty) 'details': details,
        if (corrupt) 'corrupt': true,
      };
}

class RecoveryBarrier {
  RecoveryBarrier(this.dataDir)
      : file = File('${dataDir.path}${Platform.pathSeparator}recovery-barrier.json');

  final Directory dataDir;
  final File file;

  /// Reads the barrier state fail-closed.
  ///
  /// Returns `null` ONLY when no barrier file exists on disk. If the file exists
  /// but is unreadable, malformed, or fails checksum verification, it is NEVER
  /// deleted and returns an active corrupt record (`BARRIER_CORRUPT`).
  Future<RecoveryBarrierRecord?> read() async {
    if (!await file.exists()) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final raw = await file.readAsString();
      final parsed = RecoveryBarrierRecord.tryParseVerified(raw, filePath: file.path);
      if (parsed == null) {
        return RecoveryBarrierRecord(
          version: RecoveryBarrierRecord.currentVersion,
          active: true,
          reason: 'BARRIER_CORRUPT',
          message: 'recovery barrier file is corrupt or failed integrity check',
          source: 'barrier_read',
          createdAtMs: now,
          updatedAtMs: now,
          journalPath: file.path,
          corrupt: true,
        );
      }
      return parsed.active ? parsed : null;
    } catch (e) {
      return RecoveryBarrierRecord(
        version: RecoveryBarrierRecord.currentVersion,
        active: true,
        reason: 'BARRIER_UNREADABLE',
        message: 'failed to read recovery barrier: $e',
        source: 'barrier_read',
        createdAtMs: now,
        updatedAtMs: now,
        journalPath: file.path,
        corrupt: true,
      );
    }
  }

  Future<bool> isActive() async => (await read()) != null;

  /// Persists an active barrier atomically (tmp + flush + rename).
  ///
  /// If an existing corrupt barrier file is present, preserves a forensic copy
  /// (`recovery-barrier.corrupt-<ts>.json`) before replacing so original evidence
  /// is never lost.
  Future<RecoveryBarrierRecord> activate({
    required String reason,
    required String message,
    required String source,
    String? journalPath,
    Map<String, Object?> details = const {},
  }) async {
    await file.parent.create(recursive: true);
    final now = DateTime.now().millisecondsSinceEpoch;
    int createdAt = now;
    if (await file.exists()) {
      try {
        final raw = await file.readAsString();
        final existing = RecoveryBarrierRecord.tryParseVerified(raw);
        if (existing != null) {
          createdAt = existing.createdAtMs;
        } else {
          // Preserve corrupt original before writing updated diagnostic barrier.
          final copy = File('${file.path}.corrupt-$now');
          if (!await copy.exists()) {
            await copy.writeAsString(raw, flush: true);
          }
        }
      } catch (_) {}
    }
    final record = RecoveryBarrierRecord(
      version: RecoveryBarrierRecord.currentVersion,
      active: true,
      reason: reason,
      message: message,
      source: source,
      createdAtMs: createdAt,
      updatedAtMs: now,
      journalPath: journalPath,
      details: details,
    );
    final tmp = File('${file.path}.tmp.$now');
    await tmp.writeAsString(jsonEncode(record.toJson()), flush: true);
    await tmp.rename(file.path);
    return record;
  }

  /// Releases the barrier ONLY when the caller proves post-recovery verification
  /// succeeded (`verified: true`).
  Future<void> clear({required bool verified}) async {
    if (!verified) {
      throw StateError('Refusing to clear recovery barrier without verified recovery');
    }
    if (await file.exists()) {
      await file.delete();
    }
  }
}

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => '$k').toList()..sort();
    return {for (final k in keys) k: _canonicalize(value[k])};
  }
  if (value is List) {
    return [for (final item in value) _canonicalize(item)];
  }
  return value;
}
