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

const _restoreJournalVersion = 3;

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

Future<String> _sha256File(File f) async => sha256.convert(await f.readAsBytes()).toString();

/// Validates that every profile's referenced raw file and every journaled
/// target file exists on disk, matches its expected SHA-256 digest, matches
/// [expectedEpoch], and (when provided) matches [expectedSettings] (P1-04 / AUD-02 / F4-02).
Future<String?> _verifyRestoredState({
  required AppDb db,
  required Directory dataDir,
  String? expectedEpoch,
  Map<String, String>? expectedRawHashes,
  List<Map<String, Object?>>? expectedFileManifest,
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
      final actualHash = await _sha256File(f);
      if (actualHash != expectedHash) {
        return 'raw file digest mismatch after restore: $rel';
      }
    }
  }
  if (expectedFileManifest != null) {
    for (final entry in expectedFileManifest) {
      final targetPath = entry['targetPath'] as String?;
      final targetHash = entry['targetHash'] as String?;
      final relPath = entry['relPath'] as String? ?? targetPath ?? 'unknown';
      if (targetPath == null || targetHash == null) continue;
      final f = File(targetPath);
      if (!await f.exists()) {
        return 'missing restored file: $relPath';
      }
      final actualHash = await _sha256File(f);
      if (actualHash != targetHash) {
        return 'restored file digest mismatch: $relPath';
      }
    }
  }
  if (settings != null && expectedSettings != null) {
    final actual = settings.export();
    final filteredExpected = <String, Object?>{
      for (final e in expectedSettings.entries)
        if (!AppSettings.backupExcludedKeys.contains(e.key)) e.key: e.value,
    };
    for (final e in filteredExpected.entries) {
      if (!actual.containsKey(e.key) || !_settingsValueEquals(actual[e.key], e.value)) {
        return 'settings mismatch after restore for key "${e.key}"';
      }
    }
    for (final k in actual.keys) {
      if (!filteredExpected.containsKey(k)) {
        return 'unexpected settings key after restore: "$k"';
      }
    }
  }
  return null;
}

/// Replaces the whole database, settings, and backed-up files with [c] using a
/// SINGLE unified crash-consistent protocol (M5 / DATA-07 / P1-04 / AUD-02 / F4-02):
///
/// Production and fault-injection tests execute the EXACT SAME order:
/// 1. Stage all files + capture per-file metadata (`originalExists`, `originalHash`,
///    `targetHash`, `backupPath`, `targetPath`, `stagedPath`) and `settingsUndo`.
/// 2. Write durable checksummed Restore Journal v3 (`phase: 'prepared'`).
/// 3. Inside SQLite `db.transaction`:
///    - Load tables and write `catalog_meta.catalogEpoch = nextEpoch`.
///    - Promote files (`phase: 'switching_files'`), persisting progress to journal.
///    - Import settings (`phase: 'switching_settings'`), persisting `settingsApplied`.
///    - Commit SQLite (`phase: 'committing_db'`).
/// 4. **Commit Boundary**: Once `db.transaction` returns, `dbCommitted = true`.
///    Pre-commit rollback is permanently forbidden; any subsequent failure keeps
///    journal + barrier for deterministic roll-forward.
///
/// [injectCrashAt] / [injectFaultAt] ONLY trigger crashes/faults at the named
/// checkpoints without altering execution order:
/// `'during_file_swap:<index>'`, `'during_files_swap'`, `'after_files_swap'`,
/// `'during_settings_import'`, `'after_settings_import'`, `'before_db_commit'`,
/// `'after_db_commit'`, `'before_committed_journal'`, `'before_journal_delete'`,
/// `'before_barrier_clear'`.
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
  var dbCommitted = false;
  var keepRecoveryFiles = false;
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final restoreId = 'rst-$nowMs-${stage.path.hashCode.abs()}';
  final nextEpoch = targetEpoch ?? 'epoch-$nowMs';
  final previousMeta = await db.ensureCatalogMeta();
  final previousEpoch = previousMeta.catalogEpoch;
  final settingsUndo = settings?.export();
  final createdDirs = <String>[];

  // Record only directories that this restore created. Never follow a link
  // while installing files into live directories.
  Future<void> ensureDirectory(Directory dir) async {
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.directory) return;
    if (type != FileSystemEntityType.notFound) throw FileSystemException('Expected a directory', dir.path);
    await ensureDirectory(dir.parent);
    await dir.create();
    if (!dbCommitted && !createdDirs.contains(dir.path)) {
      createdDirs.add(dir.path);
    }
  }

  final fileManifest = <Map<String, Object?>>[];
  final removedRawFiles = <Map<String, Object?>>[];
  final expectedRawHashes = <String, String>{};
  final rawTargetKeys = <String>{};
  final jf = _restoreJournalFile(dataDir);
  Map<String, Object?>? journalPayload;

  try {
    // Activate durable recovery barrier BEFORE staging/switching live state (P1-04).
    await barrier.activate(
      reason: 'RESTORE_IN_PROGRESS',
      message: 'backup restore in progress',
      source: 'restore',
      journalPath: jf.path,
      details: {'restoreId': restoreId, 'targetEpoch': nextEpoch},
    );

    // Stage all files on their destination volumes and build per-file manifest.
    final sortedEntries = c.files.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    for (final e in sortedEntries) {
      final parts = e.key.split('/');
      if (parts.length < 2 ||
          parts.any((part) => part.isEmpty || part == '.' || part == '..') ||
          e.key.contains('\\') ||
          e.key.contains(':')) {
        throw BackupException(tr('不是有效的备份文件'));
      }
      final targetHash = sha256.convert(e.value).toString();
      final String area;
      final String relUnderArea;
      final File stagedFile;
      final File targetFile;
      final File backupFile;

      if (parts.first == 'raw') {
        area = 'raw';
        relUnderArea = parts.skip(1).join('/');
        rawTargetKeys.add(e.key);
        expectedRawHashes[e.key] = targetHash;
        stagedFile = File('${stage.path}/new-raw/$relUnderArea');
        targetFile = File('${dataDir.path}/raw/$relUnderArea');
        backupFile = File('${stage.path}/previous-raw/$relUnderArea');
      } else if (parts.first == 'mihomo') {
        area = 'mihomo';
        relUnderArea = parts.skip(1).join('/');
        if (homeStage == null) {
          var parent = mihomoHome.parent;
          while (await FileSystemEntity.type(parent.path, followLinks: false) == FileSystemEntityType.notFound) {
            parent = parent.parent;
          }
          homeStage = await parent.createTemp('mihomo-restore-');
        }
        stagedFile = File('${homeStage.path}/new/$relUnderArea');
        targetFile = File('${mihomoHome.path}/$relUnderArea');
        backupFile = File('${homeStage.path}/previous/$relUnderArea');
      } else {
        continue;
      }

      await stagedFile.parent.create(recursive: true);
      await stagedFile.writeAsBytes(e.value, flush: true);

      final existingType = await FileSystemEntity.type(targetFile.path, followLinks: false);
      final originalExists = existingType == FileSystemEntityType.file;
      final originalHash = originalExists ? await _sha256File(targetFile) : null;

      fileManifest.add(<String, Object?>{
        'area': area,
        'relPath': e.key,
        'targetPath': targetFile.path,
        'stagedPath': stagedFile.path,
        'backupPath': backupFile.path,
        'originalExists': originalExists,
        'originalHash': originalHash,
        'targetHash': targetHash,
        'promoted': false,
      });
    }

    // Record pre-existing files under `dataDir/raw/` that are not part of the
    // target backup so they are safely moved aside and restored on rollback.
    final liveRawDir = Directory('${dataDir.path}/raw');
    if (await liveRawDir.exists()) {
      await for (final entity in liveRawDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final rel = entity.path
            .substring(liveRawDir.path.length)
            .replaceAll('\\', '/')
            .replaceFirst(RegExp('^/+'), '');
        final key = 'raw/$rel';
        if (rawTargetKeys.contains(key)) continue;
        final origHash = await _sha256File(entity);
        removedRawFiles.add(<String, Object?>{
          'relPath': key,
          'targetPath': entity.path,
          'backupPath': '${stage.path}/previous-raw/$rel',
          'originalExists': true,
          'originalHash': origHash,
          'removed': false,
        });
      }
    }

    // Persist durable checksummed Prepared journal BEFORE mutating any live state.
    journalPayload = <String, Object?>{
      'restoreId': restoreId,
      'phase': 'prepared',
      'dbCommitted': false,
      'previousEpoch': previousEpoch,
      'targetEpoch': nextEpoch,
      'stagePath': stage.path,
      'stagedRawPath': '${stage.path}/new-raw',
      'previousRawPath': '${stage.path}/previous-raw',
      if (homeStage != null) 'homeStagePath': homeStage.path,
      'mihomoHomePath': mihomoHome.path,
      'expectedRawHashes': expectedRawHashes,
      'files': fileManifest,
      'removedRawFiles': removedRawFiles,
      'createdDirs': createdDirs,
      if (settingsUndo != null) 'settingsUndo': settingsUndo,
      'settingsRedo': c.settings,
      'settingsApplied': false,
      'createdAtMs': nowMs,
    };
    await _writeRestoreJournal(dataDir, journalPayload);

    // Unified single execution order (F4-02-F): production and fault injection
    // execute the exact same sequence inside SQLite transaction -> commit last!
    final payload = journalPayload;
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

      payload['phase'] = 'switching_files';
      await _writeRestoreJournal(dataDir, payload);

      await _promoteFilesManifest(
        dataDir: dataDir,
        fileManifest: fileManifest,
        removedRawFiles: removedRawFiles,
        journalPayload: payload,
        ensureDirectory: ensureDirectory,
        onBeforeFileSwap: (idx, entry) async {
          injectCrashAt?.call('during_file_swap:$idx');
          await injectFaultAt?.call('during_file_swap:$idx');
        },
        onMidSwap: () async {
          injectCrashAt?.call('during_files_swap');
          await injectFaultAt?.call('during_files_swap');
        },
      );

      injectCrashAt?.call('after_files_swap');
      await injectFaultAt?.call('after_files_swap');

      if (settings != null) {
        payload['phase'] = 'switching_settings';
        await _writeRestoreJournal(dataDir, payload);
        injectCrashAt?.call('during_settings_import');
        await injectFaultAt?.call('during_settings_import');
        await settings.import(c.settings);
        payload['settingsApplied'] = true;
        await _writeRestoreJournal(dataDir, payload);
        injectCrashAt?.call('after_settings_import');
        await injectFaultAt?.call('after_settings_import');
      }

      payload['phase'] = 'committing_db';
      await _writeRestoreJournal(dataDir, payload);
      injectCrashAt?.call('before_db_commit');
      await injectFaultAt?.call('before_db_commit');
    });

    // COMMIT BOUNDARY: SQLite transaction committed! Entering Phase B:
    // pre-commit rollback is PERMANENTLY FORBIDDEN!
    dbCommitted = true;
    journalPayload['dbCommitted'] = true;
    await _writeRestoreJournal(dataDir, journalPayload);

    injectCrashAt?.call('after_db_commit');
    await injectFaultAt?.call('after_db_commit');

    // Phase B Verification: verify EVERY file hash (raw + mihomo), DB epoch,
    // settings, and mandatory live system state.
    final verifyErr = await _verifyRestoredState(
      db: db,
      dataDir: dataDir,
      expectedEpoch: nextEpoch,
      expectedRawHashes: expectedRawHashes,
      expectedFileManifest: fileManifest,
      settings: settings,
      expectedSettings: settings != null ? c.settings : null,
    );
    final sysErr = verifyErr ?? await verifySystemState();
    final extraErr = sysErr ?? (postVerify != null ? await postVerify() : null);
    if (extraErr != null) {
      keepRecoveryFiles = true;
      await barrier.activate(
        reason: 'RESTORE_VERIFICATION_FAILED',
        message: extraErr,
        source: 'restore',
        journalPath: jf.path,
        details: {'restoreId': restoreId, 'targetEpoch': nextEpoch, 'dbCommitted': true},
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
  } catch (e) {
    // Phase B guard (AUD-02 / F4-02): once SQLite has committed, pre-commit undo
    // is STRICTLY FORBIDDEN! Preserve journal, staging files, and active barrier
    // so startup recovery deterministically rolls forward.
    if (dbCommitted) {
      keepRecoveryFiles = true;
      if (e is! _SimulatedCrash) {
        final existing = await barrier.read();
        if (existing == null || existing.reason == 'RESTORE_IN_PROGRESS') {
          await barrier.activate(
            reason: 'RESTORE_POST_COMMIT_FAILED',
            message: 'Post-commit restore step failed (roll-forward required): $e',
            source: 'restore',
            journalPath: await jf.exists() ? jf.path : null,
            details: {'restoreId': restoreId, 'targetEpoch': nextEpoch, 'dbCommitted': true, 'error': '$e'},
          );
        }
      }
      rethrow;
    }

    // Phase A simulated process crash: preserve journal + staging + barrier so
    // the next startup's `recoverInterruptedRestoreDetailed` performs real recovery!
    if (e is _SimulatedCrash) {
      keepRecoveryFiles = true;
      rethrow;
    }

    // Phase A normal failure (SQLite already rolled back): execute the exact
    // same idempotent manifest-based rollback for files & settings.
    Object? rollbackError;
    try {
      if (journalPayload != null) {
        await _rollbackFromManifest(
          fileManifest: fileManifest,
          removedRawFiles: removedRawFiles,
          createdDirs: createdDirs,
          settings: settings,
          settingsUndo: settingsUndo,
        );
      }
    } catch (error) {
      rollbackError = error;
    }
    if (rollbackError != null) {
      keepRecoveryFiles = true;
      await barrier.activate(
        reason: 'RESTORE_ROLLBACK_FAILED',
        message: 'Restore rollback failed: $rollbackError',
        source: 'restore',
        journalPath: jf.path,
        details: {
          'restoreId': restoreId,
          'originalError': '$e',
          'rollbackError': '$rollbackError',
          'stagePath': stage.path,
        },
      );
      throw BackupException(
          'Restore rollback failed ($rollbackError). Recovery files: ${stage.path}, ${homeStage?.path ?? stage.path}');
    }
    final preVerifyErr = await _verifyRestoredState(
      db: db,
      dataDir: dataDir,
      expectedEpoch: previousEpoch,
      settings: settings,
      expectedSettings: settingsUndo,
    );
    await barrier.activate(
      reason: preVerifyErr == null ? 'RESTORE_FAILED' : 'RESTORE_STATE_UNVERIFIED',
      message: preVerifyErr ?? '$e',
      source: 'restore',
      journalPath: await jf.exists() ? jf.path : null,
      details: {
        'restoreId': restoreId,
        'error': '$e',
        'rollbackSucceeded': true,
        'preStateVerified': preVerifyErr == null,
      },
    );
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

Future<void> _promoteFilesManifest({
  required Directory dataDir,
  required List<Map<String, Object?>> fileManifest,
  required List<Map<String, Object?>> removedRawFiles,
  required Map<String, Object?> journalPayload,
  required Future<void> Function(Directory) ensureDirectory,
  Future<void> Function(int idx, Map<String, Object?> entry)? onBeforeFileSwap,
  Future<void> Function()? onMidSwap,
}) async {
  // 1. Move aside pre-existing raw files not present in the backup.
  for (final rem in removedRawFiles) {
    final target = File(rem['targetPath'] as String);
    final backup = File(rem['backupPath'] as String);
    if (await target.exists()) {
      await backup.parent.create(recursive: true);
      await target.rename(backup.path);
      rem['removed'] = true;
      await _writeRestoreJournal(dataDir, journalPayload);
    }
  }

  // 2. Promote raw files first, then invoke onMidSwap, then mihomo files.
  var midSwapCalled = false;
  for (var i = 0; i < fileManifest.length; i++) {
    final entry = fileManifest[i];
    if (!midSwapCalled && entry['area'] == 'mihomo') {
      midSwapCalled = true;
      if (onMidSwap != null) await onMidSwap();
    }
    if (onBeforeFileSwap != null) await onBeforeFileSwap(i, entry);
    final staged = File(entry['stagedPath'] as String);
    if (!await staged.exists()) continue;
    final target = File(entry['targetPath'] as String);
    await ensureDirectory(target.parent);
    final type = await FileSystemEntity.type(target.path, followLinks: false);
    if (type == FileSystemEntityType.file) {
      final backup = File(entry['backupPath'] as String);
      await backup.parent.create(recursive: true);
      await target.rename(backup.path);
    } else if (type != FileSystemEntityType.notFound) {
      throw FileSystemException('Expected a regular file at restore destination', target.path);
    }
    await staged.rename(target.path);
    entry['promoted'] = true;
    await _writeRestoreJournal(dataDir, journalPayload);
  }
  if (!midSwapCalled && onMidSwap != null) {
    await onMidSwap();
  }
}

/// Idempotent, crash-resilient Phase A rollback using the persisted file
/// manifest and `settingsUndo` (F4-02). Safe to re-run after repeated crashes
/// mid-rollback without losing original files or leaving orphan new files.
Future<void> _rollbackFromManifest({
  required List<Map<String, Object?>> fileManifest,
  required List<Map<String, Object?>> removedRawFiles,
  required List<String> createdDirs,
  AppSettings? settings,
  Map<String, Object?>? settingsUndo,
  Future<void> Function(int idx, Map<String, Object?> entry)? onRollbackFile,
  Future<void> Function()? onBeforeSettingsRollback,
}) async {
  // 1. Reverse-iterate all target files from manifest.
  for (var i = fileManifest.length - 1; i >= 0; i--) {
    final entry = fileManifest[i];
    if (onRollbackFile != null) await onRollbackFile(i, entry);
    final targetPath = entry['targetPath'] as String;
    final backupPath = entry['backupPath'] as String?;
    final originalExists = entry['originalExists'] == true;
    final originalHash = entry['originalHash'] as String?;
    final target = File(targetPath);

    if (originalExists) {
      final backup = backupPath != null ? File(backupPath) : null;
      if (backup != null && await backup.exists()) {
        await target.parent.create(recursive: true);
        if (await target.exists()) await target.delete();
        await backup.rename(target.path);
      }
      if (!await target.exists()) {
        throw FileSystemException('Original file missing during rollback', targetPath);
      }
      if (originalHash != null) {
        final actual = await _sha256File(target);
        if (actual != originalHash) {
          throw StateError('Original file SHA-256 mismatch during rollback: $targetPath');
        }
      }
    } else {
      // F4-02 Root Cause B: original file did NOT exist -> MUST delete promoted new file!
      final t = await FileSystemEntity.type(targetPath, followLinks: false);
      if (t == FileSystemEntityType.file) {
        await target.delete();
      }
    }
  }

  // 2. Restore any pre-existing raw files that were moved aside.
  for (final rem in removedRawFiles) {
    final targetPath = rem['targetPath'] as String;
    final backupPath = rem['backupPath'] as String?;
    final originalHash = rem['originalHash'] as String?;
    final target = File(targetPath);
    final backup = backupPath != null ? File(backupPath) : null;
    if (backup != null && await backup.exists()) {
      await target.parent.create(recursive: true);
      if (await target.exists()) await target.delete();
      await backup.rename(target.path);
    }
    if (!await target.exists()) {
      throw FileSystemException('Removed original raw file missing during rollback', targetPath);
    }
    if (originalHash != null && await _sha256File(target) != originalHash) {
      throw StateError('Restored original raw file SHA-256 mismatch: $targetPath');
    }
  }

  // 3. Remove empty directories created during promotion (deepest first).
  final dirsByDepth = List<String>.of(createdDirs)..sort((a, b) => b.length.compareTo(a.length));
  for (final dirPath in dirsByDepth) {
    final d = Directory(dirPath);
    if (await d.exists()) {
      try {
        if (await d.list(followLinks: false).isEmpty) {
          await d.delete();
        }
      } catch (_) {}
    }
  }

  // 4. Restore settings from settingsUndo (F4-02 Root Cause A).
  if (settings != null && settingsUndo != null) {
    if (onBeforeSettingsRollback != null) await onBeforeSettingsRollback();
    await settings.import(settingsUndo);
  }
}

/// Checks for an unfinished installation-level `restore-journal.json` or active
/// [RecoveryBarrier] on startup and deterministically rolls back or rolls
/// forward, preserving the barrier and original journal whenever integrity or
/// verification fails (M5 / DATA-07 / P1-04 / AUD-02 / F4-02).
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
/// diagnostics and preserving corrupt journals & recovery barriers (P1-04 / AUD-02 / F4-02).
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
      if (ver is! int || ver < 1 || ver > _restoreJournalVersion) {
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
  final previousEpoch = journal['previousEpoch'] as String?;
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
  final settingsUndo = journal['settingsUndo'] is Map
      ? Map<String, Object?>.from(journal['settingsUndo'] as Map)
      : null;
  final settingsRedo = journal['settingsRedo'] is Map
      ? Map<String, Object?>.from(journal['settingsRedo'] as Map)
      : null;
  final hasManifest = journal['files'] is List;
  final fileManifest = hasManifest
      ? [
          for (final item in journal['files'] as List)
            if (item is Map) Map<String, Object?>.from(item),
        ]
      : const <Map<String, Object?>>[];
  final removedRawFiles = journal['removedRawFiles'] is List
      ? [
          for (final item in journal['removedRawFiles'] as List)
            if (item is Map) Map<String, Object?>.from(item),
        ]
      : const <Map<String, Object?>>[];
  final createdDirs = journal['createdDirs'] is List
      ? [for (final d in journal['createdDirs'] as List) '$d']
      : const <String>[];

  try {
    final meta = await db.ensureCatalogMeta();
    final dbCommitted = meta.catalogEpoch == targetEpoch;

    if (!dbCommitted) {
      // Crashed BEFORE SQLite commit: deterministic idempotent rollback!
      if (hasManifest) {
        final rolling = Map<String, Object?>.from(journal)..['phase'] = 'rolling_back';
        await _writeRestoreJournal(dataDir, rolling);
        injectCrashAt?.call('during_recovery_rollback');
        await injectFaultAt?.call('during_recovery_rollback');
        await _rollbackFromManifest(
          fileManifest: fileManifest,
          removedRawFiles: removedRawFiles,
          createdDirs: createdDirs,
          settings: settings,
          settingsUndo: settingsUndo,
          onRollbackFile: (idx, _) async {
            injectCrashAt?.call('during_recovery_rollback_file:$idx');
            await injectFaultAt?.call('during_recovery_rollback_file:$idx');
          },
          onBeforeSettingsRollback: () async {
            injectCrashAt?.call('during_recovery_settings_rollback');
            await injectFaultAt?.call('during_recovery_settings_rollback');
          },
        );
      } else {
        // Legacy v1/v2 journal fallback rollback
        if (previousRawPath != null) {
          final prevRaw = Directory(previousRawPath);
          final liveRaw = Directory('${dataDir.path}/raw');
          if (await prevRaw.exists()) {
            if (await liveRaw.exists()) await liveRaw.delete(recursive: true);
            await prevRaw.rename(liveRaw.path);
          }
        }
        injectCrashAt?.call('during_recovery_rollback');
        await injectFaultAt?.call('during_recovery_rollback');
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
        if (settings != null && settingsUndo != null) {
          await settings.import(settingsUndo);
        }
      }

      // Verify pre-restore DB + files + settings + mandatory system state BEFORE clearing barrier!
      final verifyErr = await _verifyRestoredState(
        db: db,
        dataDir: dataDir,
        expectedEpoch: previousEpoch,
        settings: settings,
        expectedSettings: settingsUndo,
      );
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

    // Crashed AFTER SQLite commit: deterministic roll-forward (AUD-02 / F4-02)!
    if (hasManifest) {
      for (final rem in removedRawFiles) {
        final target = File(rem['targetPath'] as String);
        if (await target.exists()) await target.delete();
      }
      for (final entry in fileManifest) {
        final targetPath = entry['targetPath'] as String;
        final stagedPath = entry['stagedPath'] as String;
        final targetHash = entry['targetHash'] as String;
        final relPath = entry['relPath'] as String? ?? targetPath;
        final target = File(targetPath);
        final staged = File(stagedPath);

        if (await target.exists() && await _sha256File(target) == targetHash) {
          continue; // Already promoted & verified
        }
        if (await staged.exists()) {
          final stagedHash = await _sha256File(staged);
          if (stagedHash != targetHash) {
            final rec = await barrier.activate(
              reason: 'BACKUP_CORRUPT',
              message: 'staged file checksum mismatch during recovery: $relPath',
              source: 'startup_recovery',
              journalPath: jf.path,
              details: {'corruptFile': relPath},
            );
            return RestoreRecoveryReport(
              outcome: RestoreRecoveryOutcome.recoveryRequired,
              reason: rec.reason,
              message: rec.message,
              barrier: rec,
              journalPreserved: true,
            );
          }
          await target.parent.create(recursive: true);
          if (await target.exists()) await target.delete();
          await staged.rename(target.path);
        } else {
          final rec = await barrier.activate(
            reason: 'BACKUP_CORRUPT',
            message: 'target file missing or hash mismatch during roll-forward: $relPath',
            source: 'startup_recovery',
            journalPath: jf.path,
            details: {'corruptFile': relPath},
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
      injectCrashAt?.call('during_recovery_rollforward');
      await injectFaultAt?.call('during_recovery_rollforward');
    } else {
      // Legacy v1/v2 roll-forward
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
          final actualHash = await _sha256File(stagedFile);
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
    }

    if (settings != null && settingsRedo != null) {
      injectCrashAt?.call('during_recovery_settings');
      await injectFaultAt?.call('during_recovery_settings');
      await settings.import(settingsRedo);
    }
    // Verify EVERY file SHA-256 (raw + mihomo), DB catalogEpoch, settings, and mandatory system state!
    final verifyErr = await _verifyRestoredState(
      db: db,
      dataDir: dataDir,
      expectedEpoch: targetEpoch,
      expectedRawHashes: expectedRawHashes.isEmpty ? null : expectedRawHashes,
      expectedFileManifest: hasManifest ? fileManifest : null,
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

    // Write committed journal state BEFORE deleting journal or clearing barrier.
    injectCrashAt?.call('before_committed_journal');
    await injectFaultAt?.call('before_committed_journal');
    final committedJournal = Map<String, Object?>.from(journal)
      ..['phase'] = 'committed'
      ..['dbCommitted'] = true;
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
    if (e is _SimulatedCrash) {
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
