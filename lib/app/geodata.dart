import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import 'version.dart';

/// GEOSITE / GEOIP rules make mihomo download these on first parse; a failed
/// download is a fatal config error (common on networks that block GitHub).
/// Bundled copies from MetaCubeX/meta-rules-dat are installed once (SPEC §3.8).
const bundledGeodata = ['GeoSite.dat', 'geoip.metadb'];

class GeodataAsset {
  const GeodataAsset({required this.localName, required this.remoteName});
  final String localName;
  final String remoteName;
}

/// Official MetaCubeX release assets mapped to mihomo's expected local names.
const geodataAssets = [
  GeodataAsset(localName: 'GeoSite.dat', remoteName: 'geosite.dat'),
  GeodataAsset(localName: 'geoip.metadb', remoteName: 'geoip.metadb'),
];

final defaultGeodataBaseUrl = Uri.parse(
  'https://github.com/MetaCubeX/meta-rules-dat/releases/latest/download/',
);

class GeodataFileStatus {
  const GeodataFileStatus({
    required this.name,
    required this.exists,
    required this.size,
    required this.modifiedAt,
  });

  final String name;
  final bool exists;
  final int size;
  final DateTime? modifiedAt;
}

class GeodataUpdateException implements Exception {
  GeodataUpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

Future<void> ensureGeodata(Directory home) async {
  await home.create(recursive: true);
  for (final name in bundledGeodata) {
    final f = File('${home.path}${Platform.pathSeparator}$name');
    if (await f.exists() && await f.length() > 0) continue;
    try {
      final data = await rootBundle.load('assets/geo/$name');
      final tmp = File('${f.path}.part');
      await tmp.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      await _replaceFile(tmp, f);
    } catch (_) {
      // mihomo still tries to download it itself
    }
  }
}

/// Reads local size and modified time of each GeoData file in [home].
Future<List<GeodataFileStatus>> geodataStatus(Directory home) async {
  final out = <GeodataFileStatus>[];
  for (final name in bundledGeodata) {
    final f = File('${home.path}${Platform.pathSeparator}$name');
    if (await f.exists()) {
      final stat = await f.stat();
      out.add(GeodataFileStatus(
        name: name,
        exists: true,
        size: stat.size,
        modifiedAt: stat.modified,
      ));
    } else {
      out.add(GeodataFileStatus(
        name: name,
        exists: false,
        size: 0,
        modifiedAt: null,
      ));
    }
  }
  return out;
}

/// Extracts a 64-character hex SHA-256 digest from a `.sha256sum` file.
String? parseSha256Sum(String text) {
  for (final line in const LineSplitter().convert(text)) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final token = trimmed.split(RegExp(r'\s+')).first.toLowerCase();
    if (RegExp(r'^[0-9a-f]{64}$').hasMatch(token)) return token;
  }
  return null;
}

/// Downloads fresh `GeoSite.dat` and `geoip.metadb` from MetaCubeX releases
/// (or [baseUrl] for tests), verifies `.sha256sum` when published, and
/// replaces each file atomically without corrupting existing files on error.
Future<List<GeodataFileStatus>> updateGeodata(
  Directory home, {
  int? proxyPort,
  Uri? baseUrl,
  void Function(String name, int received, int total)? onProgress,
}) async {
  await home.create(recursive: true);
  final base = _ensureTrailingSlash(baseUrl ?? defaultGeodataBaseUrl);
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'MimoX/$appVersion (geodata)';
  if (proxyPort != null) {
    client.findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort; DIRECT';
  }
  try {
    for (final asset in geodataAssets) {
      final expectedSha = await _fetchSha256(
        client,
        base.resolve('${asset.remoteName}.sha256sum'),
      );
      final target = File('${home.path}${Platform.pathSeparator}${asset.localName}');
      final tmp = File('${target.path}.part');
      try {
        await _downloadVerified(
          client,
          base.resolve(asset.remoteName),
          tmp,
          asset.localName,
          expectedSha256: expectedSha,
          onProgress: onProgress,
        );
        await _replaceFile(tmp, target);
      } catch (e) {
        if (await tmp.exists()) {
          try {
            await tmp.delete();
          } catch (_) {}
        }
        if (e is GeodataUpdateException) rethrow;
        throw GeodataUpdateException(tr('下载 {0} 失败：{1}', [asset.localName, e]));
      }
    }
    return await geodataStatus(home);
  } finally {
    client.close(force: true);
  }
}

Uri _ensureTrailingSlash(Uri u) =>
    u.path.endsWith('/') ? u : u.replace(path: '${u.path}/');

Future<String?> _fetchSha256(HttpClient client, Uri uri) async {
  try {
    final req = await client.getUrl(uri);
    final resp = await req.close().timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      return null;
    }
    final text = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
    return parseSha256Sum(text);
  } catch (_) {
    return null;
  }
}

Future<void> _downloadVerified(
  HttpClient client,
  Uri uri,
  File dest,
  String displayName, {
  String? expectedSha256,
  void Function(String name, int received, int total)? onProgress,
}) async {
  final req = await client.getUrl(uri);
  final resp = await req.close().timeout(const Duration(seconds: 30));
  if (resp.statusCode != 200) {
    await resp.drain<void>();
    throw GeodataUpdateException(
      tr('下载 {0} 失败（HTTP {1}）', [displayName, resp.statusCode]),
    );
  }
  final total = resp.contentLength > 0 ? resp.contentLength : -1;
  final sink = dest.openWrite();
  final digestSink = _DigestSink();
  final hasher = sha256.startChunkedConversion(digestSink);
  var received = 0;
  try {
    await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
      sink.add(chunk);
      hasher.add(chunk);
      received += chunk.length;
      onProgress?.call(displayName, received, total);
    }
    await sink.flush();
  } finally {
    await sink.close();
    hasher.close();
  }
  if (received <= 0) {
    throw GeodataUpdateException(tr('下载 {0} 失败：文件为空', [displayName]));
  }
  if (expectedSha256 != null) {
    final actual = digestSink.digest?.toString().toLowerCase();
    if (actual != expectedSha256) {
      throw GeodataUpdateException(tr('{0} 校验失败，已保留原文件', [displayName]));
    }
  }
}

Future<void> _replaceFile(File tmp, File target) async {
  try {
    await tmp.rename(target.path);
  } catch (_) {
    // Windows can reject rename over an existing file; copy + delete fallback.
    await tmp.copy(target.path);
    await tmp.delete();
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? digest;
  @override
  void add(Digest data) => digest = data;
  @override
  void close() {}
}
