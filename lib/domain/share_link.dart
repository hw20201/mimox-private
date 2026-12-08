import 'dart:convert';

import 'nowhere.dart';
import 'util/b64.dart';
import 'util/link_url.dart';
import 'xhttp_extra.dart';

/// A mihomo proxy dictionary (SPEC §3.1: mihomo field names are canonical).
typedef ProxyMap = Map<String, Object?>;

/// Schemes understood by [parseShareLink] (SPEC §4.2, P0 set).
const supportedSchemes = {
  'vless', 'vmess', 'trojan', 'ss', 'hysteria2', 'hy2', 'tuic', 'wireguard', 'wg', 'anytls',
  'socks', 'socks5', 'http', 'https', 'nowhere',
};

/// Parses one share link into a mihomo proxy map.
/// Throws [FormatException] with a human-readable reason.
///
/// The mapping mirrors mihomo's own converter (common/convert in v1.19.34),
/// which is the de-facto reference for these links.
ProxyMap parseShareLink(String line) {
  final s = line.trim();
  final schemeEnd = s.indexOf('://');
  if (schemeEnd <= 0) throw const FormatException('not a share link');
  final scheme = s.substring(0, schemeEnd).toLowerCase();
  switch (scheme) {
    case 'vless':
      return _vless(LinkUrl.parse(s));
    case 'vmess':
      return _vmess(s.substring(schemeEnd + 3));
    case 'trojan':
      return _trojan(LinkUrl.parse(s));
    case 'ss':
      return _ss(s);
    case 'hysteria2':
    case 'hy2':
      return _hysteria2(s);
    case 'tuic':
      return _tuic(LinkUrl.parse(s));
    case 'wireguard':
    case 'wg':
      return _wireguard(LinkUrl.parse(s));
    case 'anytls':
      return _anytls(LinkUrl.parse(s));
    case 'nowhere':
      return parseNowhereLink(s);
    case 'socks':
    case 'socks5':
    case 'http':
    case 'https':
      return _socksHttp(LinkUrl.parse(s));
    default:
      throw FormatException('unsupported scheme "$scheme"');
  }
}

// ---------------------------------------------------------------- helpers

void _requireHostPort(LinkUrl u) {
  if (u.host.isEmpty) throw const FormatException('missing server');
  if (u.port == null) throw const FormatException('missing port');
}

bool _truthy(String? v) => v != null && (v == '1' || v.toLowerCase() == 'true');

List<String>? _csv(String? v) {
  if (v == null || v.isEmpty) return null;
  return v.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
}

/// Certificate pins (hy2 `pinSHA256`, xray `pcs`): mihomo wants 64 hex chars.
/// Links often carry the colon-separated form; normalise it, reject the rest.
String _sha256Pin(String v) {
  final hex = v.replaceAll(':', '').toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) {
    throw FormatException('certificate pin must be a SHA-256 fingerprint, got "$v"');
  }
  return hex;
}

String _nameOr(String fragment, String server, int? port) =>
    fragment.isNotEmpty ? fragment : '$server:${port ?? ''}';

ProxyMap _base(String type, LinkUrl u) => {
      'name': _nameOr(u.fragment, u.host, u.port),
      'type': type,
      'server': u.host,
      'port': u.port,
    };

/// Transport section shared by vless / trojan (Xray share-link standard).
void _applyTransport(ProxyMap p, Map<String, String> q, {required bool allowHttp}) {
  var network = (q['type'] ?? 'tcp').toLowerCase();
  if (network.isEmpty) network = 'tcp';
  final headerType = (q['headerType'] ?? '').toLowerCase();
  if (allowHttp && network == 'tcp' && headerType == 'http') {
    network = 'http';
  } else if (network == 'http') {
    network = 'h2';
  }
  switch (network) {
    case 'tcp':
      p['network'] = 'tcp';
    case 'http':
      p['network'] = 'http';
      final httpHosts = _csv(q['host']);
      p['http-opts'] = {
        if (q['method']?.isNotEmpty ?? false) 'method': q['method'],
        'path': _csv(q['path']) ?? ['/'],
        if (httpHosts != null) 'headers': {'Host': httpHosts},
      };
    case 'h2':
      p['network'] = 'h2';
      final h2Hosts = _csv(q['host']);
      p['h2-opts'] = {
        'path': q['path']?.isNotEmpty ?? false ? q['path']! : '/',
        'host': ?h2Hosts,
      };
    case 'ws':
    case 'httpupgrade':
      p['network'] = 'ws';
      final ws = <String, Object?>{'path': q['path'] ?? '/'};
      if (q['host']?.isNotEmpty ?? false) ws['headers'] = {'Host': q['host']};
      if (network == 'httpupgrade') ws['v2ray-http-upgrade'] = true;
      final ed = q['ed'];
      if (ed != null && ed.isNotEmpty) {
        final n = int.tryParse(ed);
        if (n == null) throw FormatException('bad early data size "$ed"');
        if (network == 'ws') {
          ws['max-early-data'] = n;
          ws['early-data-header-name'] = 'Sec-WebSocket-Protocol';
        } else {
          ws['v2ray-http-upgrade-fast-open'] = true;
        }
      }
      if (q['eh']?.isNotEmpty ?? false) ws['early-data-header-name'] = q['eh'];
      p['ws-opts'] = ws;
    case 'grpc':
      p['network'] = 'grpc';
      p['grpc-opts'] = {'grpc-service-name': q['serviceName'] ?? ''};
    case 'xhttp':
      p['network'] = 'xhttp';
      final x = <String, Object?>{};
      if (q['path']?.isNotEmpty ?? false) x['path'] = q['path'];
      if (q['host']?.isNotEmpty ?? false) x['host'] = q['host'];
      if (q['mode']?.isNotEmpty ?? false) x['mode'] = q['mode'];
      final extra = q['extra'];
      if (extra != null && extra.isNotEmpty) {
        final Object? m;
        try {
          m = jsonDecode(extra);
        } on FormatException {
          throw const FormatException('xhttp "extra" is not valid JSON');
        }
        if (m is Map) applyXhttpExtra(Map<String, Object?>.from(m), x);
      }
      p['xhttp-opts'] = x;
    default:
      throw FormatException('unsupported transport "$network"');
  }
}

// ---------------------------------------------------------------- protocols

ProxyMap _vless(LinkUrl u) {
  _requireHostPort(u);
  if (u.user.isEmpty) throw const FormatException('missing uuid');
  final q = u.query;
  final p = _base('vless', u)
    ..['uuid'] = u.user
    ..['udp'] = true;
  final flow = q['flow'];
  if (flow != null && flow.isNotEmpty) p['flow'] = flow.toLowerCase();
  final enc = q['encryption'];
  if (enc != null && enc.isNotEmpty && enc != 'none') p['encryption'] = enc;
  _applyTlsAndReality(p, q, sniKey: 'servername');
  switch (q['packetEncoding']) {
    case null:
    case '':
      break;
    case 'none':
      break;
    case 'packet':
      p['packet-addr'] = true;
    default:
      p['xudp'] = true;
  }
  _applyTransport(p, q, allowHttp: true);
  return p;
}

/// Parses a share-link `ech` parameter into mihomo's `ech-opts` map.
/// Supports:
/// - boolean (`1` / `true`) -> `{enable: true}`
/// - Xray dynamic `domain+https://doh...` -> `{enable: true, query-server-name: domain}`
/// - dynamic domain (`cloudflare-ech.com`) -> `{enable: true, query-server-name: domain}`
/// - PEM or Base64 static ECHConfigList -> `{enable: true, config: base64}`
Map<String, Object?>? echOptsFromParam(String? raw) {
  final s = raw?.trim() ?? '';
  if (s.isEmpty || s == '0' || s.toLowerCase() == 'false') return null;
  if (s == '1' || s.toLowerCase() == 'true') return {'enable': true};
  if (s.contains('-----BEGIN')) {
    final b64 = stripEchPem(s);
    return b64.isEmpty ? {'enable': true} : {'enable': true, 'config': b64};
  }
  final plus = _dynamicEchSplitIndex(s);
  if (plus >= 0) {
    final domain = s.substring(0, plus).trim();
    return domain.isNotEmpty ? {'enable': true, 'query-server-name': domain} : {'enable': true};
  }
  if (_looksLikeHostname(s)) {
    return {'enable': true, 'query-server-name': s};
  }
  return {'enable': true, 'config': s};
}

/// Serializes mihomo's `ech-opts` map back to a share-link `ech` value.
String? echParamFromOpts(Object? raw) {
  if (raw is! Map || raw['enable'] != true) return null;
  final cfg = raw['config']?.toString().trim();
  if (cfg != null && cfg.isNotEmpty) return cfg;
  final qsn = raw['query-server-name']?.toString().trim();
  if (qsn != null && qsn.isNotEmpty) return qsn;
  return '1';
}

/// Converts a share-link `ech` parameter into Xray's `tlsSettings.echConfigList`.
/// Xray dynamic ECH requires `domain+https://doh`, while static configs are Base64.
String? xrayEchConfigListFromParam(String? raw, {String? fallbackSni}) {
  final s = raw?.trim() ?? '';
  if (s.isEmpty || s == '0' || s.toLowerCase() == 'false') return null;
  if (s == '1' || s.toLowerCase() == 'true') {
    final sni = fallbackSni?.trim() ?? '';
    return sni.isNotEmpty ? '$sni+https://223.5.5.5/dns-query' : null;
  }
  if (_dynamicEchSplitIndex(s) >= 0) return s;
  if (s.contains('-----BEGIN')) {
    final b64 = stripEchPem(s);
    return b64.isEmpty ? null : b64;
  }
  if (_looksLikeHostname(s)) return '$s+https://223.5.5.5/dns-query';
  return s;
}

String stripEchPem(String pem) => pem
    .split(RegExp(r'[\r\n]+'))
    .map((l) => l.trim())
    .where((l) => l.isNotEmpty && !l.startsWith('-----'))
    .join();

int _dynamicEchSplitIndex(String s) {
  final lower = s.toLowerCase();
  for (final marker in const ['+https://', '+http://', '+tcp://', '+udp://']) {
    final i = lower.indexOf(marker);
    if (i >= 0) return i;
  }
  return -1;
}

bool _looksLikeHostname(String s) =>
    s.contains('.') && !s.contains('=') && !s.contains('/') && RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(s);

void _applyTlsAndReality(ProxyMap p, Map<String, String> q, {required String sniKey}) {
  final security = (q['security'] ?? '').toLowerCase();
  final tls = security.endsWith('tls') || security == 'reality';
  if (tls) {
    p['tls'] = true;
    final fp = q['fp'];
    p['client-fingerprint'] = fp != null && fp.isNotEmpty ? fp : 'chrome';
    final alpn = _csv(q['alpn']);
    if (alpn != null) p['alpn'] = alpn;
    if (q['pcs']?.isNotEmpty ?? false) p['fingerprint'] = _sha256Pin(q['pcs']!);
    final ech = echOptsFromParam(q['ech']);
    if (ech != null && security != 'reality') p['ech-opts'] = ech;
  }
  if (q['sni']?.isNotEmpty ?? false) p[sniKey] = q['sni'];
  if (_truthy(q['allowInsecure']) || _truthy(q['insecure'])) p['skip-cert-verify'] = true;
  final pbk = q['pbk'];
  if (pbk != null && pbk.isNotEmpty) {
    p['reality-opts'] = {'public-key': pbk, 'short-id': q['sid'] ?? ''};
  }
}

ProxyMap _vmess(String body) {
  final b = body.split('#').first.trim();
  final text = tryDecodeBase64Text(b);
  if (text == null) throw const FormatException('vmess link is not base64 JSON');
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    throw const FormatException('vmess link is not base64 JSON');
  }
  if (decoded is! Map) throw const FormatException('vmess link is not a JSON object');
  final j = decoded;
  String str(String k) => j[k]?.toString().trim() ?? '';

  final server = str('add');
  final port = int.tryParse(str('port'));
  if (server.isEmpty) throw const FormatException('missing server');
  if (port == null || port <= 0 || port > 65535) throw const FormatException('missing or bad port');
  final uuid = str('id');
  if (uuid.isEmpty) throw const FormatException('missing uuid');

  final p = <String, Object?>{
    'name': str('ps').isNotEmpty ? str('ps') : '$server:$port',
    'type': 'vmess',
    'server': server,
    'port': port,
    'uuid': uuid,
    'alterId': int.tryParse(str('aid')) ?? 0,
    'cipher': str('scy').isNotEmpty ? str('scy') : 'auto',
    'udp': true,
  };
  final tls = str('tls').toLowerCase();
  if (tls == 'tls' || tls == 'reality') {
    p['tls'] = true;
    p['client-fingerprint'] = str('fp').isNotEmpty ? str('fp') : 'chrome';
    final alpn = _csv(str('alpn'));
    if (alpn != null) p['alpn'] = alpn;
    if (str('pcs').isNotEmpty) p['fingerprint'] = _sha256Pin(str('pcs'));
    final ech = echOptsFromParam(str('ech'));
    if (ech != null && tls != 'reality') p['ech-opts'] = ech;
  }
  final sni = str('sni');
  if (sni.isNotEmpty) p['servername'] = sni;
  if (_truthy(str('allowInsecure')) || _truthy(str('skip-cert-verify'))) p['skip-cert-verify'] = true;

  final q = <String, String>{
    'type': str('net').isEmpty ? 'tcp' : str('net'),
    'headerType': str('type'),
    'host': str('host'),
    'path': str('path'),
    // In v2rayN's vmess JSON the gRPC service name is carried in "path".
    'serviceName': str('path'),
  };
  _applyTransport(p, q, allowHttp: true);
  return p;
}

ProxyMap _trojan(LinkUrl u) {
  _requireHostPort(u);
  if (u.userInfo.isEmpty) throw const FormatException('missing password');
  final q = u.query;
  final p = _base('trojan', u)
    ..['password'] = u.userInfo
    ..['udp'] = true;
  // Trojan is always TLS; reuse the vless TLS mapping with sni key "sni".
  _applyTlsAndReality(p, {...q, 'security': q['security']?.isNotEmpty ?? false ? q['security']! : 'tls'},
      sniKey: 'sni');
  p.remove('tls'); // trojan has no "tls" field in mihomo
  final type = (q['type'] ?? '').toLowerCase();
  if (type.isNotEmpty && type != 'tcp') {
    if (type != 'ws' && type != 'httpupgrade' && type != 'grpc' && type != 'xhttp') {
      throw FormatException('unsupported transport "$type" for trojan');
    }
    _applyTransport(p, q, allowHttp: false);
  }
  return p;
}

ProxyMap _ss(String link) {
  // Split off the fragment first; the body may be fully base64 (legacy form).
  var body = link.substring(5);
  var name = '';
  final hash = body.indexOf('#');
  if (hash >= 0) {
    name = LinkUrl.pctDecode(body.substring(hash + 1));
    body = body.substring(0, hash);
  }

  LinkUrl u;
  if (!body.contains('@')) {
    // Legacy: ss://base64(method:password@host:port)
    final decoded = tryDecodeBase64Text(body.split('?').first.split('/').first);
    if (decoded == null) throw const FormatException('bad legacy ss link');
    final rest = body.contains('?') ? body.substring(body.indexOf('?')) : '';
    u = LinkUrl.parse('ss://$decoded$rest');
  } else {
    u = LinkUrl.parse('ss://$body');
  }
  _requireHostPort(u);

  // SIP002 userinfo is base64url(method:password); SS2022 uses plain method:password.
  var method = u.user;
  var password = u.password;
  if (password == null) {
    final decoded = tryDecodeBase64Text(u.userInfo);
    if (decoded == null || !decoded.contains(':')) throw const FormatException('bad ss user info');
    final i = decoded.indexOf(':');
    method = decoded.substring(0, i);
    password = decoded.substring(i + 1);
  }
  if (method.isEmpty) throw const FormatException('missing cipher');

  final p = <String, Object?>{
    'name': name.isNotEmpty ? name : '${u.host}:${u.port}',
    'type': 'ss',
    'server': u.host,
    'port': u.port,
    'cipher': method,
    'password': password,
    'udp': true,
  };
  final plugin = u.query['plugin'];
  if (plugin != null && plugin.isNotEmpty) _ssPlugin(p, plugin);
  if (_truthy(u.query['uot'])) p['udp-over-tcp'] = true;
  return p;
}

void _ssPlugin(ProxyMap p, String spec) {
  final parts = spec.split(';');
  final kind = parts.first;
  final opts = <String, String>{};
  final flags = <String>{};
  for (final part in parts.skip(1)) {
    final eq = part.indexOf('=');
    if (eq < 0) {
      flags.add(part);
    } else {
      opts[part.substring(0, eq)] = part.substring(eq + 1);
    }
  }
  switch (kind) {
    case 'obfs-local':
    case 'simple-obfs':
    case 'obfs':
      p['plugin'] = 'obfs';
      p['plugin-opts'] = {
        'mode': opts['obfs'] ?? 'http',
        if (opts['obfs-host'] != null) 'host': opts['obfs-host'],
      };
      if (_truthy(opts['fast-open']) || flags.contains('fast-open')) {
        p['tfo'] = true;
      }
    case 'v2ray-plugin':
      p['plugin'] = 'v2ray-plugin';
      p['plugin-opts'] = {
        'mode': opts['mode'] ?? 'websocket',
        if (opts['host'] != null) 'host': opts['host'],
        if (opts['path'] != null) 'path': opts['path'],
        if (flags.contains('tls')) 'tls': true,
        if (flags.contains('mux')) 'mux': true,
      };
    case 'shadow-tls':
      p['plugin'] = 'shadow-tls';
      p['plugin-opts'] = {
        if (opts['host'] != null) 'host': opts['host'],
        if (opts['password'] != null) 'password': opts['password'],
        'version': int.tryParse(opts['version'] ?? '') ?? 2,
      };
    default:
      throw FormatException('unsupported ss plugin "$kind"');
  }
}

ProxyMap _hysteria2(String link) {
  // Port hopping: "host:443,20000-30000" or "host:20000-30000" in the authority.
  var s = link;
  String? ports;
  final m = RegExp(r'^([a-z0-9]+://(?:[^@/?#]*@)?(?:\[[^\]]+\]|[^:/?#]+)):([0-9,\-]+)([/?#].*)?$', caseSensitive: false)
      .firstMatch(s);
  if (m != null && (m.group(2)!.contains(',') || m.group(2)!.contains('-'))) {
    ports = m.group(2);
    final first = RegExp(r'\d+').firstMatch(ports!)?.group(0);
    if (first == null) throw FormatException('bad port range "$ports"');
    s = '${m.group(1)}:$first${m.group(3) ?? ''}';
  }
  final u = LinkUrl.parse(s);
  if (u.host.isEmpty) throw const FormatException('missing server');
  final q = u.query;
  final p = <String, Object?>{
    'name': _nameOr(u.fragment, u.host, u.port ?? 443),
    'type': 'hysteria2',
    'server': u.host,
    'port': u.port ?? 443,
  };
  ports ??= q['mport']?.isNotEmpty ?? false ? q['mport'] : null;
  if (ports != null) p['ports'] = ports;
  if (u.userInfo.isNotEmpty) p['password'] = u.userInfo;
  if (q['obfs']?.isNotEmpty ?? false) p['obfs'] = q['obfs'];
  if (q['obfs-password']?.isNotEmpty ?? false) p['obfs-password'] = q['obfs-password'];
  if (q['sni']?.isNotEmpty ?? false) p['sni'] = q['sni'];
  if (_truthy(q['insecure'])) p['skip-cert-verify'] = true;
  final alpn = _csv(q['alpn']);
  if (alpn != null) p['alpn'] = alpn;
  if (q['pinSHA256']?.isNotEmpty ?? false) p['fingerprint'] = _sha256Pin(q['pinSHA256']!);
  if (q['up']?.isNotEmpty ?? false) p['up'] = q['up'];
  if (q['down']?.isNotEmpty ?? false) p['down'] = q['down'];
  final ech = echOptsFromParam(q['ech']);
  if (ech != null) p['ech-opts'] = ech;
  return p;
}

ProxyMap _tuic(LinkUrl u) {
  _requireHostPort(u);
  final q = u.query;
  final p = _base('tuic', u)..['udp'] = true;
  final pw = u.password;
  if (pw != null) {
    p['uuid'] = u.user;
    p['password'] = pw;
  } else if (u.user.isNotEmpty) {
    p['token'] = u.user; // TUIC v4
  } else {
    throw const FormatException('missing uuid/password');
  }
  if (q['congestion_control']?.isNotEmpty ?? false) p['congestion-controller'] = q['congestion_control'];
  final alpn = _csv(q['alpn']);
  if (alpn != null) p['alpn'] = alpn;
  if (q['sni']?.isNotEmpty ?? false) p['sni'] = q['sni'];
  if (q['disable_sni'] == '1') p['disable-sni'] = true;
  if (q['udp_relay_mode']?.isNotEmpty ?? false) p['udp-relay-mode'] = q['udp_relay_mode'];
  if (_truthy(q['allow_insecure']) || _truthy(q['insecure'])) p['skip-cert-verify'] = true;
  final ech = echOptsFromParam(q['ech']);
  if (ech != null) p['ech-opts'] = ech;
  return p;
}

ProxyMap _wireguard(LinkUrl u) {
  _requireHostPort(u);
  if (u.userInfo.isEmpty) throw const FormatException('missing private key');
  final q = u.query;
  final p = _base('wireguard', u)
    ..['private-key'] = u.userInfo
    ..['udp'] = true;
  final pub = q['publickey'] ?? q['public-key'] ?? q['peer_public_key'];
  if (pub == null || pub.isEmpty) throw const FormatException('missing peer public key');
  p['public-key'] = pub;
  final psk = q['presharedkey'] ?? q['pre-shared-key'];
  if (psk != null && psk.isNotEmpty) p['pre-shared-key'] = psk;
  for (final addr in _csv(q['address'] ?? q['ip']) ?? const <String>[]) {
    final ip = addr.split('/').first;
    if (ip.contains(':')) {
      p['ipv6'] = ip;
    } else {
      p['ip'] = ip;
    }
  }
  if (p['ip'] == null && p['ipv6'] == null) throw const FormatException('missing interface address');
  final mtu = int.tryParse(q['mtu'] ?? '');
  if (mtu != null) p['mtu'] = mtu;
  final reserved = q['reserved'];
  if (reserved != null && reserved.isNotEmpty) p['reserved'] = _reserved(reserved);
  return p;
}

List<int> _reserved(String v) {
  if (v.contains(',')) {
    final out = v.split(',').map((e) => int.tryParse(e.trim())).toList();
    if (out.length != 3 || out.any((e) => e == null || e < 0 || e > 255)) {
      throw FormatException('bad reserved "$v"');
    }
    return out.cast<int>();
  }
  final bytes = tryDecodeBase64(v);
  if (bytes == null || bytes.length != 3) throw FormatException('bad reserved "$v"');
  return bytes;
}

ProxyMap _anytls(LinkUrl u) {
  _requireHostPort(u);
  if (u.userInfo.isEmpty) throw const FormatException('missing password');
  final q = u.query;
  final p = _base('anytls', u)
    ..['password'] = u.userInfo
    ..['udp'] = true;
  if (q['sni']?.isNotEmpty ?? false) p['sni'] = q['sni'];
  if (_truthy(q['insecure'])) p['skip-cert-verify'] = true;
  final alpn = _csv(q['alpn']);
  if (alpn != null) p['alpn'] = alpn;
  if (q['fp']?.isNotEmpty ?? false) p['client-fingerprint'] = q['fp'];
  return p;
}

ProxyMap _socksHttp(LinkUrl u) {
  _requireHostPort(u);
  final isHttp = u.scheme == 'http' || u.scheme == 'https';
  final p = _base(isHttp ? 'http' : 'socks5', u);
  var user = u.user;
  var pass = u.password;
  // v2rayN writes socks user-info as base64(user:pass).
  if (!isHttp && pass == null && user.isNotEmpty) {
    final d = tryDecodeBase64Text(user);
    if (d != null && d.contains(':')) {
      user = d.substring(0, d.indexOf(':'));
      pass = d.substring(d.indexOf(':') + 1);
    }
  }
  if (user.isNotEmpty) p['username'] = user;
  if (pass != null && pass.isNotEmpty) p['password'] = pass;
  if (u.scheme == 'https') p['tls'] = true;
  if (!isHttp) p['udp'] = true;
  return p;
}

// ================================================================ export

class ExportResult {
  const ExportResult(this.link, this.lostFields);

  /// Null when the protocol has no share-link form.
  final String? link;

  /// mihomo fields the link cannot express (SPEC §4.3: warn before export).
  final List<String> lostFields;
}

const _common = {'name', 'type', 'server', 'port', 'udp'};

/// Exports a proxy map to a v2rayN-compatible share link (SPEC §4.3).
ExportResult exportShareLink(ProxyMap p) {
  final type = p['type'];
  final used = <String>{..._common};
  String? link;
  switch (type) {
    case 'vless':
      link = _exportVless(p, used);
    case 'vmess':
      link = _exportVmess(p, used);
    case 'trojan':
      link = _exportTrojan(p, used);
    case 'ss':
      link = _exportSs(p, used);
    case 'hysteria2':
      link = _exportHy2(p, used);
    case 'tuic':
      link = _exportTuic(p, used);
    case 'wireguard':
      link = _exportWg(p, used);
    case 'anytls':
      link = _exportAnytls(p, used);
    case 'nowhere':
      link = exportNowhereLink(p, used);
    case 'socks5':
    case 'http':
      link = _exportSocksHttp(p, used);
    default:
      return ExportResult(null, p.keys.where((k) => !_common.contains(k)).toList()..sort());
  }
  final lost = p.keys.where((k) => !used.contains(k)).toList();
  // Nested xhttp fields beyond path/host/mode have no share-link form here.
  final x = p['xhttp-opts'];
  if (x is Map) {
    for (final k in x.keys) {
      if (!const {'path', 'host', 'mode'}.contains(k)) lost.add('xhttp-opts.$k');
    }
  }
  lost.sort();
  return ExportResult(link, lost);
}

String _s(Object? v) => v?.toString() ?? '';
String? _opt(Object? v) => v?.toString();
String _frag(ProxyMap p) => '#${Uri.encodeComponent(_s(p['name']))}';
String _hp(ProxyMap p) => '${hostForUrl(_s(p['server']))}:${p['port']}';
String _ui(String v) => Uri.encodeComponent(v);

Map<String, String?> _exportTls(ProxyMap p, Set<String> used, {required String sniKey, bool includeReality = true}) {
  used.addAll(['tls', 'client-fingerprint', 'alpn', sniKey, 'skip-cert-verify', 'ech-opts', 'fingerprint', if (includeReality) 'reality-opts']);
  final reality = includeReality ? p['reality-opts'] as Map? : null;
  return {
    'security': reality != null ? 'reality' : (p['tls'] == true ? 'tls' : null),
    'sni': _opt(p[sniKey]),
    'fp': _opt(p['client-fingerprint']),
    'alpn': (p['alpn'] as List?)?.join(','),
    'pcs': _opt(p['fingerprint']),
    if (reality == null) 'ech': echParamFromOpts(p['ech-opts']),
    if (includeReality) 'pbk': _opt(reality?['public-key']),
    if (includeReality) 'sid': _opt(reality?['short-id']),
    'allowInsecure': p['skip-cert-verify'] == true ? '1' : null,
  };
}

Map<String, String?> _exportTransport(ProxyMap p, Set<String> used) {
  final net = _s(p['network']).isEmpty ? 'tcp' : _s(p['network']);
  used.add('network');
  switch (net) {
    case 'ws':
      used.add('ws-opts');
      final ws = (p['ws-opts'] as Map?) ?? const {};
      final upgrade = ws['v2ray-http-upgrade'] == true;
      final headers = ws['headers'] as Map?;
      final ed = ws['max-early-data'];
      return {
        'type': upgrade ? 'httpupgrade' : 'ws',
        'path': _opt(ws['path']),
        'host': _opt(headers?['Host']),
        'ed': ed?.toString(),
      };
    case 'grpc':
      used.add('grpc-opts');
      return {'type': 'grpc', 'serviceName': _opt((p['grpc-opts'] as Map?)?['grpc-service-name'])};
    case 'h2':
      used.add('h2-opts');
      final h2 = (p['h2-opts'] as Map?) ?? const {};
      return {'type': 'http', 'path': _opt(h2['path']), 'host': (h2['host'] as List?)?.join(',')};
    case 'http':
      used.add('http-opts');
      final h = (p['http-opts'] as Map?) ?? const {};
      final rawHost = (h['headers'] as Map?)?['Host'];
      final hostVal = rawHost is List
          ? rawHost.join(',')
          : _opt(rawHost);
      final rawPath = h['path'];
      final pathVal = rawPath is List
          ? rawPath.join(',')
          : _opt(rawPath);
      return {
        'type': 'tcp',
        'headerType': 'http',
        'path': pathVal,
        'host': hostVal,
        'method': _opt(h['method']),
      };
    case 'xhttp':
      used.add('xhttp-opts');
      final x = (p['xhttp-opts'] as Map?) ?? const {};
      return {
        'type': 'xhttp',
        'path': _opt(x['path']),
        'host': _opt(x['host']),
        'mode': _opt(x['mode']),
      };
    default:
      return {'type': 'tcp'};
  }
}

String _exportVless(ProxyMap p, Set<String> used) {
  used.addAll(['uuid', 'flow', 'encryption', 'packet-addr', 'xudp']);
  final q = <String, String?>{
    'encryption': _opt(p['encryption']) ?? 'none',
    'flow': _opt(p['flow']),
    ..._exportTls(p, used, sniKey: 'servername'),
    ..._exportTransport(p, used),
    'packetEncoding': p['packet-addr'] == true ? 'packet' : (p['xudp'] == true ? 'xudp' : null),
  };
  return 'vless://${_ui(_s(p['uuid']))}@${_hp(p)}?${buildQuery(q)}${_frag(p)}';
}

String _exportVmess(ProxyMap p, Set<String> used) {
  used.addAll(['uuid', 'alterId', 'cipher']);
  final tls = _exportTls(p, used, sniKey: 'servername', includeReality: false);
  final t = _exportTransport(p, used);
  final net = t['type'] == 'httpupgrade' ? 'httpupgrade' : (t['type'] == 'http' ? 'h2' : t['type']);
  final j = <String, Object?>{
    'v': '2',
    'ps': _s(p['name']),
    'add': _s(p['server']),
    'port': '${p['port']}',
    'id': _s(p['uuid']),
    'aid': '${p['alterId'] ?? 0}',
    'scy': _s(p['cipher']).isEmpty ? 'auto' : _s(p['cipher']),
    'net': net,
    'type': t['headerType'] ?? 'none',
    'host': t['host'] ?? '',
    'path': (t['type'] == 'grpc' ? t['serviceName'] : t['path']) ?? '',
    'tls': p['tls'] == true ? 'tls' : '',
    'sni': tls['sni'] ?? '',
    'alpn': tls['alpn'] ?? '',
    'fp': tls['fp'] ?? '',
    if (tls['pcs'] != null) 'pcs': tls['pcs'],
    if (tls['ech'] != null) 'ech': tls['ech'],
    if (p['skip-cert-verify'] == true) 'allowInsecure': '1',
  };
  return 'vmess://${base64.encode(utf8.encode(jsonEncode(j)))}';
}

String _exportTrojan(ProxyMap p, Set<String> used) {
  used.add('password');
  final tls = _exportTls({...p, 'tls': true}, used, sniKey: 'sni');
  final q = <String, String?>{
    ...tls,
    if (p['network'] != null && p['network'] != 'tcp') ..._exportTransport(p, used),
  };
  used.add('network');
  return 'trojan://${_ui(_s(p['password']))}@${_hp(p)}?${buildQuery(q)}${_frag(p)}';
}

String _exportSs(ProxyMap p, Set<String> used) {
  used.addAll(['cipher', 'password', 'udp-over-tcp']);
  final cipher = _s(p['cipher']);
  final pw = _s(p['password']);
  // SS2022 keys are base64 already; SIP002 says use plain percent-encoded user-info for them.
  final userInfo = cipher.startsWith('2022-')
      ? '${_ui(cipher)}:${_ui(pw)}'
      : encodeBase64UrlNoPad('$cipher:$pw');
  String? plugin;
  final opts = (p['plugin-opts'] as Map?) ?? const {};
  switch (p['plugin']) {
    case null:
      used.addAll(['plugin', 'plugin-opts']);
    case 'obfs':
      used.addAll(['plugin', 'plugin-opts']);
      plugin = ['obfs-local', 'obfs=${opts['mode'] ?? 'http'}', if (opts['host'] != null) 'obfs-host=${opts['host']}']
          .join(';');
    case 'v2ray-plugin':
      used.addAll(['plugin', 'plugin-opts']);
      plugin = [
        'v2ray-plugin',
        'mode=${opts['mode'] ?? 'websocket'}',
        if (opts['host'] != null) 'host=${opts['host']}',
        if (opts['path'] != null) 'path=${opts['path']}',
        if (opts['tls'] == true) 'tls',
        if (opts['mux'] == true) 'mux',
      ].join(';');
    case 'shadow-tls':
      used.addAll(['plugin', 'plugin-opts']);
      plugin = [
        'shadow-tls',
        if (opts['host'] != null) 'host=${opts['host']}',
        if (opts['password'] != null) 'password=${opts['password']}',
        'version=${opts['version'] ?? 2}',
      ].join(';');
  }
  final q = buildQuery({'plugin': plugin, 'uot': p['udp-over-tcp'] == true ? '1' : null});
  return 'ss://$userInfo@${_hp(p)}${q.isEmpty ? '' : '/?$q'}${_frag(p)}';
}

String _exportHy2(ProxyMap p, Set<String> used) {
  used.addAll(['password', 'ports', 'obfs', 'obfs-password', 'sni', 'skip-cert-verify', 'alpn', 'fingerprint', 'ech-opts', 'up', 'down']);
  final q = buildQuery({
    'obfs': _opt(p['obfs']),
    'obfs-password': _opt(p['obfs-password']),
    'sni': _opt(p['sni']),
    'insecure': p['skip-cert-verify'] == true ? '1' : null,
    'alpn': (p['alpn'] as List?)?.join(','),
    'pinSHA256': _opt(p['fingerprint']),
    'ech': echParamFromOpts(p['ech-opts']),
    'mport': _opt(p['ports']),
    'up': _opt(p['up']),
    'down': _opt(p['down']),
  });
  final auth = p['password'] == null ? '' : '${_ui(_s(p['password']))}@';
  return 'hysteria2://$auth${_hp(p)}/${q.isEmpty ? '' : '?$q'}${_frag(p)}';
}

String _exportTuic(ProxyMap p, Set<String> used) {
  used.addAll(['uuid', 'password', 'token', 'congestion-controller', 'alpn', 'sni', 'disable-sni', 'udp-relay-mode', 'skip-cert-verify', 'ech-opts']);
  final ui = p['token'] != null ? _ui(_s(p['token'])) : '${_ui(_s(p['uuid']))}:${_ui(_s(p['password']))}';
  final q = buildQuery({
    'congestion_control': _opt(p['congestion-controller']),
    'udp_relay_mode': _opt(p['udp-relay-mode']),
    'alpn': (p['alpn'] as List?)?.join(','),
    'sni': _opt(p['sni']),
    'disable_sni': p['disable-sni'] == true ? '1' : null,
    'allow_insecure': p['skip-cert-verify'] == true ? '1' : null,
    'ech': echParamFromOpts(p['ech-opts']),
  });
  return 'tuic://$ui@${_hp(p)}${q.isEmpty ? '' : '?$q'}${_frag(p)}';
}

String _exportWg(ProxyMap p, Set<String> used) {
  used.addAll(['private-key', 'public-key', 'pre-shared-key', 'ip', 'ipv6', 'mtu', 'reserved']);
  final addrs = [
    if (p['ip'] != null) '${p['ip']}/32',
    if (p['ipv6'] != null) '${p['ipv6']}/128',
  ].join(',');
  final q = buildQuery({
    'publickey': _opt(p['public-key']),
    'presharedkey': _opt(p['pre-shared-key']),
    'address': addrs,
    'mtu': _opt(p['mtu']),
    'reserved': (p['reserved'] as List?)?.join(','),
  });
  return 'wireguard://${_ui(_s(p['private-key']))}@${_hp(p)}?$q${_frag(p)}';
}

String _exportAnytls(ProxyMap p, Set<String> used) {
  used.addAll(['password', 'sni', 'skip-cert-verify', 'alpn', 'client-fingerprint']);
  final q = buildQuery({
    'sni': _opt(p['sni']),
    'insecure': p['skip-cert-verify'] == true ? '1' : null,
    'alpn': (p['alpn'] as List?)?.join(','),
    'fp': _opt(p['client-fingerprint']),
  });
  return 'anytls://${_ui(_s(p['password']))}@${_hp(p)}${q.isEmpty ? '' : '?$q'}${_frag(p)}';
}

String _exportSocksHttp(ProxyMap p, Set<String> used) {
  used.addAll(['username', 'password', 'tls']);
  final scheme = p['type'] == 'http' ? (p['tls'] == true ? 'https' : 'http') : 'socks5';
  final user = _opt(p['username']);
  final pass = _opt(p['password']);
  final ui = user == null ? '' : '${_ui(user)}${pass == null ? '' : ':${_ui(pass)}'}@';
  return '$scheme://$ui${_hp(p)}${_frag(p)}';
}
