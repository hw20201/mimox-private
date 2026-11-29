import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/updater.dart';

Future<void> _deleteTempDir(Directory dir) async {
  for (var i = 0; i < 20; i++) {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

void main() {
  test('Windows stages the release and relaunches the requested executable', () async {
    final dir = await Directory.systemTemp.createTemp('MimoX update ');
    addTearDown(() => _deleteTempDir(dir));
    final dest = await Directory('${dir.path}/install').create();
    await File('${dest.path}/.mimox-files').writeAsString('mimox.exe\r\n旧文件-中文.txt\r\n');
    final marker = File('${dest.path}/restarted.txt');
    final app = File('${dest.path}/restart.cmd');
    await app.writeAsString('@echo off\r\necho restarted > "%~dp0restarted.txt"\r\n');
    final archive = Archive()
      ..addFile(ArchiveFile.string('mimox.exe', 'test payload'))
      ..addFile(ArchiveFile.string('data/app.so', 'new version'))
      ..addFile(ArchiveFile.string('extra.dll', 'new dll'));
    final zip = File('${dir.path}/release.zip');
    await zip.writeAsBytes(ZipEncoder().encode(archive));
    expect(await startWindowsUpdate(zip, executable: app.path, appPid: 2147483647), isNull);
    for (var i = 0; i < 150 && !await marker.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(await marker.exists(), isTrue);
    expect(await File('${dest.path}/data/app.so').readAsString(), 'new version');
    final manifestBytes = await File('${dest.path}/.mimox-files').readAsBytes();
    // Must be UTF-8 without BOM and preserve Unicode entries.
    expect(manifestBytes.take(3).toList(), isNot([0xEF, 0xBB, 0xBF]));
    final manifestText = await File('${dest.path}/.mimox-files').readAsString();
    expect(manifestText, contains('旧文件-中文.txt'));
    expect(manifestText, contains('extra.dll'));
    expect(await lastWindowsUpdateFailure(dir), isNull);
  }, skip: !Platform.isWindows);

  test('Windows rolls back partial copy failures and still relaunches old version', () async {
    final dir = await Directory.systemTemp.createTemp('MimoX rollback ');
    addTearDown(() => _deleteTempDir(dir));
    final dest = await Directory('${dir.path}/install').create();
    final dataDir = await Directory('${dest.path}/data').create();
    await File('${dest.path}/mimox.exe').writeAsString('old exe');
    await File('${dataDir.path}/app.so').writeAsString('old app');
    // Put a directory where the release tries to place a file so robocopy fails fast.
    await Directory('${dest.path}/conflict.dll').create();
    await File('${dest.path}/.mimox-files').writeAsString('mimox.exe\r\ndata\\app.so\r\n');
    final marker = File('${dest.path}/restarted-old.txt');
    final app = File('${dest.path}/restart.cmd');
    await app.writeAsString('@echo off\r\necho old > "%~dp0restarted-old.txt"\r\n');
    final archive = Archive()
      ..addFile(ArchiveFile.string('mimox.exe', 'new exe'))
      ..addFile(ArchiveFile.string('data/app.so', 'new app'))
      ..addFile(ArchiveFile.string('conflict.dll', 'cannot replace dir'))
      ..addFile(ArchiveFile.string('brand-new.dll', 'should be removed'));
    final zip = File('${dir.path}/release.zip');
    await zip.writeAsBytes(ZipEncoder().encode(archive));
    expect(await startWindowsUpdate(zip, executable: app.path, appPid: 2147483647), isNull);
    for (var i = 0; i < 200 && !await marker.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(await marker.exists(), isTrue);
    expect(await File('${dest.path}/mimox.exe').readAsString(), 'old exe');
    expect(await File('${dataDir.path}/app.so').readAsString(), 'old app');
    expect(await File('${dest.path}/brand-new.dll').exists(), isFalse);
    expect(await lastWindowsUpdateFailure(dir), isNotNull);
  }, skip: !Platform.isWindows);

  test('a failed update is reported once, a good one not at all', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-upd');
    addTearDown(() => dir.delete(recursive: true));
    final log = File('${dir.path}${Platform.pathSeparator}mimox-update.log');
    expect(await lastWindowsUpdateFailure(dir), isNull);
    await log.writeAsString('2026-11-29 01:00:00 update a -> b\n01:00:05 unpacked 32 files\n01:00:06 OK\n');
    expect(await lastWindowsUpdateFailure(dir), isNull);
    expect(await log.exists(), isFalse);
    await log.writeAsString('2026-11-29 01:00:00 update a -> b\n01:00:10 FAILED: copying into b failed (robocopy 9)\n');
    expect(await lastWindowsUpdateFailure(dir), 'copying into b failed (robocopy 9)');
    expect(await lastWindowsUpdateFailure(dir), isNull);
  });
}
