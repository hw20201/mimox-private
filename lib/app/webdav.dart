import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../l10n/l10n.dart';
import 'version.dart';

const defaultWebDavPath = 'MimoX/backup.mimoxbak';

class WebDavConfig {
  const WebDavConfig({
    required this.url,
    this.username = '',
    this.password = '',
    this.path = defaultWebDavPath,
    this.allowInsecureHttp = false,
  });

  final String url;
  final String username;
  final String password;
  final String path;

  /// Explicit opt-in for non-loopback `http://` servers (e.g. LAN NAS / Alist).
  final bool allowInsecureHttp;

  bool get isConfigured => url.trim().isNotEmpty;

  String get effectivePath {
    final trimmed = path.trim();
    return trimmed.isEmpty ? defaultWebDavPath : trimmed;
  }
}

class WebDavException implements Exception {
  WebDavException(this.message);
  final String message;
  @override
  String toString() => message;
}

bool _isLoopbackHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || h == '::1') return true;
  final ip = InternetAddress.tryParse(h);
  return ip != null && ip.isLoopback;
}

/// Validates and normalizes the WebDAV base URL with a trailing slash.
/// Remote connections require HTTPS by default to protect Basic Auth credentials.
Uri resolveWebDavBase(String baseUrl, {bool allowInsecureHttp = false}) {
  final raw = baseUrl.trim();
  if (raw.isEmpty) throw WebDavException(tr('请先填写 WebDAV 服务器地址'));
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw WebDavException(tr('WebDAV 地址格式无效（需以 https:// 开头）'));
  }
  if (uri.scheme == 'http' &&
      !_isLoopbackHost(uri.host) &&
      !allowInsecureHttp) {
    throw WebDavException(
      tr('远端 WebDAV 默认要求 HTTPS，以防账号密码明文传输；内网服务可手动开启「允许不安全的 HTTP」'),
    );
  }
  final normPath = uri.path.isEmpty
      ? '/'
      : (uri.path.endsWith('/') ? uri.path : '${uri.path}/');
  return uri.replace(path: normPath, query: null, fragment: null);
}

/// Splits and validates a relative WebDAV remote path.
List<String> normalizeRemoteSegments(String remotePath) {
  final raw = remotePath.trim().replaceAll('\\', '/');
  final effective = raw.isEmpty ? defaultWebDavPath : raw;
  final segments = [
    for (final s in effective.split('/'))
      if (s.isNotEmpty) s,
  ];
  if (segments.isEmpty) return const ['MimoX', 'backup.mimoxbak'];
  if (segments.any((s) => s == '.' || s == '..')) {
    throw WebDavException(tr('远程路径不能包含 . 或 ..'));
  }
  return segments;
}

Uri _appendSegments(Uri base, List<String> segments, {bool trailingSlash = false}) {
  final baseSegs = [
    for (final s in base.pathSegments)
      if (s.isNotEmpty) s,
  ];
  final all = [...baseSegs, ...segments];
  final joined = '/${all.map(Uri.encodeComponent).join('/')}${trailingSlash ? '/' : ''}';
  return base.replace(path: joined);
}

/// Full target URI for uploading/downloading the backup file.
Uri resolveWebDavFileUri(WebDavConfig cfg) {
  final base = resolveWebDavBase(
    cfg.url,
    allowInsecureHttp: cfg.allowInsecureHttp,
  );
  final segments = normalizeRemoteSegments(cfg.effectivePath);
  return _appendSegments(base, segments);
}

/// Parent directory URIs that should exist before `PUT` (each with trailing `/`).
List<Uri> resolveWebDavParentDirs(WebDavConfig cfg) {
  final base = resolveWebDavBase(
    cfg.url,
    allowInsecureHttp: cfg.allowInsecureHttp,
  );
  final segments = normalizeRemoteSegments(cfg.effectivePath);
  if (segments.length <= 1) return const [];
  return [
    for (var i = 1; i < segments.length; i++)
      _appendSegments(base, segments.sublist(0, i), trailingSlash: true),
  ];
}

/// Pure `dart:io` WebDAV client (Basic Auth, `PROPFIND`/`OPTIONS`, `MKCOL`,
/// `PUT`, `GET`) compatible with Jianguoyun, Nextcloud, Alist, Synology, etc.
class WebDavClient {
  static HttpClient _client(int? proxyPort) {
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..userAgent = 'MimoX/$appVersion (webdav)';
    if (proxyPort != null) {
      c.findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort; DIRECT';
    }
    return c;
  }

  static void _applyAuth(HttpClientRequest req, WebDavConfig cfg) {
    if (cfg.username.isEmpty && cfg.password.isEmpty) return;
    final token = base64Encode(utf8.encode('${cfg.username}:${cfg.password}'));
    req.headers.set(HttpHeaders.authorizationHeader, 'Basic $token');
  }

  static Never _throwForStatus(int code) {
    if (code == 401 || code == 403) {
      throw WebDavException(tr('认证失败（HTTP {0}），请检查用户名和应用密码', [code]));
    }
    throw WebDavException(tr('WebDAV 服务器返回 HTTP {0}', [code]));
  }

  /// Verifies server reachability and credentials.
  static Future<void> testConnection(WebDavConfig cfg, {int? proxyPort}) async {
    final base = resolveWebDavBase(
      cfg.url,
      allowInsecureHttp: cfg.allowInsecureHttp,
    );
    normalizeRemoteSegments(cfg.effectivePath);
    final client = _client(proxyPort);
    try {
      final req = await client.openUrl('PROPFIND', base);
      _applyAuth(req, cfg);
      req.headers.set('Depth', '0');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      await resp.drain<void>();
      if (resp.statusCode == 200 ||
          resp.statusCode == 204 ||
          resp.statusCode == 207) {
        return;
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        _throwForStatus(resp.statusCode);
      }
      if (resp.statusCode == 405) {
        final optReq = await client.openUrl('OPTIONS', base);
        _applyAuth(optReq, cfg);
        final optResp = await optReq.close().timeout(const Duration(seconds: 20));
        await optResp.drain<void>();
        if (optResp.statusCode == 200 ||
            optResp.statusCode == 204 ||
            optResp.statusCode == 207) {
          return;
        }
        _throwForStatus(optResp.statusCode);
      }
      _throwForStatus(resp.statusCode);
    } on WebDavException {
      rethrow;
    } catch (e) {
      throw WebDavException(tr('无法连接 WebDAV：{0}', [e]));
    } finally {
      client.close(force: true);
    }
  }

  /// Ensures parent folders via `MKCOL` and uploads [bytes] via `PUT`.
  static Future<void> upload(
    WebDavConfig cfg,
    List<int> bytes, {
    int? proxyPort,
  }) async {
    if (bytes.isEmpty) throw WebDavException(tr('备份文件为空，无法上传'));
    final target = resolveWebDavFileUri(cfg);
    final parents = resolveWebDavParentDirs(cfg);
    final client = _client(proxyPort);
    try {
      for (final dir in parents) {
        final mk = await client.openUrl('MKCOL', dir);
        _applyAuth(mk, cfg);
        final mkResp = await mk.close().timeout(const Duration(seconds: 20));
        await mkResp.drain<void>();
        if (mkResp.statusCode == 401 || mkResp.statusCode == 403) {
          _throwForStatus(mkResp.statusCode);
        }
        // 201 Created, 200/204 OK, 405 Method Not Allowed (already exists),
        // 301/302/409 (already exists on some WebDAV servers).
        const okCodes = {200, 201, 204, 301, 302, 405, 409};
        if (!okCodes.contains(mkResp.statusCode)) {
          _throwForStatus(mkResp.statusCode);
        }
      }

      final put = await client.openUrl('PUT', target);
      _applyAuth(put, cfg);
      put.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      put.contentLength = bytes.length;
      put.add(bytes);
      final resp = await put.close().timeout(const Duration(seconds: 60));
      await resp.drain<void>();
      if (resp.statusCode == 200 ||
          resp.statusCode == 201 ||
          resp.statusCode == 204) {
        return;
      }
      _throwForStatus(resp.statusCode);
    } on WebDavException {
      rethrow;
    } catch (e) {
      throw WebDavException(tr('上传失败：{0}', [e]));
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads the remote backup bytes via `GET`.
  static Future<Uint8List> download(WebDavConfig cfg, {int? proxyPort}) async {
    final target = resolveWebDavFileUri(cfg);
    final client = _client(proxyPort);
    try {
      final req = await client.getUrl(target);
      _applyAuth(req, cfg);
      final resp = await req.close().timeout(const Duration(seconds: 30));
      if (resp.statusCode == 404) {
        await resp.drain<void>();
        throw WebDavException(tr('云端还没有备份文件（{0}）', [cfg.effectivePath]));
      }
      if (resp.statusCode != 200) {
        await resp.drain<void>();
        _throwForStatus(resp.statusCode);
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
        builder.add(chunk);
      }
      final data = builder.takeBytes();
      if (data.isEmpty) throw WebDavException(tr('云端备份文件为空'));
      return data;
    } on WebDavException {
      rethrow;
    } catch (e) {
      throw WebDavException(tr('下载失败：{0}', [e]));
    } finally {
      client.close(force: true);
    }
  }
}
