import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../domain/ip_family.dart';
import 'demo.dart';

/// Resolved real IPv4 / IPv6 addresses for a proxy node's server hostname.
class HostInfo {
  const HostInfo({
    required this.v4,
    required this.v6,
    required this.fetchedAt,
    this.failed = false,
  });

  final List<String> v4;
  final List<String> v6;
  final DateTime fetchedAt;
  final bool failed;

  IpFamily get family {
    if (v4.isNotEmpty && v6.isNotEmpty) return IpFamily.dual;
    if (v4.isNotEmpty) return IpFamily.v4;
    if (v6.isNotEmpty) return IpFamily.v6;
    return IpFamily.domain;
  }

  /// First valid real IP (prefers IPv4, falls back to IPv6) for local GeoIP lookup.
  String? get primaryIp => v4.isNotEmpty ? v4.first : (v6.isNotEmpty ? v6.first : null);
}

typedef HostLookupFn = Future<({List<String> v4, List<String> v6})?> Function(String host);

/// Lightweight, lazy, encrypted-DoH resolver for domain-based proxy nodes.
///
/// Queries AliDNS HTTPS JSON directly by IP literal (`223.5.5.5` / `223.6.6.6`,
/// matching mihomo's `proxy-server-nameserver`) so:
/// 1. Plaintext ISP UDP/53 queries are never emitted.
/// 2. Fake-IP (`198.18.0.0/15`, `fc00::/7`) never pollutes IPv4/IPv6 badges
///    or local GeoIP lookups even while the VPN is connected.
/// 3. Lookups are deduplicated, rate-limited (max 4 concurrent), and triggered
///    lazily only for rendered/active domain nodes.
class HostResolver extends ChangeNotifier {
  HostResolver._();

  static final HostResolver instance = HostResolver._();

  static const _ttl = Duration(minutes: 10);
  static const _failTtl = Duration(seconds: 60);
  static const _maxConcurrent = 4;
  static const _dohServers = ['223.5.5.5', '223.6.6.6'];

  final _cache = <String, HostInfo>{};
  final _inFlight = <String>{};
  final _queue = Queue<String>();
  int _active = 0;

  @visibleForTesting
  HostLookupFn? lookupOverride;

  @visibleForTesting
  void resetForTest() {
    _cache.clear();
    _inFlight.clear();
    _queue.clear();
    _active = 0;
    lookupOverride = null;
  }

  /// Returns whether [raw] is a public resolvable domain name (not an IP literal
  /// and not a local/single-label host).
  static String? normalizeDomain(String? raw) {
    if (raw == null) return null;
    var h = raw.trim().toLowerCase();
    if (h.isEmpty) return null;
    if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
    if (h.endsWith('.')) h = h.substring(0, h.length - 1);
    if (h.isEmpty || !h.contains('.')) return null;
    if (InternetAddress.tryParse(h) != null) return null;
    if (h == 'localhost' || h.endsWith('.local') || h.endsWith('.lan') || h.endsWith('.localdomain')) {
      return null;
    }
    if (!RegExp(r'^[a-z0-9.-]+$').hasMatch(h)) return null;
    return h;
  }

  /// True for real routable IPv4/IPv6 addresses (rejects Fake-IP, loopback,
  /// unspecified, and link-local addresses).
  static bool isUsableRealIp(InternetAddress addr) {
    final b = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4) {
      if (b.length != 4) return false;
      final b0 = b[0], b1 = b[1];
      if (b0 == 0 || b0 == 127) return false;
      // RFC 2544 / mihomo fake-ip range 198.18.0.0/15
      if (b0 == 198 && (b1 == 18 || b1 == 19)) return false;
      // Link-local 169.254.0.0/16
      if (b0 == 169 && b1 == 254) return false;
      return true;
    }
    if (addr.type == InternetAddressType.IPv6) {
      if (b.length != 16) return false;
      // :: and ::1
      final allZeroPrefix = b.take(15).every((x) => x == 0);
      if (allZeroPrefix && (b[15] == 0 || b[15] == 1)) return false;
      // ULA / fake-ip fc00::/7
      if ((b[0] & 0xfe) == 0xfc) return false;
      // Link-local fe80::/10
      if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return false;
      return true;
    }
    return false;
  }

  /// Synchronous cache read without triggering any network request.
  HostInfo? peek(String? rawHost) {
    final host = normalizeDomain(rawHost);
    if (host == null) return null;
    final hit = _cache[host];
    if (hit == null) return null;
    final age = DateTime.now().difference(hit.fetchedAt);
    final maxAge = hit.failed ? _failTtl : _ttl;
    return age <= maxAge ? hit : null;
  }

  /// Returns cached [HostInfo] if fresh, otherwise schedules an encrypted DoH
  /// lookup in the background and notifies listeners once ready.
  HostInfo? resolve(String? rawHost) {
    final host = normalizeDomain(rawHost);
    if (host == null) return null;
    final cached = peek(host);
    if (cached != null) return cached;
    if (demoMode && lookupOverride == null) return null;
    if (_inFlight.add(host)) {
      _queue.addLast(host);
      _pump();
    }
    return _cache[host];
  }

  void _pump() {
    while (_active < _maxConcurrent && _queue.isNotEmpty) {
      final host = _queue.removeFirst();
      _active++;
      unawaited(_run(host));
    }
  }

  Future<void> _run(String host) async {
    try {
      final res = lookupOverride != null ? await lookupOverride!(host) : await _dohLookup(host);
      final v4 = <String>[];
      final v6 = <String>[];
      if (res != null) {
        for (final s in res.v4) {
          final ip = InternetAddress.tryParse(s);
          if (ip != null && ip.type == InternetAddressType.IPv4 && isUsableRealIp(ip) && !v4.contains(ip.address)) {
            v4.add(ip.address);
          }
        }
        for (final s in res.v6) {
          final ip = InternetAddress.tryParse(s);
          if (ip != null && ip.type == InternetAddressType.IPv6 && isUsableRealIp(ip) && !v6.contains(ip.address)) {
            v6.add(ip.address);
          }
        }
      }
      final info = HostInfo(
        v4: v4,
        v6: v6,
        fetchedAt: DateTime.now(),
        failed: res == null,
      );
      final prev = _cache[host];
      _cache[host] = info;
      final changed = prev == null || prev.family != info.family || prev.primaryIp != info.primaryIp;
      if (changed && (v4.isNotEmpty || v6.isNotEmpty)) {
        notifyListeners();
      }
    } catch (_) {
      _cache[host] = HostInfo(v4: const [], v6: const [], fetchedAt: DateTime.now(), failed: true);
    } finally {
      _inFlight.remove(host);
      _active--;
      _pump();
    }
  }

  static Future<({List<String> v4, List<String> v6})?> _dohLookup(String host) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      for (final server in _dohServers) {
        try {
          final results = await Future.wait([
            _queryJson(client, server, host, 'A', 1),
            _queryJson(client, server, host, 'AAAA', 28),
          ]).timeout(const Duration(seconds: 4));
          final v4 = results[0];
          final v6 = results[1];
          if (v4 != null || v6 != null) {
            return (v4: v4 ?? const [], v6: v6 ?? const []);
          }
        } catch (_) {
          // Try next DoH IP literal.
        }
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<String>?> _queryJson(
    HttpClient client,
    String server,
    String host,
    String typeName,
    int typeCode,
  ) async {
    try {
      final uri = Uri.https(server, '/resolve', {'name': host, 'type': typeName});
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
      final resp = await req.close().timeout(const Duration(seconds: 3));
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
      final map = jsonDecode(body);
      if (map is! Map) return null;
      final status = map['Status'];
      if (status != null && status != 0 && status != 3) return null;
      final ans = map['Answer'];
      if (ans is! List) return const [];
      return [
        for (final a in ans)
          if (a is Map && a['type'] == typeCode && a['data'] is String) a['data'] as String,
      ];
    } catch (_) {
      return null;
    }
  }
}
