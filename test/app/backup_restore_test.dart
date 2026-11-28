import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/data/db.dart';

List<int> zipOf(Map<String, String> files) {
  final a = Archive();
  for (final e in files.entries) {
    final b = utf8.encode(e.value);
    a.addFile(ArchiveFile(e.key, b.length, b));
  }
  return ZipEncoder().encode(a);
}

const manifest = '{"app":"MimoX","format":1,"schema":9}';

void main() {
  test('a backup without its database is refused, not restored as empty (review 0.7.5 #3)', () {
    expect(() => readBackup(zipOf({'manifest.json': manifest})), throwsA(isA<BackupException>()));
    expect(() => readBackup(zipOf({'manifest.json': manifest, 'db.json': '{"rules":[]}'})), throwsA(isA<BackupException>()));
  });

  test('a backup missing a subscription file the database points at is refused', () {
    final db = jsonEncode({
      'profiles': [
        {'id': 1, 'rawRelPath': 'raw/1.txt'},
      ],
      'nodes': [],
    });
    expect(() => readBackup(zipOf({'manifest.json': manifest, 'db.json': db})), throwsA(isA<BackupException>()));
    final ok = readBackup(zipOf({'manifest.json': manifest, 'db.json': db, 'files/raw/1.txt': 'sub'}));
    expect(ok.files.keys, contains('raw/1.txt'));
  });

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
      {'app': 'MimoX', 'format': 1, 'schema': 9},
      {
        'profiles': [
          {'unknown': 1},
        ],
        'nodes': [],
      },
      {},
      {'raw/8.txt': utf8.encode('new')},
    );
    await expectLater(restoreBackup(c, db: db, dataDir: dir, mihomoHome: Directory('${dir.path}/mihomo')), throwsA(anything));
    expect(File('${dir.path}/raw/7.txt').readAsStringSync(), 'old subscription');
    expect(File('${dir.path}/raw/8.txt').existsSync(), isFalse);
    expect(Directory('${dir.path}/restore-staging').existsSync(), isFalse);
  });
}
