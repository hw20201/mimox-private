import 'dart:convert';
import 'dart:io';

import '../l10n/l10n.dart';
import 'share_link.dart';

/// True when [text] looks like a standard WireGuard / AmneziaWG INI `.conf`
/// containing `[Interface]` and `[Peer]` sections (also used in official
/// WireGuard QR codes).
bool looksLikeWireGuardConf(String text) {
  final hasInterface =
      RegExp(r'^\s*\[interface\]\s*$', caseSensitive: false, multiLine: true)
          .hasMatch(text);
  final hasPeer =
      RegExp(r'^\s*\[peer\]\s*$', caseSensitive: false, multiLine: true)
          .hasMatch(text);
  return hasInterface && hasPeer;
}

/// Parses a WireGuard / AmneziaWG `.conf` INI document into a mihomo
/// `type: wireguard` proxy map.
ProxyMap parseWireGuardConf(String text, {String? fallbackName}) {
  final iface = <String, String>{};
  final peer = <String, String>{};
  var section = '';

  for (final rawLine in const LineSplitter().convert(text)) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#') || trimmed.startsWith(';')) {
      continue;
    }
    final secMatch = RegExp(r'^\[([^\]]+)\]$').firstMatch(trimmed);
    if (secMatch != null) {
      section = secMatch.group(1)!.trim().toLowerCase();
      continue;
    }
    final eq = trimmed.indexOf('=');
    if (eq <= 0) continue;
    final key = trimmed.substring(0, eq).trim().toLowerCase();
    // Strip trailing inline comments starting with `#` or `;` preceded by space.
    var val = trimmed.substring(eq + 1).trim();
    final comment = RegExp(r'\s+[#;]').firstMatch(val);
    if (comment != null) val = val.substring(0, comment.start).trim();
    if (val.isEmpty) continue;
    if (section == 'interface') {
      iface[key] = val;
    } else if (section == 'peer' && !peer.containsKey(key)) {
      peer[key] = val;
    }
  }

  final privKey = iface['privatekey'] ?? '';
  final pubKey = peer['publickey'] ?? '';
  final endpoint = peer['endpoint'] ?? '';
  if (privKey.isEmpty) {
    throw FormatException(tr('WireGuard 配置缺少 PrivateKey'));
  }
  if (pubKey.isEmpty) {
    throw FormatException(tr('WireGuard 配置缺少 PublicKey'));
  }
  if (endpoint.isEmpty) {
    throw FormatException(tr('WireGuard 配置缺少 Endpoint'));
  }
  final (server, port) = _splitHostPort(endpoint);

  String? ipv4;
  String? ipv6;
  for (final rawAddr in (iface['address'] ?? '').split(',')) {
    final addr = rawAddr.trim().split('/').first.trim();
    if (addr.isEmpty) continue;
    final parsed = InternetAddress.tryParse(addr);
    if (parsed != null) {
      if (parsed.type == InternetAddressType.IPv4) {
        ipv4 ??= parsed.address;
      } else {
        ipv6 ??= parsed.address;
      }
    } else if (addr.contains(':')) {
      ipv6 ??= addr;
    } else {
      ipv4 ??= addr;
    }
  }

  final dns = [
    for (final d in (iface['dns'] ?? '').split(','))
      if (d.trim().isNotEmpty) d.trim(),
  ];
  final allowedIps = [
    for (final a in (peer['allowedips'] ?? '').split(','))
      if (a.trim().isNotEmpty) a.trim(),
  ];
  final mtu = int.tryParse(iface['mtu'] ?? '');
  final keepalive = int.tryParse(peer['persistentkeepalive'] ?? '');
  final reserved = _parseReserved(peer['reserved'] ?? iface['reserved']);

  // AmneziaWG obfuscation parameters (natively supported by mihomo v1.19+).
  final awg = <String, Object?>{};
  for (final k in const ['jc', 'jmin', 'jmax', 's1', 's2', 'h1', 'h2', 'h3', 'h4']) {
    final v = int.tryParse(iface[k] ?? '');
    if (v != null) awg[k] = v;
  }

  final name = (fallbackName != null && fallbackName.trim().isNotEmpty)
      ? fallbackName.trim()
      : 'WireGuard ($server)';

  return <String, Object?>{
    'name': name,
    'type': 'wireguard',
    'server': server,
    'port': port,
    'private-key': privKey,
    'public-key': pubKey,
    'ip': ?ipv4,
    'ipv6': ?ipv6,
    if ((peer['presharedkey'] ?? '').isNotEmpty)
      'pre-shared-key': peer['presharedkey'],
    if (allowedIps.isNotEmpty) 'allowed-ips': allowedIps,
    'reserved': ?reserved,
    if (mtu != null && mtu > 0) 'mtu': mtu,
    if (keepalive != null && keepalive > 0) 'persistent-keepalive': keepalive,
    if (dns.isNotEmpty) ...{
      'dns': dns,
      'remote-dns-resolve': true,
    },
    if (awg.isNotEmpty) 'amnezia-wg-option': awg,
    'udp': true,
  };
}

(String, int) _splitHostPort(String endpoint) {
  final s = endpoint.trim();
  String host;
  String portStr;
  if (s.startsWith('[')) {
    final close = s.indexOf(']');
    if (close < 0 || close + 2 > s.length || s[close + 1] != ':') {
      throw FormatException(tr('WireGuard Endpoint 格式无效：{0}', [endpoint]));
    }
    host = s.substring(1, close).trim();
    portStr = s.substring(close + 2).trim();
  } else {
    final colon = s.lastIndexOf(':');
    if (colon <= 0) {
      throw FormatException(tr('WireGuard Endpoint 格式无效：{0}', [endpoint]));
    }
    host = s.substring(0, colon).trim();
    portStr = s.substring(colon + 1).trim();
  }
  final port = int.tryParse(portStr);
  if (host.isEmpty || port == null || port <= 0 || port > 65535) {
    throw FormatException(tr('WireGuard Endpoint 格式无效：{0}', [endpoint]));
  }
  return (host, port);
}

List<int>? _parseReserved(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final s = raw.trim();
  if (s.contains(',')) {
    final nums = [
      for (final p in s.split(','))
        if (p.trim().isNotEmpty) int.tryParse(p.trim()),
    ];
    if (nums.length == 3 && nums.every((n) => n != null && n >= 0 && n <= 255)) {
      return nums.cast<int>();
    }
    return null;
  }
  try {
    final bytes = base64Decode(s);
    if (bytes.length == 3) return bytes.toList();
  } catch (_) {}
  return null;
}
