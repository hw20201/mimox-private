import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart';

import '../data/db.dart';
import '../l10n/l10n.dart';

/// Backup and restore (SPEC F-SET-8).
///
/// A zip with only relative paths, so it restores into a fresh install whose
/// directories differ:
///
///     manifest.json   format, app schema version, time
///     db.json         every table as rows (ids kept, so all references hold)
///     settings.json   app settings
///     files/raw/...   subscription / local profile source text
///     files/mihomo/...provider caches (not geodata: the app ships it)
///
/// Encryption happens outside this file, in the core (core/tools/seal.go).
const backupFormat = 1;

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

Future<List<int>> buildBackup({
  required AppDb db,
  required Directory dataDir,
  required Directory mihomoHome,
  required Map<String, Object?> settings,
}) async {
  final a = Archive();
  void addText(String name, String text) {
    final bytes = utf8.encode(text);
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  addText('manifest.json', jsonEncode({
    'app': 'MimoX',
    'format': backupFormat,
    'schema': db.schemaVersion,
    'created': DateTime.now().toUtc().toIso8601String(),
  }));
  addText('db.json', jsonEncode(await dumpDb(db)));
  addText('settings.json', jsonEncode(settings));

  Future<void> addDir(Directory d, String prefix, {bool Function(String name)? skip}) async {
    if (!await d.exists()) return;
    await for (final e in d.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final rel = e.path.substring(d.path.length + 1).replaceAll('\\', '/');
      if (skip != null && skip(rel)) continue;
      final bytes = await e.readAsBytes();
      a.addFile(ArchiveFile('$prefix/$rel', bytes.length, bytes));
    }
  }

  await addDir(Directory('${dataDir.path}/raw'), 'files/raw');
  await addDir(mihomoHome, 'files/mihomo',
      skip: (rel) => _skipHome.contains(rel.toLowerCase()) || rel.endsWith('.tmp'));
  return ZipEncoder().encode(a);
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

BackupContents readBackup(List<int> zip) {
  final Archive a;
  try {
    a = ZipDecoder().decodeBytes(zip);
  } catch (_) {
    throw BackupException(tr('不是有效的备份文件'));
  }
  String? text(String name) {
    final f = a.findFile(name);
    return f == null ? null : utf8.decode(f.content);
  }

  final manifestText = text('manifest.json');
  if (manifestText == null) throw BackupException(tr('不是 MimoX 备份（缺少 manifest.json）'));
  final manifest = Map<String, Object?>.from(jsonDecode(manifestText) as Map);
  if (manifest['app'] != 'MimoX') throw BackupException(tr('不是 MimoX 备份'));
  if ((manifest['format'] as int? ?? 0) > backupFormat) throw BackupException(tr('备份来自更新版本的 MimoX，请先升级'));

  final tables = <String, List<Map<String, Object?>>>{};
  // A backup without its database would restore as empty tables and wipe
  // everything (review 0.7.5 #3): refuse it.
  final dbText = text('db.json');
  if (dbText == null) throw BackupException(tr('备份不完整：缺少数据库（db.json），没有恢复'));
  final dbJson = jsonDecode(dbText);
  if (dbJson is! Map || !dbJson.containsKey('profiles') || !dbJson.containsKey('nodes')) {
    throw BackupException(tr('备份不完整：数据库里缺少配置或节点表，没有恢复'));
  }
  for (final e in dbJson.entries) {
    tables['${e.key}'] = [for (final r in e.value as List) Map<String, Object?>.from(r as Map)];
  }
  final settings = Map<String, Object?>.from(jsonDecode(text('settings.json') ?? '{}') as Map);
  final files = <String, List<int>>{};
  for (final f in a.files) {
    if (!f.isFile || !f.name.startsWith('files/')) continue;
    final rel = f.name.substring(6);
    // Zip-slip guard: only plain relative paths.
    if (rel.isEmpty || rel.startsWith('/') || rel.split('/').contains('..') || rel.contains('\\') || rel.contains(':')) {
      throw BackupException(tr('备份里有不安全的路径：{0}', [f.name]));
    }
    files[rel] = f.content;
  }
  // Every subscription's raw file the database points at must be there.
  for (final p in tables['profiles'] ?? const <Map<String, Object?>>[]) {
    final rel = p['rawRelPath'];
    if (rel is String && rel.isNotEmpty && !files.containsKey(rel)) {
      throw BackupException(tr('备份不完整：缺少文件 {0}，没有恢复', [rel]));
    }
  }
  return BackupContents(manifest, tables, settings, files);
}

/// Replaces the whole database and the backed-up files with [c].
Future<void> restoreBackup(
  BackupContents c, {
  required AppDb db,
  required Directory dataDir,
  required Directory mihomoHome,
}) async {
  // All or nothing (review 0.7.5 #3): the files are written to a staging
  // folder first (a full disk or a bad file stops here, nothing replaced);
  // the raw folder is then swapped in by renames, and put back if the
  // database cannot be loaded (its transaction leaves the old data).
  final stage = Directory('${dataDir.path}/restore-staging');
  if (await stage.exists()) await stage.delete(recursive: true);
  try {
    for (final e in c.files.entries) {
      if (!e.key.startsWith('raw/') && !e.key.startsWith('mihomo/')) continue;
      final f = File('${stage.path}/${e.key}');
      await f.parent.create(recursive: true);
      await f.writeAsBytes(e.value, flush: true);
    }
    final raw = Directory('${dataDir.path}/raw');
    final old = Directory('${dataDir.path}/raw.before-restore');
    if (await old.exists()) await old.delete(recursive: true);
    final hadRaw = await raw.exists();
    if (hadRaw) await raw.rename(old.path);
    final stagedRaw = Directory('${stage.path}/raw');
    try {
      if (await stagedRaw.exists()) {
        await stagedRaw.rename(raw.path);
      } else {
        await raw.create(recursive: true);
      }
      await loadDb(db, c.tables);
      if ((c.manifest['schema'] as int? ?? 0) < 4) await db.ownNodesIntoLibrary();
    } catch (_) {
      if (await raw.exists()) await raw.delete(recursive: true);
      if (hadRaw) await old.rename(raw.path);
      rethrow;
    }
    if (hadRaw) await old.delete(recursive: true);
    // The core's own files: copied over the ones of the same name.
    final stagedHome = Directory('${stage.path}/mihomo');
    if (await stagedHome.exists()) {
      await for (final e in stagedHome.list(recursive: true)) {
        if (e is! File) continue;
        final rel = e.path.substring(stagedHome.path.length + 1);
        final to = File('${mihomoHome.path}/$rel');
        await to.parent.create(recursive: true);
        await e.copy(to.path);
      }
    }
  } finally {
    if (await stage.exists()) await stage.delete(recursive: true);
  }
}

// ------------------------------------------------------------------ db dump

/// Tables in an order that satisfies foreign keys on insert.
List<TableInfo<Table, Object?>> _tables(AppDb db) => [
      db.profiles, db.nodes, db.groups, db.groupAdditions, db.selections,
      db.rules, db.providers, db.overrides, db.borrowGroupMap, db.libraryPicks, db.proxifierRules,
      // applied_configs is not carried: it points at files the new install regenerates.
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
    if (!json.containsKey(key)) continue;
    final v = json[key];
    out[c.$name] = v is bool ? (v ? 1 : 0) : v;
  }
  return out;
}

String _camel(String snake) {
  final parts = snake.split('_');
  return parts.first + parts.skip(1).map((p) => p.isEmpty ? p : p[0].toUpperCase() + p.substring(1)).join();
}
