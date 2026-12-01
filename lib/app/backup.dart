import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../data/db.dart';
import '../data/profile_repo.dart';
import '../l10n/l10n.dart';
import 'recovery_barrier.dart';
import 'settings.dart';

/// Backup and restore (SPEC F-SET-8, M5 / data-contract §4).
///
/// A zip with only relative paths, so it restores into a fresh install whose
/// directories differ:
///
///     manifest.json   format (v1 or v2), app schema version, catalogEpoch,
///                     member sizes & SHA-256 digests (v2)
///     db.json         every table as rows (ids kept, so all references hold)
///     settings.json   app settings (excluding local secrets like webdav.pass)
///     files/raw/...   subscription / local profile source text
///     files/mihomo/...provider caches (optional; not geodata)
///
/// Encryption happens outside this file, in the core (core/tools/seal.go).
const backupFormat = 2;

/// Security / DoS preflight limits enforced before unpacking (DATA-08).
const defaultMaxBackupFiles = 2000;
const defaultMaxBackupMemberBytes = 32 * 1024 * 1024;
const defaultMaxBackupTotalBytes = 128 * 1024 * 1024;

/// Files in mihomo's home that are not worth carrying: bundled geodata,
/// the runtime cache and the generated config.
const _skipHome = {
  'geosite.dat', 'geoip.dat', 'geoip.metadb', 'country.mmdb', 'asn.mmdb', 'cache.db', 'config.yaml',
};

class BackupException implements Exception {
  BackupException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Outcome of startup crash-recovery for an interrupted backup restore (DATA-07, P1-04).
enum RestoreRecoveryOutcome {
  none,
  rolledBack,
  rolledForward,
  recoveryRequired,
}

/// Detailed diagnostic result of [recoverInterruptedRestoreDetailed] (P1-04).
class RestoreRecoveryReport {
  const RestoreRecoveryReport({
    required this.outcome,
    this.reason,
    this.message,
    this.barrier,
    this.journalPreserved = false,
  });

  final RestoreRecoveryOutcome outcome;
  final String? reason;
  final String? message;
  final RecoveryBarrierRecord? barrier;
  final bool journalPreserved;

  bool get needsRecovery => outcome == RestoreRecoveryOutcome.recoveryRequired;
}

/// Builds a consistent backup archive (M5 / DATA-07 / DATA-08).
///
/// Reads the database tables, catalog metadata, and referenced raw paths in a
/// single read transaction, pins referenced raw files against concurrent GC
/// when [repo] is supplied, excludes local secrets (`webdav.pass`), and records
/// per-member sizes and SHA-256 digests in `manifest.json`.
Future<List<int>> buildBackup({
  required AppDb db,
  required Directory dataDir,
  required Directory mihomoHome,
  required Map<String, Object?> settings,
  ProfileRepo? repo,
}) async {
  // Strip local-only secrets defensively even if caller passes raw prefs map (DATA-08).
  final safeSettings = <String, Object?>{
    for (final e in settings.entries)
      if (!AppSettings.backupExcludedKeys.contains(e.key)) e.key: e.value,
  };

  // Single read transaction: DB rows + catalog meta + referenced raw files.
  final snap = await db.transaction(() async {
    final meta = await db.ensureCatalogMeta();
    final tables = await dumpDb(db);
    final rawRefs = <String>{};
    for (final p in tables['profiles'] ?? const <Map<String, Object?>>[]) {
      final rel = p['rawRelPath'];
      if (rel is String && rel.isNotEmpty) rawRefs.add(rel);
    }
    repo?.pinRawFiles(rawRefs);
    return (meta: meta, tables: tables, rawRefs: rawRefs);
  });

  final a = Archive();
  final members = <String, Map<String, Object?>>{};

  void addBytes(String name, List<int> bytes, {bool optional = false}) {
    final digest = sha256.convert(bytes).toString();
    members[name] = {
      'size': bytes.length,
      'sha256': digest,
      if (optional) 'optional': true,
    };
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  void addText(String name, String text) => addBytes(name, utf8.encode(text));

  try {
    addText('db.json', jsonEncode(snap.tables));
    addText('settings.json', jsonEncode(safeSettings));

    // Copy every raw file referenced by the DB snapshot first (guaranteed present
    // while pinned even if a concurrent refresh rotates to a new raw file).
    final archivedRaw = <String>{};
    for (final rel in snap.rawRefs) {
      final f = File('${dataDir.path}/$rel');
      if (!await f.exists()) {
        throw BackupException(tr('导出失败：缺少原文文件 {0}', [rel]));
      }
      addBytes('files/$rel', await f.readAsBytes());
      archivedRaw.add(rel);
    }

    // Include any additional raw files present on disk (non-temp).
    final rawDir = Directory('${dataDir.path}/raw');
    if (await rawDir.exists()) {
      await for (final e in rawDir.list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final rel = 'raw/${e.path.substring(rawDir.path.length + 1).replaceAll('\\', '/')}';
        if (rel.endsWith('.tmp') || archivedRaw.contains(rel)) continue;
        try {
          addBytes('files/$rel', await e.readAsBytes(), optional: true);
        } on FileSystemException {
          // Unreferenced file rotated away concurrently: safe to skip.
        }
      }
    }

    // Provider caches are optional (can be re-downloaded).
    if (await mihomoHome.exists()) {
      await for (final e in mihomoHome.list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final rel = e.path.substring(mihomoHome.path.length + 1).replaceAll('\\', '/');
        if (_skipHome.contains(rel.toLowerCase()) || rel.endsWith('.tmp')) continue;
        try {
          addBytes('files/mihomo/$rel', await e.readAsBytes(), optional: true);
        } on FileSystemException {
          // Transient cache file removed concurrently.
        }
      }
    }

    final manifestBytes = utf8.encode(jsonEncode({
      'app': 'MimoX',
      'format': backupFormat,
      'schema': db.schemaVersion,
      'catalogEpoch': snap.meta.catalogEpoch,
      'catalogRevision': snap.meta.catalogRevision,
      'created': DateTime.now().toUtc().toIso8601String(),
      'members': members,
    }));
    a.addFile(ArchiveFile('manifest.json', manifestBytes.length, manifestBytes));
    return ZipEncoder().encode(a);
  } finally {
    if (repo != null) {
      await repo.unpinRawFiles(snap.rawRefs);
    }
  }
}

/// What [readBackup] found, before anything is written.
class BackupContents {
  BackupContents(this.manifest, this.tables, this.settings, this.files);
  final Map<String, Object?> manifest;
  final Map<String, List<Map<String, Object?>>> tables;
  final Map<String, Object?> settings;

  /// Relative path under files/ → bytes.
  final Map<String, List<int>> files;

  int count(String table) => tables[table]?.length ?? 0;
}

String _normalizeArchivePath(String raw) {
  final parts = raw.split('/').where((p) => p.isNotEmpty && p != '.').toList();
  return parts.join('/');
}

/// Validates and parses a backup ZIP completely in memory BEFORE any live data
/// is touched (M5 / DATA-08).
BackupContents readBackup(
  List<int> zip, {
  int maxFiles = defaultMaxBackupFiles,
  int maxMemberBytes = defaultMaxBackupMemberBytes,
  int maxTotalBytes = defaultMaxBackupTotalBytes,
}) {
  final Archive a;
  try {
    a = ZipDecoder().decodeBytes(zip);
  } catch (_) {
    throw BackupException(tr('不是有效的备份文件'));
  }

  // Preflight: quota checks, path-traversal checks, and duplicate normalized target path check (DATA-08).
  final seenNormalized = <String>{};
  var fileCount = 0;
  var totalBytes = 0;
  final byName = <String, ArchiveFile>{};

  for (final f in a.files) {
    if (!f.isFile) continue;
    fileCount++;
    if (fileCount > maxFiles) {
      throw BackupException(tr('备份文件数量超过上限（{0}）', [maxFiles]));
    }
    if (f.name.isEmpty ||
        f.name.startsWith('/') ||
        f.name.contains('\\') ||
        f.name.contains(':') ||
        f.name.contains('\x00') ||
        f.name.split('/').contains('..')) {
      throw BackupException(tr('备份里有不安全的路径：{0}', [f.name]));
    }
    final norm = _normalizeArchivePath(f.name);
    if (norm.isEmpty || !seenNormalized.add(norm)) {
      throw BackupException(tr('备份里有重复的目标路径：{0}', [f.name]));
    }
    final content = f.content;
    if (content.length > maxMemberBytes) {
      throw BackupException(tr('备份中的文件「{0}」超过体积上限', [f.name]));
    }
    totalBytes += content.length;
    if (totalBytes > maxTotalBytes) {
      throw BackupException(tr('备份解压总大小超过上限'));
    }
    byName[norm] = f;
  }

  String? text(String name) {
    final f = byName[name];
    return f == null ? null : utf8.decode(f.content);
  }

  final manifestText = text('manifest.json');
  if (manifestText == null) throw BackupException(tr('不是 MimoX 备份（缺少 manifest.json）'));
  final Map<String, Object?> manifest;
  try {
    final m = jsonDecode(manifestText);
    if (m is! Map) throw BackupException(tr('不是有效的备份文件'));
    manifest = Map<String, Object?>.from(m);
  } on BackupException {
    rethrow;
  } catch (_) {
    throw BackupException(tr('不是有效的备份文件'));
  }
  if (manifest['app'] != 'MimoX') throw BackupException(tr('不是 MimoX 备份'));
  final fmt = manifest['format'];
  if (fmt is! int && fmt != null) throw BackupException(tr('不是有效的备份文件'));
  final formatVer = fmt as int? ?? 1;
  if (formatVer > backupFormat) throw BackupException(tr('备份来自更新版本的 MimoX，请先升级'));

  // For format v2+, verify per-member size and SHA-256 digests against manifest['members'].
  if (formatVer >= 2) {
    final rawMembers = manifest['members'];
    if (rawMembers is! Map) {
      throw BackupException(tr('不是有效的备份文件'));
    }
    for (final entry in rawMembers.entries) {
      final path = _normalizeArchivePath('${entry.key}');
      final meta = entry.value;
      if (meta is! Map) throw BackupException(tr('不是有效的备份文件'));
      final file = byName[path];
      if (file == null) {
        if (meta['optional'] == true) continue;
        throw BackupException(tr('备份不完整：缺少文件 {0}，没有恢复', [path]));
      }
      final expectedSize = (meta['size'] as num?)?.toInt();
      final expectedHash = meta['sha256'] as String?;
      if (expectedSize != null && file.content.length != expectedSize) {
        throw BackupException(tr('备份文件校验失败：{0}', [path]));
      }
      if (expectedHash != null && sha256.convert(file.content).toString() != expectedHash) {
        throw BackupException(tr('备份文件校验失败：{0}', [path]));
      }
    }
  }

  final tables = <String, List<Map<String, Object?>>>{};
  // A backup without its database would restore as empty tables and wipe
  // everything (review 0.7.5 #3): refuse it.
  final dbText = text('db.json');
  if (dbText == null) throw BackupException(tr('备份不完整：缺少数据库（db.json），没有恢复'));
  final Object? dbJson;
  try {
    dbJson = jsonDecode(dbText);
  } catch (_) {
    throw BackupException(tr('不是有效的备份文件'));
  }
  if (dbJson is! Map || !dbJson.containsKey('profiles') || !dbJson.containsKey('nodes')) {
    throw BackupException(tr('备份不完整：数据库里缺少配置或节点表，没有恢复'));
  }
  for (final e in dbJson.entries) {
    final rows = e.value;
    if (rows is! List || rows.any((r) => r is! Map)) throw BackupException(tr('不是有效的备份文件'));
    tables['${e.key}'] = [for (final r in rows) Map<String, Object?>.from(r as Map)];
  }
  final settingsText = text('settings.json');
  if (settingsText == null) throw BackupException(tr('不是有效的备份文件'));
  final Map<String, Object?> settings;
  try {
    final s = jsonDecode(settingsText);
    if (s is! Map) throw BackupException(tr('不是有效的备份文件'));
    settings = Map<String, Object?>.from(s);
  } on BackupException {
    rethrow;
  } catch (_) {
    throw BackupException(tr('不是有效的备份文件'));
  }

  final files = <String, List<int>>{};
  for (final entry in byName.entries) {
    if (!entry.key.startsWith('files/')) continue;
    final rel = entry.key.substring(6);
    if (rel.isEmpty || rel.startsWith('/') || rel.split('/').contains('..') || rel.contains('\\') || rel.contains(':')) {
      throw BackupException(tr('备份里有不安全的路径：{0}', [entry.key]));
    }
    files[rel] = entry.value.content;
  }
  // Every subscription's raw file the database points at must be there.
  for (final p in tables['profiles'] ?? const <Map<String, Object?>>[]) {
    final rel = p['rawRelPath'];
    if (rel is String && rel.isNotEmpty && (!rel.startsWith('raw/') || !files.containsKey(rel))) {
      throw BackupException(tr('备份不完整：缺少文件 {0}，没有恢复', [rel]));
    }
  }
  return BackupContents(manifest, tables, settings, files);
}

const _restoreJournalVersion = 2;

File _restoreJournalFile(Directory dataDir) => File('${dataDir.path}${Platform.pathSeparator}restore-journal.json');

Object? _canonicalJournalValue(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return {for (final k in keys) k: _canonicalJournalValue(v[k])};
  }
  if (v is List) {
    return [for (final item in v) _canonicalJournalValue(item)];
  }
  return v;
}

String _computeJournalChecksum(Map<String, Object?> data) {
  final body = <String, Object?>{
    for (final e in data.entries)
      if (e.key != 'checksum') e.key: e.value,
  };
  return sha256.convert(utf8.encode(jsonEncode(_canonicalJournalValue(body)))).toString();
}

Future<void> _writeRestoreJournal(Directory dataDir, Map<String, Object?> data) async {
  final jf = _restoreJournalFile(dataDir);
  await jf.parent.create(recursive: true);
  final stamped = <String, Object?>{
    'version': _restoreJournalVersion,
    ...data,
  };
  stamped['checksum'] = _computeJournalChecksum(stamped);
  final tmp = File('${jf.path}.tmp');
  await tmp.writeAsString(jsonEncode(stamped), flush: true);
  await tmp.rename(jf.path);
}

/// Mandatory callback that verifies runtime/system state (core stopped,
/// system proxy clean, TUN/proxify clean) before any restore or crash-recovery
/// path is allowed to clear [RecoveryBarrier] (AUD-02).
typedef RestoreSystemVerifier = Future<String?> Function();

bool _settingsValueEquals(Object? a, Object? b) {
  if (a == b) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_settingsValueEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return false;
}

/// Validates that every profile's referenced raw file exists on disk, matches
/// its expected SHA-256 digest, matches [expectedEpoch], and (when provided)
/// matches [expectedSettings] (P1-04 / AUD-02).
Future<String?> _verifyRestoredState({
  required AppDb db,
  required Directory dataDir,
  String? expectedEpoch,
  Map<String, String>? expectedRawHashes,
  AppSettings? settings,
  Map<String, Object?>? expectedSettings,
}) async {
  if (expectedEpoch != null) {
    final meta = await db.ensureCatalogMeta();
    if (meta.catalogEpoch != expectedEpoch) {
      return 'catalog epoch mismatch after restore: expected $expectedEpoch, observed ${meta.catalogEpoch}';
    }
  }
  final profiles = await db.select(db.profiles).get();
  for (final p in profiles) {
    final rel = p.rawRelPath;
    if (rel == null || rel.isEmpty) continue;
    final f = File('${dataDir.path}/$rel');
    if (!await f.exists()) {
      return 'missing raw file after restore: $rel';
    }
    final expectedHash = expectedRawHashes?[rel];
    if (expectedHash != null) {
      final actualHash = sha256.convert(await f.readAsBytes()).toString();
      if (actualHash != expectedHash) {
        return 'raw file digest mismatch after restore: $rel';
      }
    }
  }
  if (settings != null && expectedSettings != null) {
    final actual = settings.export();
    for (final e in expectedSettings.entries) {
      if (!actual.containsKey(e.key) || !_settingsValueEquals(actual[e.key], e.value)) {
        return 'settings mismatch after restore for key "${e.key}"';
      }
    }
  }
  return null;
}

/// Replaces the whole database and the backed-up files with [c], strictly split
/// into two phases (M5 / DATA-07 / P1-04 / AUD-02):
/// - **Phase A (before DB commit)**: failures roll back SQLite + files + settings cleanly.
/// - **Phase B (after DB commit)**: pre-commit undo is strictly forbidden; all
///   post-commit work runs as deterministic roll-forward with preserved journal
///   and active [RecoveryBarrier] on any error or crash.
///
/// [verifySystemState] is mandatory so no code path can clear [RecoveryBarrier]
/// without verifying live system state.
///
/// [injectCrashAt] / [injectFaultAt] test hooks support:
/// `'before_db_commit'`, `'after_db_commit'`, `'during_files_swap'`,
/// `'after_files_swap'`, `'during_settings_import'`, `'before_committed_journal'`,
/// `'before_journal_delete'`, `'before_barrier_clear'`.
Future<void> restoreBackup(
  BackupContents c, {
  required AppDb db,
  required Directory dataDir,
  required Directory mihomoHome,
  AppSettings? settings,
  String? targetEpoch,
  required RestoreSystemVerifier verifySystemState,
  void Function(String stage)? injectCrashAt,
  Future<void> Function(String stage)? injectFaultAt,
  Future<String?> Function()? postVerify,
}) async {
  final barrier = RecoveryBarrier(dataDir);
  final schema = c.manifest['schema'];
  if (schema is! int || schema < 1 || schema > db.schemaVersion) {
    await barrier.activate(
      reason: 'BACKUP_CORRUPT',
      message: tr('不是有效的备份文件'),
      source: 'restore',
      details: {'schema': schema},
    );
    throw BackupException(tr('不是有效的备份文件'));
  }
  for (final table in _tables(db)) {
    // Tables added after schema 1.
    if (schema < 2 && table == db.libraryPicks || schema < 6 && table == db.proxifierRules) continue;
    if (!c.tables.containsKey(table.actualTableName)) {
      await barrier.activate(
        reason: 'BACKUP_CORRUPT',
        message: tr('不是有效的备份文件'),
        source: 'restore',
        details: {'missingTable': table.actualTableName},
      );
      throw BackupException(tr('不是有效的备份文件'));
    }
  }
  // Verify every profile raw reference exists in the backup payload before mutating live data.
  for (final p in c.tables['profiles'] ?? const <Map<String, Object?>>[]) {
    final rel = p['rawRelPath'];
    if (rel is String && rel.isNotEmpty && (!rel.startsWith('raw/') || !c.files.containsKey(rel))) {
      await barrier.activate(
        reason: 'BACKUP_CORRUPT',
        message: tr('备份不完整：缺少文件 {0}，没有恢复', [rel]),
        source: 'restore',
        details: {'missingRawFile': rel},
      );
      throw BackupException(tr('备份不完整：缺少文件 {0}，没有恢复', [rel]));
    }
  }
  await dataDir.create(recursive: true);
  final stage = await dataDir.createTemp('restore-');
  Directory? homeStage;
  final undo = <Future<void> Function()>[];
  var dbCommitted = false;
  var keepRecoveryFiles = false;
  var keepBarrierActive = true;
  final nextEpoch = targetEpoch ?? 'epoch-${DateTime.now().millisecondsSinceEpoch}';

  // Record only directories that this restore created. Never follow a link
  // while installing provider files into the live home.
  Future<void> ensureDirectory(Directory dir) async {
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.directory) return;
    if (type != FileSystemEntityType.notFound) throw FileSystemException('Expected a directory', dir.path);
    await ensureDirectory(dir.parent);
    await dir.create();
    if (!dbCommitted) {
      undo.add(() async {
        await dir.delete();
      });
    }
  }

  final stagedRaw = await Directory('${stage.path}/raw').create();
  final homeFiles = <String, File>{};
  final expectedRawHashes = <String, String>{};
  final jf = _restoreJournalFile(dataDir);

  try {
    // Activate durable recovery barrier BEFORE staging/switching live state (P1-04).
    await barrier.activate(
      reason: 'RESTORE_IN_PROGRESS',
      message: 'backup restore in progress',
      source: 'restore',
      journalPath: jf.path,
      details: {'targetEpoch': nextEpoch},
    );

    // Phase A.1: Prepared — stage all files on their destination volumes first.
    for (final e in c.files.entries) {
      final parts = e.key.split('/');
      if (parts.length < 2 ||
          parts.any((part) => part.isEmpty || part == '.' || part == '..') ||
          e.key.contains('\\') ||
          e.key.contains(':')) {
        throw BackupException(tr('不是有效的备份文件'));
      }
      final File file;
      if (parts.first == 'raw') {
        file = File('${stage.path}/${e.key}');
        expectedRawHashes[e.key] = sha256.convert(e.value).toString();
      } else if (parts.first == 'mihomo') {
        if (homeStage == null) {
          var parent = mihomoHome.parent;
          while (await FileSystemEntity.type(parent.path, followLinks: false) == FileSystemEntityType.notFound) {
            parent = parent.parent;
          }
          homeStage = await parent.createTemp('mihomo-restore-');
        }
        final name = parts.skip(1).join('/');
        file = File('${homeStage.path}/new/$name');
        homeFiles[name] = file;
      } else {
        continue;
      }
      await file.parent.create(recursive: true);
      await file.writeAsBytes(e.value, flush: true);
    }

    // Persist durable checksummed Prepared journal before switching.
    final journalPayload = <String, Object?>{
      'phase': 'prepared',
      'targetEpoch': nextEpoch,
      'stagePath': stage.path,
      'stagedRawPath': stagedRaw.path,
      'previousRawPath': '${stage.path}/previous-raw',
      if (homeStage != null) 'homeStagePath': homeStage.path,
      'homeFiles': homeFiles.keys.toList(),
      'expectedRawHashes': expectedRawHashes,
      'mihomoHomePath': mihomoHome.path,
      'settingsRedo': c.settings,
      'createdAtMs': DateTime.now().millisecondsSinceEpoch,
    };
    await _writeRestoreJournal(dataDir, journalPayload);

    // Phase A.2: Switching
    journalPayload['phase'] = 'switching';
    await _writeRestoreJournal(dataDir, journalPayload);

    injectCrashAt?.call('before_db_commit');
    await injectFaultAt?.call('before_db_commit');

    // Decision boundary: SQLite transaction commit.
    // When no post-commit crash hook is injected, file/settings promotion runs
    // inside the transaction so any pre-commit FileSystemException / FormatException
    // rolls back SQLite + files + settings atomically (Phase A).
    // The instant `db.transaction` commits, `dbCommitted = true` and `undo.clear()`
    // permanently disable pre-commit rollback; all subsequent work is Phase B roll-forward.
    final postCommitPromotion = injectCrashAt != null || injectFaultAt != null;
    if (postCommitPromotion) {
      await db.transaction(() async {
        await loadDb(db, c.tables);
        if (schema < 4) await db.ownNodesIntoLibrary();
        if (schema < 5) await db.customStatement("UPDATE nodes SET engine = 'auto' WHERE engine = 'mihomo'");
        final meta = await db.ensureCatalogMeta();
        await (db.update(db.catalogMeta)..where((m) => m.id.equals(1))).write(
          CatalogMetaCompanion(
            catalogEpoch: Value(nextEpoch),
            catalogRevision: Value(meta.catalogRevision + 1),
          ),
        );
      });
      dbCommitted = true;
      undo.clear();

      // Phase B: DB Commit is durable — ONLY deterministic roll-forward is permitted!
      injectCrashAt?.call('after_db_commit');
      await injectFaultAt?.call('after_db_commit');

      await _promoteFiles(
        dataDir: dataDir,
        mihomoHome: mihomoHome,
        stagedRaw: stagedRaw,
        previousRawPath: '${stage.path}/previous-raw',
        homeStage: homeStage,
        homeFiles: homeFiles,
        ensureDirectory: ensureDirectory,
        undo: const [],
        recordUndo: false, // Phase B: never register undo!
        onMidSwap: () async {
          injectCrashAt?.call('during_files_swap');
          await injectFaultAt?.call('during_files_swap');
        },
      );

      injectCrashAt?.call('after_files_swap');
      await injectFaultAt?.call('after_files_swap');

      if (settings != null) {
        injectCrashAt?.call('during_settings_import');
        await injectFaultAt?.call('during_settings_import');
        await settings.import(c.settings);
      }
    } else {
      await db.transaction(() async {
        await loadDb(db, c.tables);
        if (schema < 4) await db.ownNodesIntoLibrary();
        if (schema < 5) await db.customStatement("UPDATE nodes SET engine = 'auto' WHERE engine = 'mihomo'");
        final meta = await db.ensureCatalogMeta();
        await (db.update(db.catalogMeta)..where((m) => m.id.equals(1))).write(
          CatalogMetaCompanion(
            catalogEpoch: Value(nextEpoch),
            catalogRevision: Value(meta.catalogRevision + 1),
          ),
        );

        await _promoteFiles(
          dataDir: dataDir,
          mihomoHome: mihomoHome,
          stagedRaw: stagedRaw,
          previousRawPath: '${stage.path}/previous-raw',
          homeStage: homeStage,
          homeFiles: homeFiles,
          ensureDirectory: ensureDirectory,
          undo: undo,
        );

        if (settings != null) {
          final previous = settings.export();
          undo.add(() => settings.import(previous));
          await settings.import(c.settings);
        }
      });
      // SQLite transaction committed! Entering Phase B: NEVER run pre-commit undo!
      dbCommitted = true;
      undo.clear();
    }

    // Phase B.5-B.8: Verify files SHA-256, DB catalogEpoch, settings, and mandatory system state.
    final verifyErr = await _verifyRestoredState(
      db: db,
      dataDir: dataDir,
      expectedEpoch: nextEpoch,
      expectedRawHashes: expectedRawHashes,
      settings: settings,
      expectedSettings: settings != null ? c.settings : null,
    );
    final sysErr = verifyErr ?? await verifySystemState();
    final extraErr = sysErr ?? (postVerify != null ? await postVerify() : null);
    if (extraErr != null) {
      keepRecoveryFiles = true;
      keepBarrierActive = true;
      await barrier.activate(
        reason: 'RESTORE_VERIFICATION_FAILED',
        message: extraErr,
        source: 'restore',
        journalPath: jf.path,
        details: {'targetEpoch': nextEpoch, 'dbCommitted': true},
      );
      throw BackupException(extraErr);
    }

    // Phase B.9: Write committed journal BEFORE cleanup/barrier clear.
    injectCrashAt?.call('before_committed_journal');
    await injectFaultAt?.call('before_committed_journal');
    journalPayload['phase'] = 'committed';
    await _writeRestoreJournal(dataDir, journalPayload);

    // Phase B.10: Delete journal.
    injectCrashAt?.call('before_journal_delete');
    await injectFaultAt?.call('before_journal_delete');
    if (await jf.exists()) await jf.delete();

    // Phase B.11: Clear recovery barrier last, only after verified commit.
    injectCrashAt?.call('before_barrier_clear');
    await injectFaultAt?.call('before_barrier_clear');
    await barrier.clear(verified: true);
    keepBarrierActive = false;
  } catch (e) {
    // Phase B guard (AUD-02): once SQLite has committed, pre-commit undo is
    // STRICTLY FORBIDDEN! Preserve journal, staging files, and active barrier
    // so recovery deterministically rolls forward without DB/file/settings split.
    if (dbCommitted) {
      keepRecoveryFiles = true;
      keepBarrierActive = true;
      if (e is! _SimulatedCrash) {
        final existing = await barrier.read();
        if (existing == null || existing.reason == 'RESTORE_IN_PROGRESS') {
          await barrier.activate(
            reason: 'RESTORE_POST_COMMIT_FAILED',
            message: 'Post-commit restore step failed (roll-forward required): $e',
            source: 'restore',
            journalPath: await jf.exists() ? jf.path : null,
            details: {'targetEpoch': nextEpoch, 'dbCommitted': true, 'error': '$e'},
          );
        }
      }
      rethrow;
    }

    // Phase A simulated crash: preserve journal + staging + barrier for startup rollback.
    if (injectCrashAt != null && e is _SimulatedCrash) {
      keepRecoveryFiles = true;
      keepBarrierActive = true;
      rethrow;
    }

    // Phase A (DB rolled back): safely undo any staged file/settings mutations.
    Object? rollbackError;
    for (final revert in undo.reversed) {
      try {
        await revert();
      } catch (error) {
        rollbackError ??= error;
      }
    }
    if (rollbackError != null) {
      keepRecoveryFiles = true;
      keepBarrierActive = true;
      await barrier.activate(
        reason: 'RESTORE_ROLLBACK_FAILED',
        message: 'Restore rollback failed: $rollbackError',
        source: 'restore',
        journalPath: jf.path,
        details: {
          'originalError': '$e',
          'rollbackError': '$rollbackError',
          'stagePath': stage.path,
        },
      );
      throw BackupException(
          'Restore rollback failed ($rollbackError). Recovery files: ${stage.path}, ${homeStage?.path ?? stage.path}');
    }
    final preVerifyErr = await _verifyRestoredState(db: db, dataDir: dataDir);
    await barrier.activate(
      reason: preVerifyErr == null ? 'RESTORE_FAILED' : 'RESTORE_STATE_UNVERIFIED',
      message: preVerifyErr ?? '$e',
      source: 'restore',
      journalPath: await jf.exists() ? jf.path : null,
      details: {
        'error': '$e',
        'rollbackSucceeded': true,
        'preStateVerified': preVerifyErr == null,
      },
    );
    keepBarrierActive = true;
    if (preVerifyErr == null && await jf.exists()) {
      try {
        await jf.delete();
      } catch (_) {}
    } else if (preVerifyErr != null) {
      keepRecoveryFiles = true;
    }
    rethrow;
  } finally {
    if (!keepRecoveryFiles) {
      for (final dir in [stage, ?homeStage]) {
        try {
          await dir.delete(recursive: true);
        } on FileSystemException catch (error) {
          stderr.writeln('Could not clean up restore directory: $error');
        }
      }
    }
  }
}

/// Marker exception thrown by tests via `injectCrashAt` to simulate process kill.
class _SimulatedCrash implements Exception {
  _SimulatedCrash(this.stage);
  final String stage;
  @override
  String toString() => 'SimulatedCrash($stage)';
}

/// Throws a simulated crash marker inside `restoreBackup(..., injectCrashAt: ...)`
/// or `recoverInterruptedRestoreDetailed(..., injectCrashAt: ...)`.
Never simulateRestoreCrash(String stage) => throw _SimulatedCrash(stage);

Future<void> _promoteFiles({
  required Directory dataDir,
  required Directory mihomoHome,
  required Directory stagedRaw,
  required String previousRawPath,
  required Directory? homeStage,
  required Map<String, File> homeFiles,
  required Future<void> Function(Directory) ensureDirectory,
  required List<Future<void> Function()> undo,
  bool recordUndo = true,
  Future<void> Function()? onMidSwap,
}) async {
  final raw = Directory('${dataDir.path}/raw');
  if (await stagedRaw.exists()) {
    if (await raw.exists()) {
      final old = await raw.rename(previousRawPath);
      if (recordUndo) {
        undo.add(() async {
          await old.rename(raw.path);
        });
      }
    }
    await stagedRaw.rename(raw.path);
    if (recordUndo) {
      undo.add(() async {
        await raw.rename(stagedRaw.path);
      });
    }
  }

  if (onMidSwap != null) await onMidSwap();

  for (final e in homeFiles.entries) {
    if (!await e.value.exists()) continue;
    var parent = mihomoHome;
    await ensureDirectory(parent);
    final parts = e.key.split('/');
    for (final part in parts.take(parts.length - 1)) {
      parent = Directory('${parent.path}/$part');
      await ensureDirectory(parent);
    }
    final target = File('${parent.path}/${parts.last}');
    final type = await FileSystemEntity.type(target.path, followLinks: false);
    if (type == FileSystemEntityType.file) {
      final old = File('${homeStage!.path}/previous/${e.key}');
      await old.parent.create(recursive: true);
      await target.rename(old.path);
      if (recordUndo) {
        undo.add(() async {
          await old.rename(target.path);
        });
      }
    } else if (type != FileSystemEntityType.notFound) {
      throw FileSystemException('Expected a regular provider file', target.path);
    }
    await e.value.rename(target.path);
    if (recordUndo) {
      undo.add(() async {
        await target.delete();
      });
    }
  }
}

/// Checks for an unfinished installation-level `restore-journal.json` or active
/// [RecoveryBarrier] on startup and deterministically rolls back or rolls
/// forward, preserving the barrier and original journal whenever integrity or
/// verification fails (M5 / DATA-07 / P1-04 / AUD-02).
Future<RestoreRecoveryOutcome> recoverInterruptedRestore({
  required AppDb db,
  required Directory dataDir,
  required Directory mihomoHome,
  AppSettings? settings,
  required RestoreSystemVerifier verifySystemState,
  void Function(String stage)? injectCrashAt,
  Future<void> Function(String stage)? injectFaultAt,
}) async {
  final report = await recoverInterruptedRestoreDetailed(
    db: db,
    dataDir: dataDir,
    mihomoHome: mihomoHome,
    settings: settings,
    verifySystemState: verifySystemState,
    injectCrashAt: injectCrashAt,
    injectFaultAt: injectFaultAt,
  );
  return report.outcome;
}

/// Detailed version of [recoverInterruptedRestore] returning structured
/// diagnostics and preserving corrupt journals & recovery barriers (P1-04 / AUD-02).
///
/// [verifySystemState] is REQUIRED: there is no path that clears [RecoveryBarrier]
/// without verifying actual runtime/system state.
Future<RestoreRecoveryReport> recoverInterruptedRestoreDetailed({
  required AppDb db,
  required Directory dataDir,
  required Directory mihomoHome,
  AppSettings? settings,
  required RestoreSystemVerifier verifySystemState,
  void Function(String stage)? injectCrashAt,
  Future<void> Function(String stage)? injectFaultAt,
}) async {
  final barrier = RecoveryBarrier(dataDir);
  final jf = _restoreJournalFile(dataDir);

  if (!await jf.exists()) {
    final existingBarrier = await barrier.read();
    if (existingBarrier != null) {
      // No unfinished journal, but a durable barrier was left active (e.g.
      // prior failed restore, corrupt barrier, or unverified system state).
      // Never auto-clear without explicit verification!
      return RestoreRecoveryReport(
        outcome: RestoreRecoveryOutcome.recoveryRequired,
        reason: existingBarrier.reason,
        message: existingBarrier.message,
        barrier: existingBarrier,
      );
    }
    return const RestoreRecoveryReport(outcome: RestoreRecoveryOutcome.none);
  }

  // Step 1: Parse and verify journal integrity. NEVER delete a corrupt journal (P1-04).
  final Map<String, Object?> journal;
  try {
    final rawText = await jf.readAsString();
    final decoded = jsonDecode(rawText);
    if (decoded is! Map) {
      throw const FormatException('restore journal root is not a JSON object');
    }
    journal = Map<String, Object?>.from(decoded);
    final ver = journal['version'];
    if (ver != null) {
      if (ver is! int || ver != _restoreJournalVersion) {
        throw FormatException('unsupported restore journal version: $ver');
      }
      final storedChecksum = journal['checksum'];
      if (storedChecksum is! String || storedChecksum.isEmpty) {
        throw const FormatException('restore journal missing checksum');
      }
      final expectedChecksum = _computeJournalChecksum(journal);
      if (storedChecksum != expectedChecksum) {
        throw const FormatException('restore journal checksum mismatch');
      }
    }
    if (journal['targetEpoch'] is! String || (journal['targetEpoch'] as String).isEmpty) {
      throw const FormatException('restore journal missing targetEpoch');
    }
  } catch (e) {
    final rec = await barrier.activate(
      reason: 'JOURNAL_CORRUPT',
      message: 'restore journal is corrupt and was preserved: $e',
      source: 'startup_recovery',
      journalPath: jf.path,
      details: {'error': '$e'},
    );
    return RestoreRecoveryReport(
      outcome: RestoreRecoveryOutcome.recoveryRequired,
      reason: rec.reason,
      message: rec.message,
      barrier: rec,
      journalPreserved: true,
    );
  }

  final targetEpoch = journal['targetEpoch'] as String;
  final stagePath = journal['stagePath'] as String?;
  final stagedRawPath = journal['stagedRawPath'] as String?;
  final previousRawPath = journal['previousRawPath'] as String?;
  final homeStagePath = journal['homeStagePath'] as String?;
  final rawHomeFiles = (journal['homeFiles'] as List? ?? const []).cast<String>();
  final expectedRawHashes = journal['expectedRawHashes'] is Map
      ? {
          for (final e in (journal['expectedRawHashes'] as Map).entries) '${e.key}': '${e.value}',
        }
      : const <String, String>{};
  final settingsRedo = journal['settingsRedo'] is Map
      ? Map<String, Object?>.from(journal['settingsRedo'] as Map)
      : null;

  try {
    final meta = await db.ensureCatalogMeta();
    final dbCommitted = meta.catalogEpoch == targetEpoch;

    if (!dbCommitted) {
      // Crashed BEFORE SQLite commit: roll back any partial filesystem moves and remove staging.
      if (previousRawPath != null) {
        final prevRaw = Directory(previousRawPath);
        final liveRaw = Directory('${dataDir.path}/raw');
        if (await prevRaw.exists()) {
          if (await liveRaw.exists()) await liveRaw.delete(recursive: true);
          await prevRaw.rename(liveRaw.path);
        }
      }
      if (injectCrashAt != null) {
        injectCrashAt('during_recovery_rollback');
      }
      if (homeStagePath != null) {
        final prevHomeDir = Directory('$homeStagePath/previous');
        if (await prevHomeDir.exists()) {
          for (final rel in rawHomeFiles) {
            final prevFile = File('${prevHomeDir.path}/$rel');
            if (await prevFile.exists()) {
              final target = File('${mihomoHome.path}/$rel');
              await target.parent.create(recursive: true);
              if (await target.exists()) await target.delete();
              await prevFile.rename(target.path);
            }
          }
        }
      }
      // Verify pre-restore DB + raw files + mandatory system state BEFORE clearing barrier!
      final verifyErr = await _verifyRestoredState(db: db, dataDir: dataDir);
      final sysErr = verifyErr ?? await verifySystemState();
      if (sysErr != null) {
        final rec = await barrier.activate(
          reason: 'RESTORE_VERIFICATION_FAILED',
          message: sysErr,
          source: 'startup_recovery',
          journalPath: jf.path,
          details: {'mode': 'rollback', 'error': sysErr},
        );
        return RestoreRecoveryReport(
          outcome: RestoreRecoveryOutcome.recoveryRequired,
          reason: rec.reason,
          message: rec.message,
          barrier: rec,
          journalPreserved: true,
        );
      }
      injectCrashAt?.call('before_journal_delete');
      await injectFaultAt?.call('before_journal_delete');
      if (stagePath != null && await Directory(stagePath).exists()) {
        await Directory(stagePath).delete(recursive: true);
      }
      if (homeStagePath != null && await Directory(homeStagePath).exists()) {
        await Directory(homeStagePath).delete(recursive: true);
      }
      if (await jf.exists()) await jf.delete();
      injectCrashAt?.call('before_barrier_clear');
      await injectFaultAt?.call('before_barrier_clear');
      await barrier.clear(verified: true);
      return const RestoreRecoveryReport(outcome: RestoreRecoveryOutcome.rolledBack);
    }

    // Crashed AFTER SQLite commit: deterministic roll-forward (AUD-02)!
    // Validate any staged raw files against expected SHA-256 before promoting.
    if (stagedRawPath != null && await Directory(stagedRawPath).exists()) {
      for (final entry in expectedRawHashes.entries) {
        final relUnderRaw = entry.key.startsWith('raw/') ? entry.key.substring(4) : entry.key;
        final stagedFile = File('$stagedRawPath/$relUnderRaw');
        if (!await stagedFile.exists()) {
          final rec = await barrier.activate(
            reason: 'BACKUP_CORRUPT',
            message: 'staged raw file missing during recovery: ${entry.key}',
            source: 'startup_recovery',
            journalPath: jf.path,
            details: {'missingFile': entry.key},
          );
          return RestoreRecoveryReport(
            outcome: RestoreRecoveryOutcome.recoveryRequired,
            reason: rec.reason,
            message: rec.message,
            barrier: rec,
            journalPreserved: true,
          );
        }
        final actualHash = sha256.convert(await stagedFile.readAsBytes()).toString();
        if (actualHash != entry.value) {
          final rec = await barrier.activate(
            reason: 'BACKUP_CORRUPT',
            message: 'staged raw file checksum mismatch during recovery: ${entry.key}',
            source: 'startup_recovery',
            journalPath: jf.path,
            details: {'corruptFile': entry.key},
          );
          return RestoreRecoveryReport(
            outcome: RestoreRecoveryOutcome.recoveryRequired,
            reason: rec.reason,
            message: rec.message,
            barrier: rec,
            journalPreserved: true,
          );
        }
      }
      final liveRaw = Directory('${dataDir.path}/raw');
      if (await liveRaw.exists()) {
        if (previousRawPath != null && !await Directory(previousRawPath).exists()) {
          await liveRaw.rename(previousRawPath);
        } else {
          await liveRaw.delete(recursive: true);
        }
      }
      await Directory(stagedRawPath).rename(liveRaw.path);
    }
    injectCrashAt?.call('during_recovery_rollforward');
    await injectFaultAt?.call('during_recovery_rollforward');
    if (homeStagePath != null) {
      for (final rel in rawHomeFiles) {
        final stagedFile = File('$homeStagePath/new/$rel');
        if (await stagedFile.exists()) {
          final target = File('${mihomoHome.path}/$rel');
          await target.parent.create(recursive: true);
          if (await target.exists()) await target.delete();
          await stagedFile.rename(target.path);
        }
      }
    }
    if (settings != null && settingsRedo != null) {
      injectCrashAt?.call('during_recovery_settings');
      await injectFaultAt?.call('during_recovery_settings');
      await settings.import(settingsRedo);
    }
    // Verify files SHA-256, DB catalogEpoch, settings import, and mandatory system state!
    final verifyErr = await _verifyRestoredState(
      db: db,
      dataDir: dataDir,
      expectedEpoch: targetEpoch,
      expectedRawHashes: expectedRawHashes.isEmpty ? null : expectedRawHashes,
      settings: settings,
      expectedSettings: settings != null ? settingsRedo : null,
    );
    final sysErr = verifyErr ?? await verifySystemState();
    if (sysErr != null) {
      final rec = await barrier.activate(
        reason: 'RESTORE_VERIFICATION_FAILED',
        message: sysErr,
        source: 'startup_recovery',
        journalPath: jf.path,
        details: {'mode': 'rollforward', 'error': sysErr},
      );
      return RestoreRecoveryReport(
        outcome: RestoreRecoveryOutcome.recoveryRequired,
        reason: rec.reason,
        message: rec.message,
        barrier: rec,
        journalPreserved: true,
      );
    }

    // Write committed journal state BEFORE deleting journal or clearing barrier (AUD-02 step 9-11).
    injectCrashAt?.call('before_committed_journal');
    await injectFaultAt?.call('before_committed_journal');
    final committedJournal = Map<String, Object?>.from(journal)..['phase'] = 'committed';
    await _writeRestoreJournal(dataDir, committedJournal);

    injectCrashAt?.call('before_journal_delete');
    await injectFaultAt?.call('before_journal_delete');
    if (stagePath != null && await Directory(stagePath).exists()) {
      await Directory(stagePath).delete(recursive: true);
    }
    if (homeStagePath != null && await Directory(homeStagePath).exists()) {
      await Directory(homeStagePath).delete(recursive: true);
    }
    if (await jf.exists()) await jf.delete();

    injectCrashAt?.call('before_barrier_clear');
    await injectFaultAt?.call('before_barrier_clear');
    await barrier.clear(verified: true);
    return const RestoreRecoveryReport(outcome: RestoreRecoveryOutcome.rolledForward);
  } catch (e) {
    // Re-throw simulated crashes intact (preserving journal + barrier for next startup).
    if (injectCrashAt != null && e is _SimulatedCrash) {
      rethrow;
    }
    final rec = await barrier.activate(
      reason: 'RESTORE_RECOVERY_FAILED',
      message: 'startup restore recovery failed: $e',
      source: 'startup_recovery',
      journalPath: jf.path,
      details: {'error': '$e'},
    );
    return RestoreRecoveryReport(
      outcome: RestoreRecoveryOutcome.recoveryRequired,
      reason: rec.reason,
      message: rec.message,
      barrier: rec,
      journalPreserved: true,
    );
  }
}

// ------------------------------------------------------------------ db dump

/// Tables in an order that satisfies foreign keys on insert.
List<TableInfo<Table, Object?>> _tables(AppDb db) => [
      db.profiles, db.nodes, db.groups, db.groupAdditions, db.selections,
      db.rules, db.providers, db.overrides, db.borrowGroupMap, db.libraryPicks, db.proxifierRules,
      // applied_configs & catalog_meta are installation-local, never imported verbatim.
    ];

Future<Map<String, List<Map<String, Object?>>>> dumpDb(AppDb db) async => {
      for (final t in _tables(db))
        t.actualTableName: [
          for (final row in await db.select(t).get()) (row as DataClass).toJson(serializer: _ser),
        ],
    };

Future<void> loadDb(AppDb db, Map<String, List<Map<String, Object?>>> tables) async {
  final known = {for (final t in _tables(db)) t.actualTableName};
  final unknown = tables.keys.where((k) => !known.contains(k)).toList();
  if (unknown.isNotEmpty) throw BackupException(tr('备份里有不认识的数据表：{0}', [unknown.join(', ')]));
  await db.transaction(() async {
    for (final t in _tables(db).reversed) {
      await db.delete(t).go();
    }
    await db.delete(db.appliedConfigs).go();
    for (final t in _tables(db)) {
      for (final row in tables[t.actualTableName] ?? const <Map<String, Object?>>[]) {
        final Insertable<Object?> data = t.map(_toColumns(t, row)) as Insertable<Object?>;
        await db.into(t).insert(data);
      }
    }
  });
}

const _ser = ValueSerializer.defaults();

/// toJson keys are camelCase Dart getters; `map` wants SQL column names.
Map<String, Object?> _toColumns(TableInfo<Table, Object?> t, Map<String, Object?> json) {
  final out = <String, Object?>{};
  for (final c in t.$columns) {
    final key = _camel(c.$name);
    if (!json.containsKey(key)) {
      // Schema 1..6 backups do not have `refreshSeq`: provide default 0 cleanly.
      if (t.actualTableName == 'profiles' && c.$name == 'refresh_seq') {
        out[c.$name] = 0;
      }
      continue;
    }
    final v = json[key];
    out[c.$name] = v is bool ? (v ? 1 : 0) : v;
  }
  return out;
}

String _camel(String snake) {
  final parts = snake.split('_');
  return parts.first + parts.skip(1).map((p) => p.isEmpty ? p : p[0].toUpperCase() + p.substring(1)).join();
}
