import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:acra/app/backup.dart';
import 'package:acra/data/db.dart';
import 'package:acra/app/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<int> zipOf(Map<String, String> files) {
  final a = Archive();
  for (final e in files.entries) {
    final b = utf8.encode(e.value);
    a.addFile(ArchiveFile(e.key, b.length, b));
  }
  return ZipEncoder().encode(a);
}

const manifest = '{"app":"Acra","format":1,"schema":6}';

void main() {
  test(
    'Acra accepts a legacy MimoX backup only through explicit backup import',
    () {
      final imported = readBackup(
        zipOf({
          'manifest.json': '{"app":"MimoX","format":1,"schema":6}',
          'db.json': '{"profiles":[],"nodes":[]}',
          'settings.json': '{}',
        }),
      );
      expect(imported.manifest['app'], 'MimoX');
      expect(imported.tables['profiles'], isEmpty);
    },
  );

  test('a backup without its database is refused, not restored as empty (review 0.7.5 #3)', () {
    expect(
      () => readBackup(zipOf({'manifest.json': manifest})),
      throwsA(isA<BackupException>()),
    );
    expect(
      () => readBackup(
        zipOf({'manifest.json': manifest, 'db.json': '{"rules":[]}'}),
      ),
      throwsA(isA<BackupException>()),
    );
  });

  test(
    'a backup missing a subscription file the database points at is refused',
    () {
      final db = jsonEncode({
        'profiles': [
          {'id': 1, 'rawRelPath': 'raw/1.txt'},
        ],
        'nodes': [],
      });
      expect(
        () => readBackup(
          zipOf({
            'manifest.json': manifest,
            'db.json': db,
            'settings.json': '{}',
          }),
        ),
        throwsA(isA<BackupException>()),
      );
      final ok = readBackup(
        zipOf({
          'manifest.json': manifest,
          'db.json': db,
          'settings.json': '{}',
          'files/raw/1.txt': 'sub',
        }),
      );
      expect(ok.files.keys, contains('raw/1.txt'));
    },
  );

  test('a provider-cache failure restores database, raw files and earlier cache files', () async {
    final db = AppDb(NativeDatabase.memory());
    final dir = await Directory.systemTemp.createTemp('mimox-restore');
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    await db
        .into(db.profiles)
        .insert(ProfilesCompanion.insert(kind: 'library', name: 'original'));
    final before = await dumpDb(db);
    final raw = File('${dir.path}/raw/old.txt')..createSync(recursive: true);
    raw.writeAsStringSync('old subscription');
    final home = Directory('${dir.path}/mihomo')..createSync();
    final cache = File('${home.path}/first.mrs')
      ..writeAsStringSync('old cache');
    // A directory at a file destination fails on Windows and Android.
    Directory('${home.path}/blocked.mrs').createSync();
    final c = BackupContents(
      {'schema': db.schemaVersion},
      {...before, 'profiles': []},
      {},
      {
        'raw/new.txt': utf8.encode('new subscription'),
        'mihomo/first.mrs': utf8.encode('new cache'),
        'mihomo/new/cache.mrs': utf8.encode('new file'),
        'mihomo/blocked.mrs': utf8.encode('blocked'),
      },
    );

    await expectLater(
      restoreBackup(c, db: db, dataDir: dir, mihomoHome: home),
      throwsA(isA<FileSystemException>()),
    );
    expect(await dumpDb(db), before);
    expect(raw.readAsStringSync(), 'old subscription');
    expect(File('${dir.path}/raw/new.txt').existsSync(), isFalse);
    expect(cache.readAsStringSync(), 'old cache');
    expect(Directory('${home.path}/new').existsSync(), isFalse);
    expect(Directory('${home.path}/blocked.mrs').existsSync(), isTrue);
  });

  test('restoring preferences replaces old keys and a write failure restores the entire snapshot', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({
      'obsolete': 'keep on failure',
      'value': 'old',
    });
    final settings = AppSettings(await SharedPreferences.getInstance());
    final db = AppDb(NativeDatabase.memory());
    final dir = await Directory.systemTemp.createTemp('mimox-settings-restore');
    final home = Directory('${dir.path}/mihomo')..createSync();
    final cache = File('${home.path}/cache.mrs')..writeAsStringSync('old');
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    final empty = await dumpDb(db);
    await db
        .into(db.profiles)
        .insert(ProfilesCompanion.insert(kind: 'library', name: 'original'));
    final before = await dumpDb(db);
    final previousSettings = settings.export();
    final c = BackupContents(
      {'schema': db.schemaVersion},
      empty,
      {
        'value': 'changed',
        'invalid': {'nested': true},
      },
      {'mihomo/cache.mrs': utf8.encode('new')},
    );

    await expectLater(
      restoreBackup(
        c,
        db: db,
        dataDir: dir,
        mihomoHome: home,
        settings: settings,
      ),
      throwsFormatException,
    );
    expect(settings.export(), previousSettings);
    expect(await dumpDb(db), before);
    expect(cache.readAsStringSync(), 'old');

    c.settings
      ..remove('invalid')
      ..['apps'] = ['one', 'two'];
    await restoreBackup(
      c,
      db: db,
      dataDir: dir,
      mihomoHome: home,
      settings: settings,
    );
    expect(settings.export(), c.settings);
    expect(await dumpDb(db), empty);
    expect(cache.readAsStringSync(), 'new');
  });

  test(
    'an incomplete current-schema table set is refused before replacing data',
    () async {
      final db = AppDb(NativeDatabase.memory());
      final dir = await Directory.systemTemp.createTemp('mimox-restore');
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      await db
          .into(db.profiles)
          .insert(ProfilesCompanion.insert(kind: 'library', name: 'original'));
      final before = await dumpDb(db);
      final tables = {...before, 'profiles': <Map<String, Object?>>[]}
        ..remove('overrides');
      final c = BackupContents({'schema': db.schemaVersion}, tables, {}, {});
      await expectLater(
        restoreBackup(
          c,
          db: db,
          dataDir: dir,
          mihomoHome: Directory('${dir.path}/home'),
        ),
        throwsA(isA<BackupException>()),
      );
      expect(await dumpDb(db), before);
    },
  );

  test('a restore that fails part way leaves the old files and data', () async {
    final db = AppDb(NativeDatabase.memory());
    final dir = await Directory.systemTemp.createTemp('mimox-restore');
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    File('${dir.path}/raw/7.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('old subscription');
    // A row the database refuses: the load fails inside its transaction.
    final c = BackupContents(
      {'app': 'Acra', 'format': 1, 'schema': db.schemaVersion},
      {
        ...await dumpDb(db),
        'profiles': [
          {'unknown': 1},
        ],
        'nodes': [],
      },
      {},
      {'raw/8.txt': utf8.encode('new')},
    );
    await expectLater(
      restoreBackup(
        c,
        db: db,
        dataDir: dir,
        mihomoHome: Directory('${dir.path}/mihomo'),
      ),
      throwsA(anything),
    );
    expect(
      File('${dir.path}/raw/7.txt').readAsStringSync(),
      'old subscription',
    );
    expect(File('${dir.path}/raw/8.txt').existsSync(), isFalse);
    expect(Directory('${dir.path}/restore-staging').existsSync(), isFalse);
  });
}
