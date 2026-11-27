import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'version.dart';

/// In-app updates from GitHub Releases (both platforms).
///
/// The latest release of [updateRepo] is read from the public API without a
/// login. Its assets follow the dist names: `MimoX-<ver>-android-<abi>.apk`
/// and `MimoX-<ver>-windows-x64.zip`. Downloads are checked against the
/// SHA-256 digest GitHub publishes for each asset when there is one.
class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, this.size, {this.sha256});
  final String name, url;
  final int size;
  final String? sha256;
}

class Release {
  const Release({required this.tag, required this.name, required this.notes, required this.page, required this.assets});
  final String tag, name, notes, page;
  final List<ReleaseAsset> assets;

  /// "v0.6.1" → "0.6.1".
  String get version => tag.startsWith('v') || tag.startsWith('V') ? tag.substring(1) : tag;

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
                sha256: (a['digest'] is String && (a['digest'] as String).startsWith('sha256:'))
                    ? (a['digest'] as String).substring(7).toLowerCase()
                    : null,
              ),
        ],
      );
}

/// Compares "0.6.0", "v0.6.10", "1.0.0-beta.2": numbers part by part; a
/// pre-release sorts before its release. Negative when [a] is older.
int compareVersions(String a, String b) {
  String strip(String v) => v.trim().replaceFirst(RegExp('^[vV]'), '').split('+').first;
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
  return ([for (final p in core.split('.')) int.tryParse(p) ?? 0], dash < 0 ? null : v.substring(dash + 1));
}

/// The asset for this device: the APK for [abi] (or a universal one) on
/// Android, the x64 zip on Windows.
ReleaseAsset? assetFor(Release r, {required bool android, String? abi}) {
  if (android) {
    final apks = [for (final a in r.assets) if (a.name.toLowerCase().endsWith('.apk')) a];
    return apks.where((a) => abi != null && a.name.endsWith('-android-$abi.apk')).firstOrNull ??
        apks.where((a) => a.name.contains('universal')).firstOrNull;
  }
  return r.assets.where((a) => a.name.toLowerCase().endsWith('windows-x64.zip')).firstOrNull;
}

HttpClient _client(int? proxyPort) {
  final c = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'MimoX/$appVersion (update check)';
  // While connected, go through the local proxy: GitHub may not be reachable
  // directly.
  if (proxyPort != null) c.findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort; DIRECT';
  return c;
}

/// The latest published release, or null when there is none yet.
Future<Release?> fetchLatest({int? proxyPort}) async {
  final c = _client(proxyPort);
  try {
    final req = await c.getUrl(Uri.parse('https://api.github.com/repos/$updateRepo/releases/latest'));
    req.headers.set('Accept', 'application/vnd.github+json');
    final resp = await req.close().timeout(const Duration(seconds: 20));
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode == 404) return null;
    if (resp.statusCode != 200) throw HttpException('GitHub ${resp.statusCode}');
    return Release.fromJson(Map<String, Object?>.from(jsonDecode(body) as Map));
  } finally {
    c.close(force: true);
  }
}

/// Downloads [a] into [dir]; checks the published SHA-256 when there is one.
Future<File> download(ReleaseAsset a, Directory dir, {int? proxyPort, void Function(int got, int total)? onProgress}) async {
  await dir.create(recursive: true);
  final out = File('${dir.path}${Platform.pathSeparator}${a.name}');
  final c = _client(proxyPort);
  try {
    final resp = await (await c.getUrl(Uri.parse(a.url))).close();
    if (resp.statusCode != 200) throw HttpException('download ${resp.statusCode}');
    final total = resp.contentLength > 0 ? resp.contentLength : a.size;
    final sink = out.openWrite();
    final hash = AccumulatorSink<Digest>();
    final hasher = sha256.startChunkedConversion(hash);
    var got = 0;
    await for (final chunk in resp) {
      sink.add(chunk);
      hasher.add(chunk);
      got += chunk.length;
      onProgress?.call(got, total);
    }
    await sink.close();
    hasher.close();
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

/// Windows: after the app quits, a script unpacks [zip] over the install
/// folder and starts MimoX again. Returns an error, or null when the script
/// is running (the caller then quits).
Future<String?> startWindowsUpdate(File zip) async {
  final exe = Platform.resolvedExecutable;
  final dest = File(exe).parent.path;
  // The install folder must be writable without elevation (portable zip).
  try {
    final probe = File('$dest${Platform.pathSeparator}.mimox-update-probe');
    await probe.writeAsString('x');
    await probe.delete();
  } catch (_) {
    return 'not writable: $dest';
  }
  final script = File('${zip.parent.path}${Platform.pathSeparator}mimox-update.ps1');
  await script.writeAsString(r'''
param([string]$Zip, [string]$Dest, [int]$AppPid, [string]$Exe)
$ErrorActionPreference = 'Stop'
try { Wait-Process -Id $AppPid -Timeout 60 -ErrorAction SilentlyContinue } catch {}
Start-Sleep -Milliseconds 800
$tmp = Join-Path $env:TEMP ('mimox-update-' + [guid]::NewGuid())
Expand-Archive -LiteralPath $Zip -DestinationPath $tmp -Force
robocopy $tmp $Dest /E /R:5 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { exit 1 }
Remove-Item -Recurse -Force $tmp
Start-Process -FilePath $Exe
''');
  await Process.start(
    'powershell',
    ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', script.path,
      '-Zip', zip.path, '-Dest', dest, '-AppPid', '$pid', '-Exe', exe],
    mode: ProcessStartMode.detached,
  );
  return null;
}
