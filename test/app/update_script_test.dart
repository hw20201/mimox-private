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

/// These run the Windows update script and the program it relaunches.
final Object _windowsOnly = Platform.isWindows ? false : 'Windows only: runs the Windows update script';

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
  }, skip: _windowsOnly);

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
  }, skip: _windowsOnly);

  test('Windows keeps backup and refuses to relaunch when rollback also fails', () async {
    final dir = await Directory.systemTemp.createTemp('MimoX rollback-fail ');
    Directory? preservedBackup;
    addTearDown(() async {
      final b = preservedBackup;
      if (b != null) await _deleteTempDir(b);
      await _deleteTempDir(dir);
    });
    final dest = await Directory('${dir.path}/install').create();
    final dataDir = await Directory('${dest.path}/data').create();
    await File('${dest.path}/mimox.exe').writeAsString('old exe');
    await File('${dataDir.path}/app.so').writeAsString('old app');
    final lockedFile = File('${dest.path}/locked.dll');
    await lockedFile.writeAsString('old locked dll');
    final marker = File('${dest.path}/restarted-broken.txt');
    final app = File('${dest.path}/restart.cmd');
    await app.writeAsString('@echo off\r\necho broken > "%~dp0restarted-broken.txt"\r\n');

    final archive = Archive()
      ..addFile(ArchiveFile.string('mimox.exe', 'new exe'))
      ..addFile(ArchiveFile.string('data/app.so', 'new app'))
      ..addFile(ArchiveFile.string('locked.dll', 'new locked dll'));
    final zip = File('${dir.path}/release.zip');
    await zip.writeAsBytes(ZipEncoder().encode(archive));

    // Hold a real Windows FileShare.Read handle on locked.dll (same sharing mode
    // as a loaded DLL): backup can still read it, while both copy AND rollback
    // fail when trying to overwrite it.
    final holder = await Process.start(
      'powershell',
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'$fs = [IO.File]::Open($env:LOCK_TARGET, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read); Write-Output "LOCKED"; Start-Sleep -Seconds 60; $fs.Close()',
      ],
      environment: {'LOCK_TARGET': lockedFile.path},
    );
    try {
      await holder.stdout
          .transform(const SystemEncoding().decoder)
          .firstWhere((s) => s.contains('LOCKED'))
          .timeout(const Duration(seconds: 10));
      expect(await startWindowsUpdate(zip, executable: app.path, appPid: 2147483647), isNull);
      final log = File('${dir.path}/mimox-update.log');
      String text = '';
      for (var i = 0; i < 200; i++) {
        if (await log.exists()) {
          text = await log.readAsString();
          if (text.contains('rollback incomplete')) break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(text, contains('rollback incomplete'));
      final m = RegExp(r'backup kept at ([^\r\n(]+)').firstMatch(text);
      expect(m, isNotNull);
      final backupDir = Directory(m!.group(1)!.trim());
      preservedBackup = backupDir;
      expect(await backupDir.exists(), isTrue);
      expect(await File('${backupDir.path}/mimox.exe').readAsString(), 'old exe');
      expect(await File('${backupDir.path}/locked.dll').readAsString(), 'old locked dll');
      // Must NOT relaunch when rollback is incomplete.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(await marker.exists(), isFalse);
      final report = await lastWindowsUpdateFailure(dir);
      expect(report, contains('rollback incomplete'));
      expect(report, contains(backupDir.path));
    } finally {
      holder.kill();
      await holder.exitCode.timeout(const Duration(seconds: 5), onTimeout: () => -1);
    }
  }, skip: _windowsOnly);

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
