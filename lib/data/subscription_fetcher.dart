import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../domain/import_analyzer.dart';
import '../domain/subscription_headers.dart';
import '../l10n/l10n.dart';

class FetchResult {
  const FetchResult({required this.body, this.info, this.intervalHours, this.fileName, this.webPageUrl});
  final String body;
  final SubscriptionInfo? info;
  final int? intervalHours;
  final String? fileName;
  final String? webPageUrl;
}

class FetchException implements Exception {
  FetchException(this.message);

  /// Already redacted (SPEC §4.1 ④).
  final String message;
  @override
  String toString() => message;
}

/// Preset User-Agents (SPEC F-PRO-3). "clash.meta" makes most providers
/// return Clash YAML; "v2rayN" makes them return base64 links.
const uaClashMeta = 'clash.meta';
const uaV2rayN = 'v2rayN/7.0';

/// Downloads a subscription (SPEC §5.1).
/// [viaProxy] is "host:port" of the local mixed port when updating through
/// the proxy (F-PRO-4); null means direct.
Future<FetchResult> fetchSubscription(
  Uri url, {
  String userAgent = uaClashMeta,
  String? viaProxy,
  Duration timeout = const Duration(seconds: 30),
}) async {
  if (url.scheme != 'http' && url.scheme != 'https') {
    throw FetchException(tr('只支持 http / https 订阅地址'));
  }
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = userAgent
    ..autoUncompress = true;
  client.findProxy = (_) => viaProxy == null ? 'DIRECT' : 'PROXY $viaProxy';
  try {
    final req = await client.getUrl(url).timeout(timeout);
    req.followRedirects = true;
    req.maxRedirects = 5;
    req.headers.set(HttpHeaders.acceptHeader, '*/*');
    final resp = await req.close().timeout(timeout);
    final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b)).timeout(timeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw FetchException(tr('订阅服务器返回 HTTP {0}', [resp.statusCode]));
    }
    final body = utf8.decode(bytes, allowMalformed: true);
    if (body.trim().isEmpty) throw FetchException(tr('订阅内容为空'));
    return FetchResult(
      body: body,
      info: parseUserInfo(resp.headers.value('subscription-userinfo')),
      intervalHours: parseUpdateIntervalHours(resp.headers.value('profile-update-interval')),
      fileName: parseProfileTitle(resp.headers.value('profile-title')) ?? parseFileName(resp.headers.value('content-disposition')),
      webPageUrl: resp.headers.value('profile-web-page-url'),
    );
  } on FetchException {
    rethrow;
  } on TimeoutException {
    throw FetchException(tr('连接订阅服务器超时'));
  } on SocketException catch (e) {
    throw FetchException(tr('无法连接订阅服务器：{0}', [redact(e.message)]));
  } on HandshakeException {
    throw FetchException(tr('订阅服务器 TLS 握手失败'));
  } on HttpException catch (e) {
    throw FetchException(tr('下载订阅失败：{0}', [redact(e.message)]));
  } finally {
    client.close(force: true);
  }
}
