import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'share_link.dart';
import 'util/b64.dart';
import 'util/link_url.dart';
import '../l10n/l10n.dart';

/// True when [spec] chains through another proxy via `dialer-proxy` (mihomo only).
bool hasDialerProxy(Map<String, Object?> spec) =>
    '${spec['dialer-proxy'] ?? ''}'.trim().isNotEmpty;

/// The Xray plugin (SPEC §6.4, §3.10): Xray outbounds for nodes, and the
/// plugin config the core runs.
///
/// An Xray outbound is stored as Xray's own JSON (`protocol`, `settings`,
/// `streamSettings`, ...), without `tag`. Share links get one next to the
/// mihomo map (both specs are tried, each sets its own capability); an Xray
/// JSON keeps its outbounds as they are.

typedef XrayOutbound = Map<String, Object?>;

/// Protocols the plugin is used for. Others (freedom, blackhole, dns, ...)
/// are not proxies.
const xrayProxyProtocols = {'vless', 'vmess', 'trojan', 'shadowsocks', 'socks', 'http', 'wireguard', 'hysteria'};

// ================================================================ share link → outbound

/// Builds an Xray outbound from a share link, or throws [FormatException]
/// when Xray cannot run it (unknown scheme or a field Xray removed).
XrayOutbound xrayOutboundFromLink(String link) {
  final s = link.trim();
  final i = s.indexOf('://');
  if (i <= 0) throw const FormatException('not a share link');
  final scheme = s.substring(0, i).toLowerCase();
  return switch (scheme) {
    'vless' => _vless(LinkUrl.parse(s)),
    'trojan' => _trojan(LinkUrl.parse(s)),
    'vmess' => _vmess(s.substring(i + 3)),
    'ss' => _ssFromMihomo(parseShareLink(s)),
    'hysteria2' || 'hy2' => xrayHysteria2FromMihomo(parseShareLink(s)),
    _ => throw FormatException(tr('Xray 插件不运行 {0}:// 节点', [scheme])),
  };
}

/// Hysteria2 for Xray 26 (`protocol: hysteria`, version 2). Port hopping,
/// bandwidth and the salamander obfs live in `finalmask` since Xray 26
/// (infra/conf/transport_internet.go: QuicParamsConfig, udpmaskLoader).
/// [hopInterval] is mihomo's `hop-interval` in seconds (Xray needs >= 5).
XrayOutbound xrayHysteria2FromMihomo(ProxyMap p, {String? hopInterval}) {
  if (p['skip-cert-verify'] == true && p['fingerprint'] == null) {
    throw FormatException(tr('Xray 已不支持跳过证书验证（allowInsecure）'));
  }
  final obfs = p['obfs']?.toString();
  if (obfs != null && obfs.isNotEmpty && obfs != 'salamander') {
    throw FormatException(tr('Xray 不支持混淆方式 {0}', [obfs]));
  }
  // transport/internet/finalmask/salamander: "PSK must be at least 4 bytes",
  // checked only when Xray dials, not by `xray run -test`.
  if ((obfs?.isNotEmpty ?? false) && utf8.encode('${p['obfs-password'] ?? ''}').length < 4) {
    throw FormatException(tr('Xray 要求混淆密码至少 4 个字节'));
  }
  for (final k in ['up', 'down']) {
    final bps = xrayBandwidthBytesPerSec(p[k]);
    if (bps != null && bps > 0 && bps < xrayMinBrutalBytesPerSec) {
      throw FormatException(tr('Xray 要求带宽至少 0.5 Mbps'));
    }
  }
  final interval = hopInterval ?? p['hop-interval']?.toString();
  final quic = <String, Object?>{
    if (p['ports'] != null)
      'udpHop': {
        'ports': p['ports'].toString(),
        if (interval != null && interval.isNotEmpty) 'interval': interval,
      },
    if (_bandwidth(p['up']) != null) 'brutalUp': _bandwidth(p['up']),
    if (_bandwidth(p['down']) != null) 'brutalDown': _bandwidth(p['down']),
  };
  final pin = p['fingerprint']?.toString();
  final alpn = p['alpn'];
  return {
    'protocol': 'hysteria',
    'settings': {'version': 2, 'address': p['server'], 'port': p['port']},
    'streamSettings': {
      'network': 'hysteria',
      'security': 'tls',
      'tlsSettings': {
        'serverName': (p['sni']?.toString().isNotEmpty ?? false) ? p['sni'] : p['server'],
        'alpn': alpn is List && alpn.isNotEmpty ? [for (final a in alpn) '$a'] : ['h3'],
        if (pin != null && pin.isNotEmpty) 'pinnedPeerCertSha256': pin.replaceAll(':', '').toLowerCase(),
        if (xrayEchConfigListFromParam(echParamFromOpts(p['ech-opts']), fallbackSni: (p['sni'] ?? p['server'])?.toString()) != null)
          'echConfigList': xrayEchConfigListFromParam(echParamFromOpts(p['ech-opts']), fallbackSni: (p['sni'] ?? p['server'])?.toString()),
      },
      'hysteriaSettings': {'version': 2, 'auth': p['password'] ?? ''},
      if ((obfs?.isNotEmpty ?? false) || quic.isNotEmpty)
        'finalmask': {
          if (obfs?.isNotEmpty ?? false)
            'udp': [
              {'type': 'salamander', 'settings': {'password': p['obfs-password'] ?? ''}},
            ],
          if (quic.isNotEmpty) 'quicParams': quic,
        },
    },
  };
}

/// mihomo bandwidth ("50", "50 Mbps", "1 Gbps") → Xray's ("50 mbps").
/// mihomo reads a bare number as Mbps; Xray would read it as bytes.
/// Xray's smallest Brutal bandwidth (infra/conf: "BrutalUp must be at least
/// 65536 bytes per second").
const xrayMinBrutalBytesPerSec = 65536;

/// The Hysteria2 bandwidth [v] as Xray reads it (bare numbers are Mbps, as in
/// mihomo; units are binary as in Xray's `Bandwidth.Bps`), or null when empty
/// or not a bandwidth.
int? xrayBandwidthBytesPerSec(Object? v) {
  final String? s;
  try {
    s = _bandwidth(v);
  } on FormatException {
    return null;
  }
  if (s == null) return null;
  final m = RegExp(r'^([\d.]+) ([kmgt])bps$').firstMatch(s)!;
  final mul = switch (m.group(2)) { 'k' => 1024, 'm' => 1024 * 1024, 'g' => 1024 * 1024 * 1024, _ => 1024 * 1024 * 1024 * 1024 };
  return (double.parse(m.group(1)!) * mul).floor() ~/ 8;
}

String? _bandwidth(Object? v) {
  final s = v?.toString().trim().toLowerCase() ?? '';
  if (s.isEmpty) return null;
  final m = RegExp(r'^(\d+(?:\.\d+)?)\s*([kmgt]?)(?:b|bps)?$').firstMatch(s);
  if (m == null) throw FormatException(tr('带宽格式不对：{0}', [v]));
  final unit = m.group(2)!.isEmpty ? 'm' : m.group(2)!;
  return '${m.group(1)} ${unit}bps';
}

/// Builds an Xray outbound for a node only known as a mihomo map (Clash
/// YAML), where that is lossless. Null when it is not.
XrayOutbound? xrayOutboundFromMihomo(ProxyMap p) {
  if (hasDialerProxy(p)) return null;
  if (p['type'] == 'wireguard') return xrayWireguardFromMihomo(p);
  if (p['type'] == 'hysteria2') {
    try {
      return xrayHysteria2FromMihomo(p);
    } on FormatException {
      return null;
    }
  }
  try {
    final link = exportShareLink(p);
    if (link.link == null || link.lostFields.isNotEmpty) return null;
    return xrayOutboundFromLink(link.link!);
  } on FormatException {
    return null;
  }
}

/// mihomo's single-peer WireGuard map as an Xray outbound, or null when it
/// uses something Xray lacks (AmneziaWG, several peers, dialer-proxy, ...).
/// Same mapping as the node builder (NodeDraft.toXray).
XrayOutbound? xrayWireguardFromMihomo(ProxyMap p) {
  const known = {
    'name', 'type', 'server', 'port', 'udp', 'private-key', 'public-key', 'pre-shared-key',
    'ip', 'ipv6', 'allowed-ips', 'reserved', 'mtu', 'persistent-keepalive',
  };
  if (p.keys.any((k) => !known.contains(k))) return null;
  final server = '${p['server'] ?? ''}'.trim();
  final port = p['port'] is int ? p['port'] as int : int.tryParse('${p['port']}');
  final sk = '${p['private-key'] ?? ''}'.trim();
  final pk = '${p['public-key'] ?? ''}'.trim();
  final ip = '${p['ip'] ?? ''}'.trim();
  final ipv6 = '${p['ipv6'] ?? ''}'.trim();
  if (server.isEmpty || port == null || sk.isEmpty || pk.isEmpty || (ip.isEmpty && ipv6.isEmpty)) return null;
  String cidr(String v, int bits) => v.contains('/') ? v : '$v/$bits';
  final allowed = p['allowed-ips'] is List
      ? [for (final a in p['allowed-ips'] as List) '$a']
      : const ['0.0.0.0/0', '::/0'];
  final reserved = p['reserved'];
  if (reserved != null && (reserved is! List || reserved.length != 3)) return null;
  final host = server.contains(':') && !server.startsWith('[') ? '[$server]' : server;
  return {
    'protocol': 'wireguard',
    'settings': {
      'secretKey': sk,
      'address': [if (ip.isNotEmpty) cidr(ip, 32), if (ipv6.isNotEmpty) cidr(ipv6, 128)],
      'peers': [
        {
          'publicKey': pk,
          'endpoint': '$host:$port',
          if ('${p['pre-shared-key'] ?? ''}'.trim().isNotEmpty) 'preSharedKey': '${p['pre-shared-key']}'.trim(),
          if (p['persistent-keepalive'] != null) 'keepAlive': p['persistent-keepalive'],
          'allowedIPs': allowed,
        },
      ],
      'reserved': ?reserved,
      if (p['mtu'] != null) 'mtu': p['mtu'],
      'noKernelTun': true,
    },
  };
}

int _port(LinkUrl u) {
  if (u.host.isEmpty) throw const FormatException('missing server');
  final p = u.port;
  if (p == null || p <= 0 || p > 65535) throw const FormatException('missing port');
  return p;
}

List<String>? _csv(String? v) {
  if (v == null || v.trim().isEmpty) return null;
  final l = [for (final e in v.split(',')) if (e.trim().isNotEmpty) e.trim()];
  return l.isEmpty ? null : l;
}

bool _truthy(String? v) => v != null && (v == '1' || v.toLowerCase() == 'true');

XrayOutbound _vless(LinkUrl u) {
  final port = _port(u);
  final q = u.query;
  if (u.user.isEmpty) throw const FormatException('missing uuid');
  final user = <String, Object?>{
    'id': u.user,
    'encryption': (q['encryption']?.isNotEmpty ?? false) ? q['encryption'] : 'none',
    if (q['flow']?.isNotEmpty ?? false) 'flow': q['flow'],
  };
  return {
    'protocol': 'vless',
    'settings': {
      'vnext': [
        {'address': u.host, 'port': port, 'users': [user]},
      ],
    },
    'streamSettings': _stream(q, defaultSecurity: 'none'),
  };
}

XrayOutbound _trojan(LinkUrl u) {
  final port = _port(u);
  if (u.userInfo.isEmpty) throw const FormatException('missing password');
  return {
    'protocol': 'trojan',
    'settings': {
      'servers': [
        {'address': u.host, 'port': port, 'password': u.userInfo},
      ],
    },
    // Trojan links are TLS unless they say otherwise.
    'streamSettings': _stream(u.query, defaultSecurity: 'tls', defaultSni: u.host),
  };
}

XrayOutbound _vmess(String body) {
  final text = tryDecodeBase64Text(body.split('#').first.trim());
  if (text == null) throw const FormatException('vmess link is not base64 JSON');
  final Object? j;
  try {
    j = jsonDecode(text);
  } on FormatException {
    throw const FormatException('vmess link is not base64 JSON');
  }
  if (j is! Map) throw const FormatException('vmess link is not a JSON object');
  final m = j;
  String str(String k) => m[k]?.toString().trim() ?? '';
  final port = int.tryParse(str('port'));
  if (str('add').isEmpty) throw const FormatException('missing server');
  if (port == null || port <= 0 || port > 65535) throw const FormatException('missing port');
  if (str('id').isEmpty) throw const FormatException('missing uuid');
  final net = str('net').isEmpty ? 'tcp' : str('net');
  // Same keys as a vless link, so the transport mapping is shared.
  final q = <String, String>{
    'type': net,
    'security': str('tls').isEmpty ? 'none' : str('tls'),
    if (str('sni').isNotEmpty) 'sni': str('sni'),
    if (str('alpn').isNotEmpty) 'alpn': str('alpn'),
    if (str('fp').isNotEmpty) 'fp': str('fp'),
    if (str('pcs').isNotEmpty) 'pcs': str('pcs'),
    if (str('ech').isNotEmpty) 'ech': str('ech'),
    if (str('host').isNotEmpty) 'host': str('host'),
    if (str('path').isNotEmpty) 'path': str('path'),
    if (str('allowInsecure').isNotEmpty) 'allowInsecure': str('allowInsecure'),
    if (str('type').isNotEmpty) ...switch (net) {
      'grpc' => {'mode': str('type')},
      'tcp' => {'headerType': str('type')},
      'kcp' => {'headerType': str('type')},
      'xhttp' => {'mode': str('type')},
      _ => const <String, String>{},
    },
    if (net == 'grpc' && str('path').isNotEmpty) 'serviceName': str('path'),
  };
  return {
    'protocol': 'vmess',
    'settings': {
      'vnext': [
        {
          'address': str('add'),
          'port': port,
          'users': [
            {'id': str('id'), 'security': str('scy').isEmpty ? 'auto' : str('scy')},
          ],
        },
      ],
    },
    'streamSettings': _stream(q, defaultSecurity: 'none'),
  };
}

XrayOutbound _ssFromMihomo(ProxyMap p) {
  if (p['plugin'] != null) throw FormatException(tr('Xray 插件不支持带 {0} 插件的 Shadowsocks', [p['plugin']]));
  return {
    'protocol': 'shadowsocks',
    'settings': {
      'servers': [
        {'address': p['server'], 'port': p['port'], 'method': p['cipher'], 'password': p['password']},
      ],
    },
  };
}

/// streamSettings from Xray's share-link query keys (type / security / ...).
Map<String, Object?> _stream(Map<String, String> q, {required String defaultSecurity, String? defaultSni}) {
  var network = (q['type'] ?? 'tcp').toLowerCase();
  if (network.isEmpty || network == 'raw') network = 'tcp';
  var security = (q['security'] ?? defaultSecurity).toLowerCase();
  if (security.isEmpty) security = defaultSecurity;
  final out = <String, Object?>{'network': network, 'security': security};
  String? v(String k) => (q[k]?.isNotEmpty ?? false) ? q[k] : null;

  switch (network) {
    case 'tcp':
      if ((q['headerType'] ?? '').toLowerCase() == 'http') {
        out['tcpSettings'] = {
          'header': {
            'type': 'http',
            'request': {
              if (v('method') != null) 'method': v('method'),
              'path': _csv(v('path')) ?? ['/'],
              if (v('host') != null) 'headers': {'Host': _csv(v('host'))},
            },
          },
        };
      }
    case 'ws':
      out['wsSettings'] = {'path': v('path') ?? '/', if (v('host') != null) 'host': v('host')};
    case 'httpupgrade':
      out['httpupgradeSettings'] = {'path': v('path') ?? '/', if (v('host') != null) 'host': v('host')};
    case 'grpc':
      out['grpcSettings'] = {
        'serviceName': v('serviceName') ?? '',
        if ((q['mode'] ?? '').toLowerCase() == 'multi') 'multiMode': true,
        if (v('authority') != null) 'authority': v('authority'),
      };
    case 'xhttp':
    case 'splithttp':
      out['network'] = 'xhttp';
      Object? extra;
      if (v('extra') != null) {
        try {
          extra = jsonDecode(v('extra')!);
        } on FormatException {
          throw const FormatException('xhttp extra is not JSON');
        }
      }
      out['xhttpSettings'] = {
        'path': v('path') ?? '/',
        if (v('host') != null) 'host': v('host'),
        'mode': v('mode') ?? 'auto',
        if (extra is Map) 'extra': extra,
      };
    case 'kcp':
    case 'mkcp':
      out['network'] = 'kcp';
      final header = v('headerType');
      if ((header != null && header != 'none') || v('seed') != null) {
        // Xray 26 moved mKCP header / seed to finalmask; old links do not fit.
        throw FormatException(tr('Xray 已不支持 mKCP 的 headerType / seed（已改为 finalmask）'));
      }
      out['kcpSettings'] = <String, Object?>{};
    default:
      throw FormatException(tr('Xray 不支持传输方式 {0}', [network]));
  }

  final alpn = _csv(q['alpn']);
  switch (security) {
    case 'none':
      break;
    case 'tls':
      if (_truthy(q['allowInsecure']) || _truthy(q['insecure'])) {
        if (v('pcs') == null) {
          // Xray removed allowInsecure; only a pinned certificate can stand in.
          throw FormatException(tr('Xray 已不支持跳过证书验证（allowInsecure）'));
        }
      }
      final echConfigList = xrayEchConfigListFromParam(v('ech'), fallbackSni: v('sni') ?? defaultSni);
      out['tlsSettings'] = {
        if ((v('sni') ?? defaultSni) != null) 'serverName': v('sni') ?? defaultSni,
        if (v('fp') != null) 'fingerprint': v('fp'),
        'alpn': ?alpn,
        if (v('pcs') != null) 'pinnedPeerCertSha256': v('pcs')!.replaceAll(':', '').toLowerCase(),
        'echConfigList': ?echConfigList,
        if (v('echForceQuery') != null) 'echForceQuery': v('echForceQuery'),
      };
    case 'reality':
      if (v('pbk') == null) throw const FormatException('reality link has no pbk');
      out['realitySettings'] = {
        if (v('sni') != null) 'serverName': v('sni'),
        'fingerprint': v('fp') ?? 'chrome',
        'publicKey': v('pbk'),
        if (v('sid') != null) 'shortId': v('sid'),
        if (v('spx') != null) 'spiderX': v('spx'),
        if (v('pqv') != null) 'mldsa65Verify': v('pqv'),
      };
    default:
      throw FormatException(tr('Xray 不支持安全层 {0}', [security]));
  }
  return out;
}

// ================================================================ outbound → summary / mihomo / link

/// What the UI and the fingerprint need from an Xray-only node: a mihomo-like
/// map with type, server, port and the credential. Never run by mihomo.
ProxyMap xraySummary(XrayOutbound o, {String? name}) {
  final proto = '${o['protocol'] ?? '?'}';
  final s = (o['settings'] as Map?) ?? const {};
  Map? first(String key) => (s[key] is List && (s[key] as List).isNotEmpty) ? (s[key] as List).first as Map? : null;
  final server = first('vnext') ?? first('servers') ?? first('peers') ?? s;
  final user = (server['users'] is List && (server['users'] as List).isNotEmpty) ? (server['users'] as List).first as Map : server;
  final ep = server['endpoint']?.toString();
  final (epHost, epPort) = _splitHostPort(ep);
  final host = server['address'] ?? epHost;
  final port = server['port'] ?? epPort;
  final type = switch (proto) {
    'shadowsocks' => 'ss',
    'socks' => 'socks5',
    'hysteria' => 'hysteria2',
    _ => proto,
  };
  return {
    'name': name ?? (o['tag'] is String && (o['tag'] as String).isNotEmpty ? o['tag'] : '$type $host:$port'),
    'type': type,
    'server': host,
    'port': port,
    if (user['id'] != null) 'uuid': user['id'],
    if (user['password'] != null) 'password': user['password'],
    if (user['pass'] != null) 'password': user['pass'],
    if (user['user'] != null) 'username': user['user'],
  };
}

(String?, int?) _splitHostPort(String? ep) {
  if (ep == null || ep.isEmpty) return (null, null);
  if (ep.startsWith('[')) {
    final close = ep.indexOf(']');
    if (close > 1) {
      final host = ep.substring(1, close);
      final rest = ep.substring(close + 1);
      final port = rest.startsWith(':') ? int.tryParse(rest.substring(1)) : null;
      return (host, port);
    }
  }
  final colon = ep.lastIndexOf(':');
  if (colon > 0 && ep.indexOf(':') == colon) {
    return (ep.substring(0, colon), int.tryParse(ep.substring(colon + 1)));
  }
  return (ep, null);
}

/// A stable hash of an outbound, for fingerprints of Xray-only nodes.
String xrayHash(XrayOutbound o) => sha256.convert(utf8.encode(_canonical(o))).toString();

String _canonical(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${_canonical(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(_canonical).join(',')}]';
  return jsonEncode(v);
}

/// The share link for an outbound, or null when it does not fit one.
/// Fields outside what [xrayOutboundFromLink] reads make it null too, so a
/// link never silently drops Xray-only settings.
String? xrayToLink(XrayOutbound o, {String name = ''}) {
  try {
    final link = _toLink(o, name);
    if (link == null) return null;
    // Round trip: the link must come back as the same outbound.
    final back = xrayOutboundFromLink(link);
    final want = Map<String, Object?>.of(o)..remove('tag');
    return _canonical(back) == _canonical(want) ? link : null;
  } on Object {
    return null;
  }
}

String? _toLink(XrayOutbound o, String name) {
  final proto = o['protocol'];
  final s = (o['settings'] as Map?) ?? const {};
  final st = (o['streamSettings'] as Map?) ?? const {};
  final frag = name.isEmpty ? '' : '#${Uri.encodeComponent(name)}';
  String hostPort(Map srv) {
    final h = '${srv['address']}';
    return '${h.contains(':') ? '[$h]' : h}:${srv['port']}';
  }

  final q = <String, String>{};
  void streamQuery() {
    final net = '${st['network'] ?? 'tcp'}';
    q['type'] = net;
    final sec = '${st['security'] ?? 'none'}';
    q['security'] = sec;
    Map m(String k) => (st[k] as Map?) ?? const {};
    switch (net) {
      case 'ws':
      case 'httpupgrade':
        final w = m(net == 'ws' ? 'wsSettings' : 'httpupgradeSettings');
        q['path'] = '${w['path'] ?? '/'}';
        if (w['host'] != null) q['host'] = '${w['host']}';
      case 'grpc':
        final g = m('grpcSettings');
        q['serviceName'] = '${g['serviceName'] ?? ''}';
        if (g['multiMode'] == true) q['mode'] = 'multi';
        if (g['authority'] != null) q['authority'] = '${g['authority']}';
      case 'xhttp':
        final x = m('xhttpSettings');
        q['path'] = '${x['path'] ?? '/'}';
        if (x['host'] != null) q['host'] = '${x['host']}';
        q['mode'] = '${x['mode'] ?? 'auto'}';
        if (x['extra'] != null) q['extra'] = jsonEncode(x['extra']);
      case 'kcp':
        if (m('kcpSettings').isNotEmpty) throw const FormatException('kcp settings do not fit a link');
      case 'tcp':
        final h = (m('tcpSettings')['header'] as Map?) ?? const {};
        if (h['type'] == 'http') {
          q['headerType'] = 'http';
          final req = (h['request'] as Map?) ?? const {};
          q['path'] = '${(req['path'] as List?)?.first ?? '/'}';
          final host = ((req['headers'] as Map?)?['Host'] as List?)?.join(',');
          if (host != null) q['host'] = host;
        }
    }
    if (sec == 'tls') {
      final t = m('tlsSettings');
      if (t['serverName'] != null) q['sni'] = '${t['serverName']}';
      if (t['fingerprint'] != null) q['fp'] = '${t['fingerprint']}';
      if (t['alpn'] is List) q['alpn'] = (t['alpn'] as List).join(',');
      if (t['pinnedPeerCertSha256'] != null) q['pcs'] = '${t['pinnedPeerCertSha256']}';
      if (t['echConfigList'] != null) q['ech'] = '${t['echConfigList']}';
      if (t['echForceQuery'] != null) q['echForceQuery'] = '${t['echForceQuery']}';
    } else if (sec == 'reality') {
      final r = m('realitySettings');
      if (r['serverName'] != null) q['sni'] = '${r['serverName']}';
      q['fp'] = '${r['fingerprint'] ?? 'chrome'}';
      q['pbk'] = '${r['publicKey'] ?? r['password']}';
      if (r['shortId'] != null) q['sid'] = '${r['shortId']}';
      if (r['spiderX'] != null) q['spx'] = '${r['spiderX']}';
      if (r['mldsa65Verify'] != null) q['pqv'] = '${r['mldsa65Verify']}';
    }
  }

  String query() => q.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&');

  switch (proto) {
    case 'vless':
      final srv = ((s['vnext'] as List).first as Map);
      final u = ((srv['users'] as List).first as Map);
      q['encryption'] = '${u['encryption'] ?? 'none'}';
      if (u['flow'] != null && '${u['flow']}'.isNotEmpty) q['flow'] = '${u['flow']}';
      streamQuery();
      return 'vless://${u['id']}@${hostPort(srv)}?${query()}$frag';
    case 'trojan':
      final srv = ((s['servers'] as List).first as Map);
      streamQuery();
      return 'trojan://${Uri.encodeComponent('${srv['password']}')}@${hostPort(srv)}?${query()}$frag';
    case 'shadowsocks':
      final srv = ((s['servers'] as List).first as Map);
      if (st.isNotEmpty) return null;
      final ui = base64Url.encode(utf8.encode('${srv['method']}:${srv['password']}')).replaceAll('=', '');
      return 'ss://$ui@${hostPort(srv)}$frag';
    default:
      return null; // vmess links need the v2rayN JSON; not worth a lossy one
  }
}

/// A mihomo map for an outbound, when the share-link mapping can carry it
/// (SPEC §3.10: "能映射到 mihomo 的才生成 mihomo_spec").
ProxyMap? mihomoFromXray(XrayOutbound o, {String name = ''}) {
  final link = xrayToLink(o, name: name);
  if (link == null) return null;
  try {
    return parseShareLink(link);
  } on FormatException {
    return null;
  }
}

// ================================================================ Xray JSON import (F-IMP-6)

class XrayJsonNode {
  const XrayJsonNode(this.name, this.outbound, this.mihomo);
  final String name;
  final XrayOutbound outbound;

  /// Null when mihomo cannot run it: the node is Xray-only.
  final ProxyMap? mihomo;
}

class XrayJsonImport {
  XrayJsonImport();
  final nodes = <XrayJsonNode>[];

  /// "已提取" / "已忽略" lines for the preview (SPEC §3.10).
  final extracted = <String>[];
  final ignored = <String>[];
}

/// F-PRX-12 auto engine: outbounds Xray runs more reliably than mihomo, so
/// "auto" puts them on the plugin up front. xhttp is Xray's own transport;
/// mihomo's client fails against some servers (e.g. REALITY + xhttp:
/// "REALITY authentication failed", docs/M4.md).
bool xrayPreferred(XrayOutbound o) {
  final ss = o['streamSettings'];
  return ss is Map && ss['network'] == 'xhttp';
}

/// True for a whole Xray config (outbounds with `protocol`).
bool looksLikeXrayJson(Object? j) =>
    j is Map && j['outbounds'] is List && (j['outbounds'] as List).whereType<Map>().any((o) => o.containsKey('protocol'));

/// Extracts the proxy outbounds of an Xray config. Routing, DNS, inbounds,
/// balancers and chains between outbounds stay with Xray and are listed as
/// ignored.
XrayJsonImport analyzeXrayJson(Map j) {
  final r = XrayJsonImport();
  for (final k in ['routing', 'dns', 'inbounds', 'policy', 'api', 'stats', 'observatory', 'burstObservatory', 'fakedns', 'reverse']) {
    if (j[k] != null) r.ignored.add(tr('{0}：只在 Xray 里有意义，没有导入', [k]));
  }
  final outs = (j['outbounds'] as List).whereType<Map>().toList();
  final names = <String>{};
  for (final (i, raw) in outs.indexed) {
    final o = Map<String, Object?>.from(raw);
    final proto = '${o['protocol'] ?? ''}';
    final tag = '${o['tag'] ?? ''}';
    final label = tag.isEmpty ? '#${i + 1} $proto' : '$tag ($proto)';
    if (!xrayProxyProtocols.contains(proto)) {
      r.ignored.add(tr('{0}：不是代理出站', [label]));
      continue;
    }
    final st = o['streamSettings'];
    final chain = o['proxySettings'] != null || (st is Map && st['sockopt'] is Map && (st['sockopt'] as Map)['dialerProxy'] != null);
    if (chain) {
      r.ignored.add(tr('{0}：经由其他出站转发（链式），没有导入', [label]));
      continue;
    }
    o
      ..remove('tag')
      ..remove('sendThrough');
    var name = tag.isEmpty ? '${xraySummary(o)['name']}' : tag;
    var n = 2;
    final base = name;
    while (!names.add(name)) {
      name = '$base ${n++}';
    }
    final m = mihomoFromXray(o, name: name);
    r.nodes.add(XrayJsonNode(name, o, m));
    r.extracted.add(m == null ? tr('{0}：仅 Xray 可运行', [label]) : tr('{0}：Xray 与 mihomo 都可运行', [label]));
  }
  return r;
}

// ================================================================ plugin config

/// Where mihomo reaches one Xray node: a loopback socks5 port with an account.
class XrayEndpoint {
  const XrayEndpoint(this.port, this.user, this.pass);
  final int port;
  final String user;
  final String pass;
}

/// The mihomo proxy that stands for an Xray node.
ProxyMap xraySocksProxy(String name, XrayEndpoint e, {bool udp = true}) => {
      'name': name,
      'type': 'socks5',
      'server': '127.0.0.1',
      'port': e.port,
      'username': e.user,
      'password': e.pass,
      'udp': udp,
    };

/// The Xray config for the plugin: one socks inbound per node, routed to
/// that node's outbound. Same shape as core/engine/xray_acceptance_test.go.
Map<String, Object?> xrayPluginConfig(List<(XrayOutbound, XrayEndpoint)> nodes) =>
    xrayPluginConfigWithUdp([for (final (o, e) in nodes) (o, e, true)]);

/// Like [xrayPluginConfig], honoring per-node UDP enablement on each inbound.
Map<String, Object?> xrayPluginConfigWithUdp(List<(XrayOutbound, XrayEndpoint, bool)> nodes) {
  final inbounds = <Object?>[];
  final outbounds = <Object?>[];
  final rules = <Object?>[];
  for (final (i, (o, e, udp)) in nodes.indexed) {
    final n = i + 1;
    inbounds.add({
      'tag': 'in-$n',
      'listen': '127.0.0.1',
      'port': e.port,
      'protocol': 'socks',
      'settings': {
        'auth': 'password',
        'udp': udp,
        'ip': '127.0.0.1',
        'accounts': [
          {'user': e.user, 'pass': e.pass},
        ],
      },
    });
    outbounds.add({'tag': 'out-$n', ...Map<String, Object?>.of(o)..remove('tag')});
    rules.add({
      'type': 'field',
      'inboundTag': ['in-$n'],
      'outboundTag': 'out-$n',
    });
  }
  return {
    'log': {'loglevel': 'warning'},
    'inbounds': inbounds,
    'outbounds': outbounds,
    'routing': {'rules': rules},
  };
}
