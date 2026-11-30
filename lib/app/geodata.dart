import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../domain/mmdb.dart';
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

/// Validates that a staged GeoData file can actually be parsed before committing.
void validateGeodataBytes(String localName, Uint8List bytes) {
  if (bytes.isEmpty) {
    throw GeodataUpdateException(tr('{0} 内容为空，已保留原文件', [localName]));
  }
  if (localName.toLowerCase() == 'geoip.metadb') {
    try {
      final reader = MmdbReader(bytes);
      reader.lookup('8.8.8.8');
    } catch (_) {
      throw GeodataUpdateException(tr('{0} 格式校验失败，已保留原文件', [localName]));
    }
    return;
  }
  if (localName.toLowerCase() == 'geosite.dat') {
    if (!_isValidGeoSiteProtobuf(bytes)) {
      throw GeodataUpdateException(tr('{0} 格式校验失败，已保留原文件', [localName]));
    }
  }
}

/// Walks the top-level protobuf framing of `GeoSiteList` (`repeated GeoSite entry = 1`)
/// to reject truncated files, HTML error pages, or corrupted payloads.
bool _isValidGeoSiteProtobuf(Uint8List b) {
  var pos = 0;
  var entries = 0;
  while (pos < b.length) {
    final tag = _readVarint(b, pos);
    if (tag == null) return false;
    pos = tag.$2;
    final fieldNo = tag.$1 >> 3;
    final wire = tag.$1 & 0x07;
    if (fieldNo == 0) return false;
    if (wire == 2) {
      final len = _readVarint(b, pos);
      if (len == null) return false;
      pos = len.$2;
      if (len.$1 < 0 || pos + len.$1 > b.length) return false;
      if (fieldNo == 1 && len.$1 > 0) entries++;
      pos += len.$1;
    } else if (wire == 0) {
      final v = _readVarint(b, pos);
      if (v == null) return false;
      pos = v.$2;
    } else if (wire == 1) {
      if (pos + 8 > b.length) return false;
      pos += 8;
    } else if (wire == 5) {
      if (pos + 4 > b.length) return false;
      pos += 4;
    } else {
      return false;
    }
  }
  return entries > 0 && pos == b.length;
}

(int, int)? _readVarint(Uint8List b, int offset) {
  var value = 0;
  var shift = 0;
  var pos = offset;
  while (pos < b.length && shift < 63) {
    final byte = b[pos++];
    value |= (byte & 0x7F) << shift;
    if ((byte & 0x80) == 0) return (value, pos);
    shift += 7;
  }
  return null;
}

class _StagedGeodata {
  _StagedGeodata(this.asset, this.part, this.target, this.backup);
  final GeodataAsset asset;
  final File part;
  final File target;
  final File backup;
  bool hadOriginal = false;
  bool swapped = false;
}

/// Downloads fresh `GeoSite.dat` and `geoip.metadb` from MetaCubeX releases
/// (or [baseUrl] for tests), verifies SHA-256 and file format for ALL assets
/// first, and then commits both files transactionally with `.bak` rollback so
/// a partial failure never leaves a mixed or corrupted GeoData set.
Future<List<GeodataFileStatus>> updateGeodata(
  Directory home, {
  int? proxyPort,
  Uri? baseUrl,
  bool requireChecksum = true,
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
  final staged = <_StagedGeodata>[];
  try {
    // Phase 1: Download, hash-verify, and parse-validate EVERY file into `.part`
    // before touching any existing file on disk.
    for (final asset in geodataAssets) {
      final target = File('${home.path}${Platform.pathSeparator}${asset.localName}');
      final part = File('${target.path}.part');
      final backup = File('${target.path}.bak');
      final item = _StagedGeodata(asset, part, target, backup);
      staged.add(item);
      try {
        final expectedSha = await _fetchSha256(
          client,
          base.resolve('${asset.remoteName}.sha256sum'),
          asset.localName,
          requireChecksum: requireChecksum,
        );
        await _downloadVerified(
          client,
          base.resolve(asset.remoteName),
          part,
          asset.localName,
          expectedSha256: expectedSha,
          onProgress: onProgress,
        );
        validateGeodataBytes(asset.localName, await part.readAsBytes());
      } catch (e) {
        if (e is GeodataUpdateException) rethrow;
        throw GeodataUpdateException(tr('下载 {0} 失败：{1}', [asset.localName, e]));
      }
    }

    // Phase 2: Back up all existing targets first, then swap all staged files
    // together. Any swap error rolls back every file from its `.bak` copy.
    var rollbackIncomplete = false;
    try {
      for (final item in staged) {
        if (await item.backup.exists()) await item.backup.delete();
        if (await item.target.exists()) {
          await item.target.copy(item.backup.path);
          item.hadOriginal = true;
        }
      }
      for (final item in staged) {
        await _replaceFile(item.part, item.target);
        item.swapped = true;
      }
    } catch (e) {
      for (final item in staged.reversed) {
        if (!item.swapped) continue;
        try {
          if (item.hadOriginal && await item.backup.exists()) {
            await _replaceFile(item.backup, item.target, keepSourceOnFailure: true);
          } else if (await item.target.exists()) {
            await item.target.delete();
          }
        } catch (_) {
          rollbackIncomplete = true;
        }
      }
      if (e is GeodataUpdateException) rethrow;
      throw GeodataUpdateException(tr('替换 GeoData 失败，已恢复旧文件：{0}', [e]));
    } finally {
      if (!rollbackIncomplete) {
        for (final item in staged) {
          if (await item.backup.exists()) {
            try {
              await item.backup.delete();
            } catch (_) {}
          }
        }
      }
    }

    return await geodataStatus(home);
  } finally {
    client.close(force: true);
    for (final item in staged) {
      if (await item.part.exists()) {
        try {
          await item.part.delete();
        } catch (_) {}
      }
    }
  }
}

Uri _ensureTrailingSlash(Uri u) =>
    u.path.endsWith('/') ? u : u.replace(path: '${u.path}/');

/// Distinguishes upstream 404 (no checksum published) from network / timeout /
/// 5xx / malformed checksum errors, which ALWAYS abort the update.
Future<String?> _fetchSha256(
  HttpClient client,
  Uri uri,
  String displayName, {
  required bool requireChecksum,
}) async {
  final HttpClientResponse resp;
  try {
    final req = await client.getUrl(uri);
    resp = await req.close().timeout(const Duration(seconds: 20));
  } catch (e) {
    throw GeodataUpdateException(tr('获取 {0} 校验摘要失败：{1}', [displayName, e]));
  }
  if (resp.statusCode == 404) {
    await resp.drain<void>();
    if (requireChecksum) {
      throw GeodataUpdateException(tr('上游未提供 {0} 的 SHA-256 校验文件，已取消更新', [displayName]));
    }
    return null;
  }
  if (resp.statusCode != 200) {
    await resp.drain<void>();
    throw GeodataUpdateException(
      tr('获取 {0} 校验摘要失败（HTTP {1}）', [displayName, resp.statusCode]),
    );
  }
  final text = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
  final parsed = parseSha256Sum(text);
  if (parsed == null) {
    throw GeodataUpdateException(tr('{0} 校验摘要格式无效，已保留原文件', [displayName]));
  }
  return parsed;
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

Future<void> _replaceFile(
  File src,
  File target, {
  bool keepSourceOnFailure = false,
}) async {
  try {
    await src.rename(target.path);
  } catch (_) {
    // Windows can reject rename over an existing file; write via copy only
    // while a `.bak` backup is held by the caller.
    await src.copy(target.path);
    if (!keepSourceOnFailure) {
      try {
        await src.delete();
      } catch (_) {}
    } else {
      await src.delete();
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? digest;
  @override
  void add(Digest data) => digest = data;
  @override
  void close() {}
}
