import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/updater.dart';

void main() {
  test('the update script runs without a console and always restarts MimoX', () {
    // Before 0.7.5 Expand-Archive's progress bar failed with no console and
    // ended the script before anything was copied.
    expect(windowsUpdateScript, contains(r"$ProgressPreference = 'SilentlyContinue'"));
    expect(windowsUpdateScript, isNot(contains('Expand-Archive')));
    expect(windowsUpdateScript, contains('ZipFile]::ExtractToDirectory'));
    // The restart comes after the try / catch, so it happens either way.
    expect(windowsUpdateScript.lastIndexOf('Start-Process -FilePath \$Exe'), greaterThan(windowsUpdateScript.lastIndexOf('} catch {')));
  });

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
