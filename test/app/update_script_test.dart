import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/updater.dart';

void main() {
  test('Windows stages the release and relaunches the requested executable', () async {
    final dir = await Directory.systemTemp.createTemp('MimoX update ');
    addTearDown(() => dir.delete(recursive: true));
    final dest = await Directory('${dir.path}/install').create();
    await File('${dest.path}/.mimox-files').writeAsString('mimox.exe\r\n');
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
    expect(await File('${dest.path}/.mimox-files').readAsString(), contains('extra.dll'));
    expect(await lastWindowsUpdateFailure(dir), isNull);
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
