import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// How the UI reaches mihomo's external controller (SPEC §3.9 ⑥, §6).
sealed class ControllerEndpoint {
  const ControllerEndpoint();
}

/// Android: a unix socket in the app-private dir. mihomo ignores the secret
/// here; the directory permissions are what protect it.
class UnixEndpoint extends ControllerEndpoint {
  const UnixEndpoint(this.path);
  final String path;
}

/// Desktop: loopback TCP, protected by the secret.
class TcpEndpoint extends ControllerEndpoint {
  const TcpEndpoint(this.host, this.port, this.secret);
  final String host;
  final int port;
  final String secret;
}

class Traffic {
  const Traffic(this.up, this.down);
  final int up;
  final int down;
}

class ProxyGroup {
  const ProxyGroup(this.name, this.type, this.now, this.members, {this.fixed});
  final String name;
  final String type;
  final String? now;
  final List<String> members;

  /// url-test / fallback: the member the user pinned (F-PRX-4), else null.
  final String? fixed;

  bool get isSelect => type == 'Selector';
  bool get isAuto => type == 'URLTest' || type == 'Fallback';
}

/// One live connection (GET /connections), for the connections page.
class Connection {
  Connection(Map<String, dynamic> j)
    : id = j['id'] as String,
      upload = (j['upload'] as num?)?.toInt() ?? 0,
      download = (j['download'] as num?)?.toInt() ?? 0,
      start = DateTime.tryParse(j['start'] as String? ?? ''),
      chains = [for (final c in (j['chains'] as List? ?? const [])) '$c'],
      rule = j['rule'] as String? ?? '',
      rulePayload = j['rulePayload'] as String? ?? '',
      network = (j['metadata'] as Map?)?['network'] as String? ?? '',
      host = _host(j['metadata'] as Map? ?? const {}),
      process = ((j['metadata'] as Map?)?['process'] as String?) ?? '';
  final String id;
  final int upload;
  final int download;
  final DateTime? start;

  /// Outbound chain, last hop first in mihomo's order: [node, group, ...].
  final List<String> chains;
  final String rule;
  final String rulePayload;
  final String network;
  final String host;
  final String process;

  /// Host without the port (IPv6 literals keep their colons).
  String get hostOnly {
    final i = host.lastIndexOf(':');
    return i < 0 ? host : host.substring(0, i);
  }

  bool get isIpHost => InternetAddress.tryParse(hostOnly) != null;

  static String _host(Map m) {
    final h = (m['host'] as String?)?.isNotEmpty == true
        ? m['host']
        : (m['sniffHost'] as String?)?.isNotEmpty == true
        ? m['sniffHost']
        : m['destinationIP'];
    return '$h:${m['destinationPort']}';
  }
}

class LogLine {
  const LogLine(this.time, this.level, this.payload);
  final DateTime time;
  final String level;
  final String payload;
}

class RuntimeRule {
  const RuntimeRule(this.type, this.payload, this.proxy);
  final String type;
  final String payload;
  final String proxy;
}

class RuleProviderInfo {
  const RuleProviderInfo(
    this.name,
    this.behavior,
    this.vehicle,
    this.count,
    this.updatedAt,
  );
  final String name;
  final String behavior;
  final String vehicle;
  final int count;
  final DateTime? updatedAt;
}

class MihomoApiException implements Exception {
  MihomoApiException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => 'mihomo API $status: $message';
}

/// Minimal REST client for the parts M0 needs.
class MihomoApi {
  MihomoApi(this.endpoint, {this.requestTimeout = const Duration(seconds: 5)})
    : _client = _makeClient(endpoint);

  final ControllerEndpoint endpoint;

  /// Total budget for finite JSON requests, including opening and body reads.
  /// The traffic, memory and log streams do not use this deadline.
  final Duration requestTimeout;
  final HttpClient _client;

  static HttpClient _makeClient(ControllerEndpoint ep) {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    // Never send controller traffic through a system/env proxy.
    c.findProxy = (_) => 'DIRECT';
    if (ep is UnixEndpoint) {
      final addr = InternetAddress(ep.path, type: InternetAddressType.unix);
      c.connectionFactory = (uri, proxyHost, proxyPort) =>
          Socket.startConnect(addr, 0);
    }
    return c;
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final ep = endpoint;
    return switch (ep) {
      // Host is ignored by the unix connectionFactory.
      UnixEndpoint() => Uri(
        scheme: 'http',
        host: 'localhost',
        path: path,
        queryParameters: query,
      ),
      TcpEndpoint() => Uri(
        scheme: 'http',
        host: ep.host,
        port: ep.port,
        path: path,
        queryParameters: query,
      ),
    };
  }

  Future<HttpClientResponse> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    void Function(HttpClientRequest)? onRequest,
  }) async {
    final req = await _client.openUrl(method, _uri(path, query));
    onRequest?.call(req);
    final ep = endpoint;
    if (ep is TcpEndpoint) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${ep.secret}');
    }
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    return req.close();
  }

  Future<dynamic> _json(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    Duration? timeout,
  }) async {
    final budget = timeout ?? requestTimeout;
    final result = Completer<dynamic>();
    HttpClientRequest? request;
    StreamSubscription<String>? subscription;
    final timeoutError = TimeoutException(
      'Controller JSON request timed out',
      budget,
    );
    final timer = Timer(budget, () {
      if (result.isCompleted) return;
      result.completeError(timeoutError);
      request?.abort(timeoutError);
      final pending = subscription;
      // Cleanup failure must not replace the already reported timeout.
      if (pending != null) {
        unawaited(pending.cancel().catchError((Object _) {}));
      }
    });
    unawaited(() async {
      try {
        final resp = await _send(
          method,
          path,
          query: query,
          body: body,
          onRequest: (req) {
            request = req;
            // openUrl has no per-request cancellation handle until it returns.
            if (result.isCompleted) {
              req.abort(timeoutError);
              throw timeoutError;
            }
          },
        );
        if (result.isCompleted) {
          // A response racing the timeout must not leave an unread body alive.
          await resp.listen(null).cancel();
          return;
        }
        final text = StringBuffer();
        subscription = resp
            .transform(utf8.decoder)
            .listen(
              text.write,
              onError: (Object error, StackTrace stack) {
                if (!result.isCompleted) result.completeError(error, stack);
              },
              onDone: () {
                if (result.isCompleted) return;
                try {
                  final bodyText = text.toString();
                  if (resp.statusCode >= 400) {
                    throw MihomoApiException(resp.statusCode, bodyText);
                  }
                  result.complete(
                    bodyText.isEmpty ? null : jsonDecode(bodyText),
                  );
                } catch (error, stack) {
                  result.completeError(error, stack);
                }
              },
              cancelOnError: true,
            );
      } catch (error, stack) {
        if (!result.isCompleted) result.completeError(error, stack);
      }
    }());
    try {
      return await result.future;
    } finally {
      timer.cancel();
    }
  }

  Future<String> version() async {
    final j = await _json('GET', '/version') as Map<String, dynamic>;
    return j['version'] as String? ?? '?';
  }

  bool _closed = false;

  /// mihomo streams one JSON object per second on plain HTTP as well as WS.
  Stream<Traffic> traffic() async* {
    final HttpClientResponse resp;
    try {
      resp = await _send('GET', '/traffic');
    } catch (_) {
      if (_closed) return;
      rethrow;
    }
    if (resp.statusCode >= 400) {
      throw MihomoApiException(
        resp.statusCode,
        await resp.transform(utf8.decoder).join(),
      );
    }
    await for (final line
        in resp.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      final j = jsonDecode(line) as Map<String, dynamic>;
      yield Traffic((j['up'] as num).toInt(), (j['down'] as num).toInt());
    }
  }

  /// The core's memory in use, in bytes, once a second (GET /memory).
  Stream<int> memory() async* {
    final HttpClientResponse resp;
    try {
      resp = await _send('GET', '/memory');
    } catch (_) {
      if (_closed) return;
      rethrow;
    }
    if (resp.statusCode >= 400) {
      throw MihomoApiException(
        resp.statusCode,
        await resp.transform(utf8.decoder).join(),
      );
    }
    await for (final line
        in resp.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      final j = jsonDecode(line) as Map<String, dynamic>;
      yield (j['inuse'] as num?)?.toInt() ?? 0;
    }
  }

  /// Log stream (F-MON-3). [level]: debug / info / warning / error.
  Stream<LogLine> logs({String level = 'info'}) async* {
    final HttpClientResponse resp;
    try {
      resp = await _send('GET', '/logs', query: {'level': level});
    } catch (_) {
      if (_closed) return;
      rethrow;
    }
    if (resp.statusCode >= 400) {
      throw MihomoApiException(
        resp.statusCode,
        await resp.transform(utf8.decoder).join(),
      );
    }
    await for (final line
        in resp.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      final j = jsonDecode(line) as Map<String, dynamic>;
      yield LogLine(DateTime.now(), '${j['type']}', '${j['payload']}');
    }
  }

  /// Rules as the running core sees them (F-RUL-1).
  Future<List<RuntimeRule>> rules() async {
    final j = await _json('GET', '/rules') as Map<String, dynamic>;
    return [
      for (final r in (j['rules'] as List? ?? const []))
        RuntimeRule('${r['type']}', '${r['payload']}', '${r['proxy']}'),
    ];
  }

  /// Rule providers (F-RUL-6).
  Future<List<RuleProviderInfo>> ruleProviders() async {
    final j = await _json('GET', '/providers/rules') as Map<String, dynamic>;
    final m = (j['providers'] as Map<String, dynamic>? ?? const {});
    return [
      for (final e in m.entries)
        RuleProviderInfo(
          e.key,
          '${e.value['behavior']}',
          '${e.value['vehicleType']}',
          (e.value['ruleCount'] as num?)?.toInt() ?? 0,
          DateTime.tryParse('${e.value['updatedAt']}'),
        ),
    ];
  }

  Future<void> updateRuleProvider(String name) =>
      _json('PUT', '/providers/rules/${Uri.encodeComponent(name)}');

  Future<List<ProxyGroup>> groups() async => (await proxies()).$1;

  /// Groups (in config order, GLOBAL dropped) and the last measured delay of
  /// every proxy (0 / missing = never tested or failed).
  Future<(List<ProxyGroup>, Map<String, int>)> proxies() async {
    final j = await _json('GET', '/proxies') as Map<String, dynamic>;
    final proxies = (j['proxies'] as Map<String, dynamic>);
    final out = <String, ProxyGroup>{};
    final delays = <String, int>{};
    for (final e in proxies.entries) {
      final p = e.value as Map<String, dynamic>;
      final h = p['history'];
      if (h is List && h.isNotEmpty) {
        final d = ((h.last as Map)['delay'] as num?)?.toInt() ?? 0;
        if (d > 0) delays[e.key] = d;
      }
      final all = p['all'];
      if (all is! List || e.key == 'GLOBAL') continue;
      final fixed = p['fixed'] as String?;
      out[e.key] = ProxyGroup(
        e.key,
        p['type'] as String? ?? '',
        p['now'] as String?,
        all.cast<String>(),
        fixed: fixed == null || fixed.isEmpty ? null : fixed,
      );
    }
    // mihomo keeps GLOBAL.all in config order; use it to order the groups.
    final order =
        ((proxies['GLOBAL'] as Map?)?['all'] as List?)?.cast<String>() ??
        const [];
    final sorted = [
      for (final n in order)
        if (out.containsKey(n)) out.remove(n)!,
      ...out.values,
    ];
    return (sorted, delays);
  }

  Future<void> select(String group, String member) => _json(
    'PUT',
    '/proxies/${Uri.encodeComponent(group)}',
    body: {'name': member},
  );

  /// F-PRX-4 "恢复自动" for a pinned url-test / fallback group.
  Future<void> unfix(String group) =>
      _json('DELETE', '/proxies/${Uri.encodeComponent(group)}');

  /// Tests every member of a group at once; name → delay (failures omitted).
  Future<Map<String, int>> groupDelay(
    String group, {
    required String url,
    int timeoutMs = 5000,
  }) async {
    try {
      final j = await _json(
        'GET',
        '/group/${Uri.encodeComponent(group)}/delay',
        query: {'url': url, 'timeout': '$timeoutMs'},
        timeout: Duration(milliseconds: timeoutMs) + requestTimeout,
      ) as Map<String, dynamic>;
      return {for (final e in j.entries) e.key: (e.value as num).toInt()};
    } on MihomoApiException {
      return const {};
    } on TimeoutException {
      return const {};
    }
  }

  Future<List<Connection>> connections() async {
    final j = await _json('GET', '/connections') as Map<String, dynamic>;
    return [
      for (final c in (j['connections'] as List? ?? const []))
        Connection(c as Map<String, dynamic>),
    ];
  }

  /// Totals since the core started, and the number of live connections.
  Future<NetStats> stats() async {
    final j = await _json('GET', '/connections') as Map<String, dynamic>;
    return NetStats(
      (j['uploadTotal'] as num?)?.toInt() ?? 0,
      (j['downloadTotal'] as num?)?.toInt() ?? 0,
      (j['connections'] as List?)?.length ?? 0,
    );
  }

  Future<void> closeConnection(String id) =>
      _json('DELETE', '/connections/$id');

  Future<void> closeAllConnections() => _json('DELETE', '/connections');

  /// Returns the delay in ms, or null on timeout/failure.
  Future<int?> delay(
    String proxy, {
    String url = 'https://www.gstatic.com/generate_204',
    int timeoutMs = 5000,
  }) async {
    try {
      final j = await _json(
        'GET',
        '/proxies/${Uri.encodeComponent(proxy)}/delay',
        query: {'url': url, 'timeout': '$timeoutMs'},
        timeout: Duration(milliseconds: timeoutMs) + requestTimeout,
      ) as Map<String, dynamic>;
      return (j['delay'] as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  void close() {
    _closed = true;
    _client.close(force: true);
  }
}

/// docs/M3.2.md R3: session traffic and live connection count.
class NetStats {
  const NetStats(this.upTotal, this.downTotal, this.connections);
  final int upTotal, downTotal, connections;
  static const zero = NetStats(0, 0, 0);
}
