import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart';

import '../data/db.dart';
import '../l10n/l10n.dart';
import 'settings.dart';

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
  'geosite.dat',
  'geoip.dat',
  'geoip.metadb',
  'country.mmdb',
  'asn.mmdb',
  'cache.db',
  'config.yaml',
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

  addText(
    'manifest.json',
    jsonEncode({
      'app': 'Acra',
      'format': backupFormat,
      'schema': db.schemaVersion,
      'created': DateTime.now().toUtc().toIso8601String(),
    }),
  );
  addText('db.json', jsonEncode(await dumpDb(db)));
  addText('settings.json', jsonEncode(settings));

  Future<void> addDir(
    Directory d,
    String prefix, {
    bool Function(String name)? skip,
  }) async {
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
  await addDir(
    mihomoHome,
    'files/mihomo',
    skip: (rel) =>
        _skipHome.contains(rel.toLowerCase()) || rel.endsWith('.tmp'),
  );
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
  if (manifestText == null) {
    throw BackupException(tr('不是 Acra 备份（缺少 manifest.json）'));
  }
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
  if (manifest['app'] != 'Acra' && manifest['app'] != 'MimoX') {
    throw BackupException(tr('不是 Acra 备份'));
  }
  final fmt = manifest['format'];
  if (fmt is! int && fmt != null) throw BackupException(tr('不是有效的备份文件'));
  if ((fmt as int? ?? 0) > backupFormat) {
    throw BackupException(tr('备份来自更新版本的 Acra，请先升级'));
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
  if (dbJson is! Map ||
      !dbJson.containsKey('profiles') ||
      !dbJson.containsKey('nodes')) {
    throw BackupException(tr('备份不完整：数据库里缺少配置或节点表，没有恢复'));
  }
  for (final e in dbJson.entries) {
    final rows = e.value;
    if (rows is! List || rows.any((r) => r is! Map)) {
      throw BackupException(tr('不是有效的备份文件'));
    }
    tables['${e.key}'] = [
      for (final r in rows) Map<String, Object?>.from(r as Map),
    ];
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
  for (final f in a.files) {
    if (!f.isFile || !f.name.startsWith('files/')) continue;
    final rel = f.name.substring(6);
    // Zip-slip guard: only plain relative paths.
    if (rel.isEmpty ||
        rel.startsWith('/') ||
        rel.split('/').contains('..') ||
        rel.contains('\\') ||
        rel.contains(':')) {
      throw BackupException(tr('备份里有不安全的路径：{0}', [f.name]));
    }
    files[rel] = f.content;
  }
  // Every subscription's raw file the database points at must be there.
  for (final p in tables['profiles'] ?? const <Map<String, Object?>>[]) {
    final rel = p['rawRelPath'];
    if (rel is String &&
        rel.isNotEmpty &&
        (!rel.startsWith('raw/') || !files.containsKey(rel))) {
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
  AppSettings? settings,
}) async {
  final schema = c.manifest['schema'];
  if (schema is! int || schema < 1 || schema > db.schemaVersion) {
    throw BackupException(tr('不是有效的备份文件'));
  }
  for (final table in _tables(db)) {
    if (schema < 2 && table == db.libraryPicks ||
        schema < 6 && table == db.proxifierRules ||
        schema < 7 && table == db.trafficUsageHours) {
      continue;
    }
    if (!c.tables.containsKey(table.actualTableName)) {
      throw BackupException(tr('不是有效的备份文件'));
    }
  }
  await dataDir.create(recursive: true);
  final stage = await dataDir.createTemp('restore-');
  Directory? homeStage;
  final undo = <Future<void> Function()>[];
  var keepRecoveryFiles = false;

  // Record only directories that this restore created. Never follow a link
  // while installing provider files into the live home.
  Future<void> ensureDirectory(Directory dir) async {
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.directory) return;
    if (type != FileSystemEntityType.notFound) {
      throw FileSystemException('Expected a directory', dir.path);
    }
    await ensureDirectory(dir.parent);
    await dir.create();
    undo.add(() async {
      await dir.delete();
    });
  }

  try {
    final stagedRaw = await Directory('${stage.path}/raw').create();
    final homeFiles = <String, File>{};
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
      } else if (parts.first == 'mihomo') {
        // Keep provider swaps on their destination volume, including when
        // the app data and the core home are on separate disks.
        if (homeStage == null) {
          var parent = mihomoHome.parent;
          while (await FileSystemEntity.type(parent.path, followLinks: false) ==
              FileSystemEntityType.notFound) {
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

    await db.transaction(() async {
      await loadDb(db, c.tables);
      if (schema < 4) await db.ownNodesIntoLibrary();
      if (schema < 5) {
        await db.customStatement(
          "UPDATE nodes SET engine = 'auto' WHERE engine = 'mihomo'",
        );
      }
      final raw = Directory('${dataDir.path}/raw');
      if (await raw.exists()) {
        final old = await raw.rename('${stage.path}/previous-raw');
        undo.add(() async {
          await old.rename(raw.path);
        });
      }
      await stagedRaw.rename(raw.path);
      undo.add(() async {
        await raw.rename(stagedRaw.path);
      });

      for (final e in homeFiles.entries) {
        var parent = mihomoHome;
        await ensureDirectory(parent);
        final parts = e.key.split('/');
        for (final part in parts.take(parts.length - 1)) {
          parent = Directory('${parent.path}/$part');
          await ensureDirectory(parent);
        }
        final target = File('${parent.path}/${parts.last}');
        final type = await FileSystemEntity.type(
          target.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.file) {
          final old = File('${homeStage!.path}/previous/${e.key}');
          await old.parent.create(recursive: true);
          await target.rename(old.path);
          undo.add(() async {
            await old.rename(target.path);
          });
        } else if (type != FileSystemEntityType.notFound) {
          throw FileSystemException(
            'Expected a regular provider file',
            target.path,
          );
        }
        await e.value.rename(target.path);
        undo.add(() async {
          await target.delete();
        });
      }
      if (settings != null) {
        final previous = settings.export();
        undo.add(() => settings.import(previous));
        await settings.import(c.settings);
      }
    });
  } catch (_) {
    // Try every undo, even if an external process locks one file. Preserve
    // the recovery directories if anything could not be put back.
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
      throw BackupException(
        'Restore rollback failed ($rollbackError). Recovery files: ${stage.path}, ${homeStage?.path ?? stage.path}',
      );
    }
    rethrow;
  } finally {
    if (!keepRecoveryFiles) {
      for (final dir in [stage, ?homeStage]) {
        try {
          await dir.delete(recursive: true);
        } on FileSystemException catch (error) {
          // The transaction is already settled. A locked temp file must
          // not report a successful restore as a failure.
          stderr.writeln('Could not clean up restore directory: $error');
        }
      }
    }
  }
}

// ------------------------------------------------------------------ db dump

/// Tables in an order that satisfies foreign keys on insert.
List<TableInfo<Table, Object?>> _tables(AppDb db) => [
  db.profiles, db.nodes, db.groups, db.groupAdditions, db.selections,
  db.rules, db.providers, db.overrides, db.borrowGroupMap, db.libraryPicks,
  db.proxifierRules, db.trafficUsageHours,
  // Core counter baselines are device-local and intentionally not carried.
  // applied_configs is not carried: it points at files the new install regenerates.
];

Future<Map<String, List<Map<String, Object?>>>> dumpDb(AppDb db) async => {
  for (final t in _tables(db))
    t.actualTableName: [
      for (final row in await db.select(t).get())
        (row as DataClass).toJson(serializer: _ser),
    ],
};

Future<void> loadDb(
  AppDb db,
  Map<String, List<Map<String, Object?>>> tables,
) async {
  final known = {for (final t in _tables(db)) t.actualTableName};
  final unknown = tables.keys.where((k) => !known.contains(k)).toList();
  if (unknown.isNotEmpty) {
    throw BackupException(tr('备份里有不认识的数据表：{0}', [unknown.join(', ')]));
  }
  await db.transaction(() async {
    for (final t in _tables(db).reversed) {
      // A pre-v7 backup has no usage data and must not erase local history.
      if (t == db.trafficUsageHours && !tables.containsKey(t.actualTableName)) {
        continue;
      }
      await db.delete(t).go();
    }
    await db.delete(db.appliedConfigs).go();
    for (final t in _tables(db)) {
      for (final row
          in tables[t.actualTableName] ?? const <Map<String, Object?>>[]) {
        final Insertable<Object?> data =
            t.map(_toColumns(t, row)) as Insertable<Object?>;
        await db.into(t).insert(data);
      }
    }
  });
}

const _ser = ValueSerializer.defaults();

/// toJson keys are camelCase Dart getters; `map` wants SQL column names.
Map<String, Object?> _toColumns(
  TableInfo<Table, Object?> t,
  Map<String, Object?> json,
) {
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
  return parts.first +
      parts
          .skip(1)
          .map((p) => p.isEmpty ? p : p[0].toUpperCase() + p.substring(1))
          .join();
}
