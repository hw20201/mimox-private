import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'version.dart';

/// In-app updates from GitHub Releases (both platforms).
///
/// The latest release of [updateRepo] is read from the public API without a
/// login. Its assets follow the dist names: `Acra-<ver>-android-<abi>.apk`
/// and `Acra-<ver>-windows-x64.zip`. Downloads are checked against the
/// SHA-256 digest GitHub publishes for each asset when there is one.
class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, this.size, {this.sha256});
  final String name, url;
  final int size;
  final String? sha256;
}

class Release {
  const Release({
    required this.tag,
    required this.name,
    required this.notes,
    required this.page,
    required this.assets,
  });
  final String tag, name, notes, page;
  final List<ReleaseAsset> assets;

  /// "v0.6.1" → "0.6.1".
  String get version =>
      tag.startsWith('v') || tag.startsWith('V') ? tag.substring(1) : tag;

  static Release fromJson(Map<String, Object?> j) => Release(
    tag: '${j['tag_name'] ?? ''}',
    name: '${j['name'] ?? j['tag_name'] ?? ''}',
    notes: '${j['body'] ?? ''}',
    page: '${j['html_url'] ?? ''}',
    assets: [
      for (final a in (j['assets'] as List? ?? const []))
        if (a is Map)
          ReleaseAsset(
            '${a['name']}',
            '${a['browser_download_url']}',
            (a['size'] as num?)?.toInt() ?? 0,
            sha256:
                (a['digest'] is String &&
                    (a['digest'] as String).startsWith('sha256:'))
                ? (a['digest'] as String).substring(7).toLowerCase()
                : null,
          ),
    ],
  );
}

/// Compares "0.6.0", "v0.6.10", "1.0.0-beta.2": numbers part by part; a
/// pre-release sorts before its release. Negative when [a] is older.
int compareVersions(String a, String b) {
  String strip(String v) =>
      v.trim().replaceFirst(RegExp('^[vV]'), '').split('+').first;
  final (pa, preA) = _split(strip(a));
  final (pb, preB) = _split(strip(b));
  for (var i = 0; i < 3; i++) {
    final d = (i < pa.length ? pa[i] : 0) - (i < pb.length ? pb[i] : 0);
    if (d != 0) return d;
  }
  if (preA == preB) return 0;
  if (preA == null) return 1;
  if (preB == null) return -1;
  return preA.compareTo(preB);
}

(List<int>, String?) _split(String v) {
  final dash = v.indexOf('-');
  final core = dash < 0 ? v : v.substring(0, dash);
  return (
    [for (final p in core.split('.')) int.tryParse(p) ?? 0],
    dash < 0 ? null : v.substring(dash + 1),
  );
}

/// The asset for this device: the APK for [abi] (or a universal one) on
/// Android, the x64 zip on Windows.
ReleaseAsset? assetFor(Release r, {required bool android, String? abi}) {
  if (android) {
    final apks = [
      for (final a in r.assets)
        if (a.name.toLowerCase().startsWith('acra-') &&
            a.name.toLowerCase().endsWith('.apk'))
          a,
    ];
    return apks
            .where((a) => abi != null && a.name.endsWith('-android-$abi.apk'))
            .firstOrNull ??
        apks.where((a) => a.name.contains('universal')).firstOrNull;
  }
  return r.assets
      .where((a) => a.name.toLowerCase().endsWith('windows-x64.zip'))
      .firstOrNull;
}

HttpClient _client(int? proxyPort) {
  final c = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'Acra/$appVersion (update check)';
  // While connected, go through the local proxy: GitHub may not be reachable
  // directly.
  if (proxyPort != null) {
    c.findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort; DIRECT';
  }
  return c;
}

/// The latest published release, or null when there is none yet.
Future<Release?> fetchLatest({int? proxyPort}) async {
  final c = _client(proxyPort);
  try {
    final req = await c.getUrl(
      Uri.parse('https://api.github.com/repos/$updateRepo/releases/latest'),
    );
    req.headers.set('Accept', 'application/vnd.github+json');
    final resp = await req.close().timeout(const Duration(seconds: 20));
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode == 404) return null;
    if (resp.statusCode != 200) {
      throw HttpException('GitHub ${resp.statusCode}');
    }
    return Release.fromJson(Map<String, Object?>.from(jsonDecode(body) as Map));
  } finally {
    c.close(force: true);
  }
}

/// Downloads [a] into [dir]; checks the published SHA-256 when there is one.
Future<File> download(
  ReleaseAsset a,
  Directory dir, {
  int? proxyPort,
  void Function(int got, int total)? onProgress,
}) async {
  await dir.create(recursive: true);
  final out = File('${dir.path}${Platform.pathSeparator}${a.name}');
  final c = _client(proxyPort);
  try {
    final resp = await (await c.getUrl(Uri.parse(a.url))).close();
    if (resp.statusCode != 200) {
      throw HttpException('download ${resp.statusCode}');
    }
    final total = resp.contentLength > 0 ? resp.contentLength : a.size;
    final sink = out.openWrite();
    final hash = AccumulatorSink<Digest>();
    final hasher = sha256.startChunkedConversion(hash);
    var got = 0;
    var ok = false;
    try {
      await for (final chunk in resp) {
        sink.add(chunk);
        hasher.add(chunk);
        got += chunk.length;
        onProgress?.call(got, total);
      }
      await sink.flush();
      ok = true;
    } finally {
      await sink.close();
      hasher.close();
      if (!ok && await out.exists()) {
        try {
          await out.delete();
        } catch (_) {}
      }
    }
    final want = a.sha256;
    if (want != null && hash.events.single.toString() != want) {
      await out.delete();
      throw StateError('SHA-256 mismatch for ${a.name}');
    }
    return out;
  } finally {
    c.close(force: true);
  }
}

class AccumulatorSink<T> implements Sink<T> {
  final events = <T>[];
  @override
  void add(T event) => events.add(event);
  @override
  void close() {}
}

/// The script that swaps the app folder after Acra quits. It runs hidden
/// with no console (Windows PowerShell 5.1): progress output must be off
/// (drawing a progress bar there fails, and before 0.7.5 that ended the
/// script before anything was copied), the zip is unpacked with .NET, the
/// helpers still running from the folder (core, Xray) are stopped, every
/// step goes to mimox-update.log next to the zip, and Acra is started again
/// whatever happened (the new version, or the old one after a failure).
const windowsUpdateScript = r'''
param([string]$Zip, [string]$Dest, [int]$AppPid, [string]$Exe)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$log = Join-Path (Split-Path -Parent $Zip) 'mimox-update.log'
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
function Log([string]$m) {
  $line = (Get-Date -Format 'HH:mm:ss') + ' ' + $m + "`r`n"
  for ($i = 0; $i -lt 5; $i++) {
    try { [IO.File]::AppendAllText($log, $line, $utf8NoBom); return } catch { Start-Sleep -Milliseconds 50 }
  }
}
[IO.File]::WriteAllText($log, ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' update ' + $Zip + ' -> ' + $Dest + "`r`n"), $utf8NoBom)
try {
  $tmp = Join-Path $env:TEMP ('mimox-update-' + [guid]::NewGuid())
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [IO.Compression.ZipFile]::ExtractToDirectory($Zip, $tmp)
  foreach ($required in 'mimox.exe', 'data/app.so') {
    if (-not (Test-Path -LiteralPath (Join-Path $tmp $required) -PathType Leaf)) { throw "Missing $required" }
  }
  Log 'READY'
  $app = Get-Process -Id $AppPid -ErrorAction SilentlyContinue
  if ($app -and -not $app.WaitForExit(120000)) { throw 'Application did not exit' }
  $restart = $true
  # Paths compared in one form (8.3 short names), whichever form each came in.
  $fso = New-Object -ComObject Scripting.FileSystemObject
  $prefix = $fso.GetFolder($Dest).ShortPath.TrimEnd('\') + '\'
  foreach ($p in Get-CimInstance Win32_Process) {
    if ($p.Name -notin 'mimox-core.exe', 'xray.exe' -or -not $p.ExecutablePath) { continue }
    try { $helperPath = $fso.GetFile($p.ExecutablePath).ShortPath } catch { continue }
    if ($helperPath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
      Log ('stopping ' + $p.Name + ' ' + $p.ProcessId)
      Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
  }
  Start-Sleep -Milliseconds 800
  $unpacked = Get-ChildItem -LiteralPath $tmp -Recurse -File
  Log ('unpacked ' + $unpacked.Count + ' files')
  $destClean = (Get-Item -LiteralPath $Dest).FullName.TrimEnd('\')
  $tmpPrefix = (Get-Item -LiteralPath $tmp).FullName.TrimEnd('\') + '\'
  $backup = Join-Path $env:TEMP ('mimox-backup-' + [guid]::NewGuid())
  $created = New-Object System.Collections.Generic.List[string]
  $backedUp = $false
  $keepBackup = $false
  $manifest = Join-Path $destClean '.mimox-files'
  $manifestBackedUp = $false
  New-Item -ItemType Directory -Force -Path $backup | Out-Null
  $bakPrefix = (Get-Item -LiteralPath $backup).FullName.TrimEnd('\') + '\'
  foreach ($f in $unpacked) {
    $rel = $f.FullName.Substring($tmpPrefix.Length)
    $dstFile = Join-Path $destClean $rel
    if (Test-Path -LiteralPath $dstFile -PathType Leaf) {
      $bakFile = Join-Path $backup $rel
      $bakDir = Split-Path -Parent $bakFile
      if (-not (Test-Path -LiteralPath $bakDir)) { New-Item -ItemType Directory -Force -Path $bakDir | Out-Null }
      [IO.File]::Copy($dstFile, $bakFile, $true)
    } else {
      $created.Add($rel)
    }
  }
  if (Test-Path -LiteralPath $manifest -PathType Leaf) {
    [IO.File]::Copy($manifest, (Join-Path $backup '.mimox-files'), $true)
    $manifestBackedUp = $true
  }
  $backedUp = $true
  foreach ($f in $unpacked) {
    $rel = $f.FullName.Substring($tmpPrefix.Length)
    $dstFile = Join-Path $destClean $rel
    $dstDir = Split-Path -Parent $dstFile
    if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Force -Path $dstDir | Out-Null }
    $copied = $false
    $lastErr = $null
    for ($try = 0; $try -lt 8; $try++) {
      try {
        [IO.File]::Copy($f.FullName, $dstFile, $true)
        $copied = $true
        break
      } catch {
        $lastErr = $_.Exception.Message
        Start-Sleep -Milliseconds 250
      }
    }
    if (-not $copied) { throw ('copying ' + $rel + ' failed: ' + $lastErr) }
  }
  foreach ($required in 'mimox.exe', 'data/app.so') {
    if (-not (Test-Path -LiteralPath (Join-Path $destClean $required) -PathType Leaf)) {
      throw ('verification failed: missing ' + $required)
    }
  }
  if (Test-Path -LiteralPath $manifest -PathType Leaf) {
    try {
      $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
      $lines = New-Object System.Collections.Generic.List[string]
      foreach ($l in [IO.File]::ReadAllLines($manifest, [Text.Encoding]::UTF8)) {
        $t = $l.TrimStart([char]0xFEFF).Trim()
        if ($t -and $seen.Add($t)) { $lines.Add($t) }
      }
      foreach ($f in $unpacked) {
        $rel = $f.FullName.Substring($tmpPrefix.Length)
        if ($rel -and $seen.Add($rel)) { $lines.Add($rel) }
      }
      $utf8NoBom = New-Object System.Text.UTF8Encoding $false
      [IO.File]::WriteAllLines($manifest, $lines, $utf8NoBom)
    } catch {}
  }
  Log 'OK'
} catch {
  Log ('FAILED: ' + $_.Exception.Message)
  if ($backedUp) {
    Log 'rolling back'
    $rollbackErrors = New-Object System.Collections.Generic.List[string]
    try {
      foreach ($rel in $created) {
        $p = Join-Path $destClean $rel
        if (Test-Path -LiteralPath $p -PathType Leaf) {
          $removed = $false
          $rmErr = $null
          for ($try = 0; $try -lt 4; $try++) {
            try {
              Remove-Item -LiteralPath $p -Force
              $removed = $true
              break
            } catch {
              $rmErr = $_.Exception.Message
              Start-Sleep -Milliseconds 150
            }
          }
          if (-not $removed -and (Test-Path -LiteralPath $p -PathType Leaf)) {
            $rollbackErrors.Add('remove ' + $rel + ': ' + $rmErr)
          }
        }
      }
      foreach ($bf in Get-ChildItem -LiteralPath $backup -Recurse -File) {
        $rel = $bf.FullName.Substring($bakPrefix.Length)
        $dstFile = Join-Path $destClean $rel
        $restored = $false
        $rsErr = $null
        for ($try = 0; $try -lt 8; $try++) {
          try {
            $dstDir = Split-Path -Parent $dstFile
            if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Force -Path $dstDir | Out-Null }
            [IO.File]::Copy($bf.FullName, $dstFile, $true)
            $restored = $true
            break
          } catch {
            $rsErr = $_.Exception.Message
            Start-Sleep -Milliseconds 250
          }
        }
        if (-not $restored) {
          $rollbackErrors.Add('restore ' + $rel + ': ' + $rsErr)
        }
      }
      if ($manifestBackedUp -and (Test-Path -LiteralPath (Join-Path $backup '.mimox-files') -PathType Leaf)) {
        try {
          [IO.File]::Copy((Join-Path $backup '.mimox-files'), $manifest, $true)
        } catch {
          $rollbackErrors.Add('restore .mimox-files: ' + $_.Exception.Message)
        }
      }
    } catch {
      $rollbackErrors.Add($_.Exception.Message)
    }
    if ($rollbackErrors.Count -eq 0) {
      Log 'rolled back'
    } else {
      $keepBackup = $true
      $restart = $false
      Log ('FAILED: rollback incomplete; backup kept at ' + $backup + ' (' + ($rollbackErrors -join '; ') + ')')
    }
  }
} finally {
  if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
  if (-not $keepBackup -and $backup -and (Test-Path -LiteralPath $backup)) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($restart) {
  try {
    Start-Process -FilePath $Exe -WorkingDirectory $Dest
  } catch { Log ('FAILED: restart: ' + $_.Exception.Message) }
}
''';

/// The result of the last update attempt (Windows), read once at start:
/// null when there was none or it worked, else why it failed.
Future<String?> lastWindowsUpdateFailure(Directory updatesDir) async {
  final log = File(
    '${updatesDir.path}${Platform.pathSeparator}mimox-update.log',
  );
  if (!await log.exists()) return null;
  final lines = await log.readAsLines();
  await log.delete();
  final failed = [
    for (final l in lines)
      if (l.contains('FAILED: ')) l.substring(l.indexOf('FAILED: ') + 8),
  ];
  if (failed.isNotEmpty) return failed.join(' | ');
  return lines.any((line) => line.endsWith(' OK'))
      ? null
      : 'Windows update interrupted';
}

/// Windows: after the app quits, a script unpacks [zip] over the install
/// folder and starts Acra again. Returns an error, or null when the script
/// is running (the caller then quits).
Future<String?> startWindowsUpdate(
  File zip, {
  String? executable,
  int? appPid,
}) async {
  final exe = executable ?? Platform.resolvedExecutable;
  final dest = File(exe).parent.path;
  // The install folder must be writable without elevation (portable zip).
  try {
    final probe = File('$dest${Platform.pathSeparator}.mimox-update-probe');
    await probe.writeAsString('x');
    await probe.delete();
  } catch (_) {
    return 'not writable: $dest';
  }
  final script = File(
    '${zip.parent.path}${Platform.pathSeparator}mimox-update.ps1',
  );
  final log = File(
    '${zip.parent.path}${Platform.pathSeparator}mimox-update.log',
  );
  if (await log.exists()) await log.delete();
  await script.writeAsString(windowsUpdateScript);
  // Windows PowerShell 5.1 requires valid standard handles at startup.
  final helper = await Process.start(
    '${Platform.environment['SystemRoot']}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
    [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-File',
      script.path,
      '-Zip',
      zip.path,
      '-Dest',
      dest,
      '-AppPid',
      '${appPid ?? pid}',
      '-Exe',
      exe,
    ],
  );
  final earlyError = StringBuffer();
  helper.stderr.transform(systemEncoding.decoder).listen(earlyError.write);
  unawaited(helper.stdout.drain<void>());
  int? exitCode;
  unawaited(
    helper.exitCode.then<void>((code) {
      exitCode = code;
    }),
  );
  await helper.stdin.close();
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(minutes: 2)) {
    if (await log.exists()) {
      try {
        final lines = await log.readAsLines();
        for (final line in lines) {
          if (line.contains('FAILED: ')) {
            helper.kill();
            return line;
          }
          if (line.endsWith(' READY')) return null;
        }
      } on FileSystemException {
        // PowerShell may hold the log briefly while appending; retry next tick.
      }
    }
    if (exitCode != null) {
      final err = earlyError.toString().trim();
      return err.isNotEmpty
          ? err
          : 'Windows updater exited before it was ready (code $exitCode)';
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  helper.kill();
  return 'Windows updater did not become ready: ${log.path}';
}
