import 'share_link.dart';
import 'xray.dart';
import '../l10n/l10n.dart';

/// F-IMP-4: sing-box JSON config / subscription import.
///
/// Extracts supported proxy outbounds (and WireGuard endpoints) into standard
/// mihomo [ProxyMap] specs plus lossless [XrayOutbound] when applicable.
/// Non-proxy sections (`route`, `dns`, `inbounds`, ...) are reported as ignored
/// so pure-node subscriptions use MimoX's rule template or borrowed rules.
class SingboxJsonImport {
  SingboxJsonImport();

  final nodes = <ProxyMap>[];
  final xrays = <XrayOutbound?>[];
  final extracted = <String>[];
  final ignored = <String>[];
  final warnings = <String>[];
}

const _singboxProxyTypes = {
  'vless',
  'vmess',
  'trojan',
  'shadowsocks',
  'hysteria2',
  'tuic',
  'anytls',
  'wireguard',
  'socks',
  'http',
  'ssh',
};

/// True for a sing-box JSON config (`outbounds` or `endpoints` entries with
/// `type` rather than Xray's `protocol`).
bool looksLikeSingboxJson(Object? j) {
  if (j is! Map) return false;
  final outs = j['outbounds'];
  if (outs is List && outs.whereType<Map>().any((o) => o.containsKey('type') && !o.containsKey('protocol'))) {
    return true;
  }
  final eps = j['endpoints'];
  if (eps is List && eps.whereType<Map>().any((o) => o['type'] == 'wireguard')) {
    return true;
  }
  return false;
}

SingboxJsonImport analyzeSingboxJson(Map j) {
  final r = SingboxJsonImport();
  for (final k in const ['route', 'dns', 'inbounds', 'experimental', 'log', 'ntp']) {
    if (j[k] != null) r.ignored.add(tr('{0}：只在 sing-box 里有意义，没有导入', [k]));
  }

  final rawList = <Map>[
    if (j['outbounds'] is List) ...(j['outbounds'] as List).whereType<Map>(),
    if (j['endpoints'] is List)
      ...(j['endpoints'] as List).whereType<Map>().where((e) => '${e['type'] ?? ''}'.toLowerCase() == 'wireguard'),
  ];

  final names = <String>{};
  for (final (i, raw) in rawList.indexed) {
    final o = Map<String, Object?>.from(raw);
    final type = '${o['type'] ?? ''}'.trim().toLowerCase();
    final tag = '${o['tag'] ?? ''}'.trim();
    final label = tag.isEmpty ? '#${i + 1} $type' : '$tag ($type)';
    if (!_singboxProxyTypes.contains(type)) {
      if (type.isNotEmpty) r.ignored.add(tr('{0}：不是代理出站', [label]));
      continue;
    }

    var name = tag.isEmpty ? '${type.toUpperCase()} ${i + 1}' : tag;
    var n = 2;
    final base = name;
    while (!names.add(name)) {
      name = '$base ${n++}';
    }

    try {
      final spec = _convertOutbound(o, type, name);
      r.nodes.add(spec);
      r.xrays.add(xrayOutboundFromMihomo(spec));
      r.extracted.add(tr('{0}：已提取为 {1} 节点', [label, spec['type']]));
    } on FormatException catch (e) {
      r.warnings.add(tr('{0}：{1}', [label, e.message]));
      r.ignored.add(tr('{0}：{1}', [label, e.message]));
    }
  }
  return r;
}

ProxyMap _convertOutbound(Map<String, Object?> o, String type, String name) {
  final udp = '${o['network'] ?? ''}'.toLowerCase() != 'tcp';
  final detour = _str(o['detour']);

  ProxyMap wrap(ProxyMap m) {
    if (detour != null) m['dialer-proxy'] = detour;
    return m;
  }

  switch (type) {
    case 'vless':
      final server = _reqStr(o, 'server');
      final port = _reqPort(o, 'server_port');
      final uuid = _reqStr(o, 'uuid');
      final m = <String, Object?>{
        'name': name,
        'type': 'vless',
        'server': server,
        'port': port,
        'uuid': uuid,
        'udp': udp,
      };
      final flow = _str(o['flow']);
      if (flow != null) m['flow'] = flow;
      final enc = _str(o['packet_encoding']);
      if (enc != null) m['packet-encoding'] = enc;
      _applyTls(o, m, sniKey: 'servername');
      _applyTransport(o, m);
      return wrap(m);

    case 'vmess':
      final server = _reqStr(o, 'server');
      final port = _reqPort(o, 'server_port');
      final uuid = _reqStr(o, 'uuid');
      final m = <String, Object?>{
        'name': name,
        'type': 'vmess',
        'server': server,
        'port': port,
        'uuid': uuid,
        'alterId': _int(o['alter_id']) ?? 0,
        'cipher': _str(o['security']) ?? 'auto',
        'udp': udp,
      };
      final enc = _str(o['packet_encoding']);
      if (enc != null) m['packet-encoding'] = enc;
      _applyTls(o, m, sniKey: 'servername');
      _applyTransport(o, m);
      return wrap(m);

    case 'trojan':
      final server = _reqStr(o, 'server');
      final port = _reqPort(o, 'server_port');
      final password = _reqStr(o, 'password');
      final m = <String, Object?>{
        'name': name,
        'type': 'trojan',
        'server': server,
        'port': port,
        'password': password,
        'udp': udp,
      };
      _applyTls(o, m, sniKey: 'sni', implicitTls: true);
      _applyTransport(o, m);
      return wrap(m);

    case 'shadowsocks':
      final server = _reqStr(o, 'server');
      final port = _reqPort(o, 'server_port');
      final cipher = _reqStr(o, 'method');
      final password = _str(o['password']) ?? '';
      final m = <String, Object?>{
        'name': name,
        'type': 'ss',
        'server': server,
        'port': port,
        'cipher': cipher,
        'password': password,
        'udp': udp,
      };
      final plugin = _str(o['plugin']);
      if (plugin != null) {
        m['plugin'] = plugin;
        final opts = _str(o['plugin_opts']);
        if (opts != null) {
          final parsed = <String, Object?>{};
          for (final part in opts.split(';')) {
            final eq = part.indexOf('=');
            if (eq > 0) {
              parsed[part.substring(0, eq).trim()] = part.substring(eq + 1).trim();
            } else if (part.trim().isNotEmpty) {
              parsed[part.trim()] = true;
            }
          }
          if (parsed.isNotEmpty) m['plugin-opts'] = parsed;
        }
      }
      if (o['udp_over_tcp'] == true || (o['udp_over_tcp'] is Map && (o['udp_over_tcp'] as Map)['enabled'] == true)) {
        m['udp-over-tcp'] = true;
      }
      return wrap(m);

    case 'hysteria2':
      final server = _reqStr(o, 'server');
      final portsRaw = o['server_ports'];
      final port = _int(o['server_port']);
      String? ports;
      if (portsRaw is String && portsRaw.trim().isNotEmpty) {
        ports = portsRaw.trim().replaceAll(':', '-');
      } else if (portsRaw is List && portsRaw.isNotEmpty) {
        ports = [for (final p in portsRaw) '$p'.trim().replaceAll(':', '-')].where((e) => e.isNotEmpty).join(',');
      }
      final effPort = port ?? _firstPortFromRange(ports);
      if (effPort == null || effPort < 1 || effPort > 65535) {
        throw const FormatException('missing or invalid server_port');
      }
      final password = _reqStr(o, 'password');
      final m = <String, Object?>{
        'name': name,
        'type': 'hysteria2',
        'server': server,
        'port': effPort,
        'password': password,
      };
      if (ports != null && ports.isNotEmpty) m['ports'] = ports;
      final hop = _str(o['hop_interval']);
      if (hop != null) m['hop-interval'] = hop;
      final up = _int(o['up_mbps']);
      if (up != null && up > 0) m['up'] = '$up Mbps';
      final down = _int(o['down_mbps']);
      if (down != null && down > 0) m['down'] = '$down Mbps';
      final obfs = o['obfs'];
      if (obfs is Map) {
        final ot = _str(obfs['type']);
        if (ot != null) {
          m['obfs'] = ot;
          final op = _str(obfs['password']);
          if (op != null) m['obfs-password'] = op;
        }
      }
      _applyTls(o, m, sniKey: 'sni', implicitTls: true);
      return wrap(m);

    case 'tuic':
      final server = _reqStr(o, 'server');
      final port = _reqPort(o, 'server_port');
      final uuid = _reqStr(o, 'uuid');
      final m = <String, Object?>{
        'name': name,
        'type': 'tuic',
        'server': server,
        'port': port,
        'uuid': uuid,
        'password': _str(o['password']) ?? '',
      };
      final cc = _str(o['congestion_control']);
      if (cc != null) m['congestion-controller'] = cc;
      final relay = _str(o['udp_relay_mode']);
      if (relay != null) m['udp-relay-mode'] = relay;
      if (o['zero_rtt_handshake'] == true) m['reduce-rtt'] = true;
      final hb = _str(o['heartbeat']);
      if (hb != null) m['heartbeat-interval'] = hb;
      _applyTls(o, m, sniKey: 'sni', implicitTls: true);
      return wrap(m);

    case 'anytls':
      final server = _reqStr(o, 'server');
      final port = _reqPort(o, 'server_port');
      final password = _reqStr(o, 'password');
      final m = <String, Object?>{
        'name': name,
        'type': 'anytls',
        'server': server,
        'port': port,
        'password': password,
        'udp': udp,
      };
      final check = _intSeconds(o['idle_session_check_interval']);
      if (check != null) m['idle-session-check-interval'] = check;
      final timeout = _intSeconds(o['idle_session_timeout']);
      if (timeout != null) m['idle-session-timeout'] = timeout;
      final minIdle = _int(o['min_idle_session']);
      if (minIdle != null) m['min-idle-session'] = minIdle;
      _applyTls(o, m, sniKey: 'sni', implicitTls: true);
      return wrap(m);

    case 'wireguard':
      final peer = (o['peers'] is List && (o['peers'] as List).isNotEmpty && (o['peers'] as List).first is Map)
          ? Map<String, Object?>.from((o['peers'] as List).first as Map)
          : null;
      final server = _str(o['server']) ?? _str(peer?['address']) ?? _str(peer?['server']);
      final port = _int(o['server_port']) ?? _int(peer?['port']);
      if (server == null || port == null || port < 1 || port > 65535) {
        throw const FormatException('missing WireGuard server or port');
      }
      final priv = _reqStr(o, 'private_key');
      final pub = _str(o['peer_public_key']) ?? _str(peer?['public_key']);
      if (pub == null) throw const FormatException('missing WireGuard public_key');
      final addrs = _strList(o['local_address'] ?? o['address']);
      String? ip, ipv6;
      for (final a in addrs) {
        final bare = a.split('/').first.trim();
        if (bare.contains(':')) {
          ipv6 ??= bare;
        } else if (bare.isNotEmpty) {
          ip ??= bare;
        }
      }
      final m = <String, Object?>{
        'name': name,
        'type': 'wireguard',
        'server': server,
        'port': port,
        'private-key': priv,
        'public-key': pub,
        'udp': true,
      };
      if (ip != null) m['ip'] = ip;
      if (ipv6 != null) m['ipv6'] = ipv6;
      final psk = _str(o['pre_shared_key']) ?? _str(peer?['pre_shared_key']);
      if (psk != null) m['pre-shared-key'] = psk;
      final res = o['reserved'] ?? peer?['reserved'];
      if (res is List && res.isNotEmpty) m['reserved'] = [for (final x in res) _int(x) ?? 0];
      final mtu = _int(o['mtu']);
      if (mtu != null && mtu > 0) m['mtu'] = mtu;
      return wrap(m);

    case 'socks':
      final server = _reqStr(o, 'server');
      final port = _reqPort(o, 'server_port');
      final m = <String, Object?>{
        'name': name,
        'type': 'socks5',
        'server': server,
        'port': port,
        'udp': udp,
      };
      final user = _str(o['username']);
      final pass = _str(o['password']);
      if (user != null) m['username'] = user;
      if (pass != null) m['password'] = pass;
      return wrap(m);

    case 'http':
      final server = _reqStr(o, 'server');
      final port = _reqPort(o, 'server_port');
      final m = <String, Object?>{
        'name': name,
        'type': 'http',
        'server': server,
        'port': port,
      };
      final user = _str(o['username']);
      final pass = _str(o['password']);
      if (user != null) m['username'] = user;
      if (pass != null) m['password'] = pass;
      _applyTls(o, m, sniKey: 'sni');
      return wrap(m);

    case 'ssh':
      final server = _reqStr(o, 'server');
      final port = _int(o['server_port']) ?? 22;
      if (port < 1 || port > 65535) throw const FormatException('invalid server_port');
      final m = <String, Object?>{
        'name': name,
        'type': 'ssh',
        'server': server,
        'port': port,
        'username': _str(o['user']) ?? 'root',
      };
      final pass = _str(o['password']);
      if (pass != null) m['password'] = pass;
      final key = _str(o['private_key']);
      if (key != null) m['private-key'] = key;
      final keyPass = _str(o['private_key_passphrase']);
      if (keyPass != null) m['private-key-passphrase'] = keyPass;
      final hostKey = _strList(o['host_key']);
      if (hostKey.isNotEmpty) m['host-key'] = hostKey;
      final algos = _strList(o['host_key_algorithms']);
      if (algos.isNotEmpty) m['host-key-algorithms'] = algos;
      return wrap(m);

    default:
      throw FormatException('unsupported sing-box outbound: $type');
  }
}

void _applyTls(Map<String, Object?> o, ProxyMap m, {required String sniKey, bool implicitTls = false}) {
  final raw = o['tls'];
  if (raw is! Map) return;
  final tls = Map<String, Object?>.from(raw);
  final enabled = tls['enabled'] == true || (implicitTls && tls['enabled'] != false);
  if (!enabled) return;
  if (!implicitTls) m['tls'] = true;
  final sni = _str(tls['server_name']);
  if (sni != null) m[sniKey] = sni;
  if (tls['insecure'] == true) m['skip-cert-verify'] = true;
  final alpn = _strList(tls['alpn']);
  if (alpn.isNotEmpty) m['alpn'] = alpn;
  final utls = tls['utls'];
  if (utls is Map && utls['enabled'] != false) {
    final fp = _str(utls['fingerprint']);
    if (fp != null) m['client-fingerprint'] = fp;
  }
  final reality = tls['reality'];
  if (reality is Map && reality['enabled'] == true) {
    final pub = _str(reality['public_key']);
    final sid = _str(reality['short_id']);
    if (pub != null) {
      m['reality-opts'] = <String, Object?>{
        'public-key': pub,
        'short-id': ?sid,
      };
    }
  } else {
    final ech = tls['ech'];
    if (ech is Map && ech['enabled'] == true) {
      final opts = <String, Object?>{'enable': true};
      final rawCfg = ech['config'];
      String? cfgText;
      if (rawCfg is List) {
        cfgText = stripEchPem([for (final line in rawCfg) '$line'].join('\n'));
      } else if (rawCfg is String && rawCfg.trim().isNotEmpty) {
        cfgText = rawCfg.contains('-----BEGIN') ? stripEchPem(rawCfg) : rawCfg.trim();
      }
      if (cfgText != null && cfgText.isNotEmpty) opts['config'] = cfgText;
      final qsn = _str(ech['query_server_name']);
      if (qsn != null) opts['query-server-name'] = qsn;
      m['ech-opts'] = opts;
    }
  }
}

void _applyTransport(Map<String, Object?> o, ProxyMap m) {
  final raw = o['transport'];
  if (raw is! Map) return;
  final tr = Map<String, Object?>.from(raw);
  final t = _str(tr['type'])?.toLowerCase();
  if (t == null || t == 'tcp') return;
  switch (t) {
    case 'ws':
      m['network'] = 'ws';
      final opts = <String, Object?>{};
      final path = _str(tr['path']);
      if (path != null) opts['path'] = path;
      if (tr['headers'] is Map) {
        final hdrs = <String, String>{};
        (tr['headers'] as Map).forEach((k, v) {
          final vs = v is List ? v.join(',') : '$v';
          if (vs.isNotEmpty) hdrs['$k'] = vs;
        });
        if (hdrs.isNotEmpty) opts['headers'] = hdrs;
      }
      final ed = _int(tr['max_early_data']);
      if (ed != null && ed > 0) opts['max-early-data'] = ed;
      final edh = _str(tr['early_data_header_name']);
      if (edh != null) opts['early-data-header-name'] = edh;
      if (opts.isNotEmpty) m['ws-opts'] = opts;
    case 'grpc':
      m['network'] = 'grpc';
      final sn = _str(tr['service_name']);
      if (sn != null) m['grpc-opts'] = {'grpc-service-name': sn};
    case 'http':
      m['network'] = 'h2';
      final opts = <String, Object?>{};
      final host = _strList(tr['host']);
      if (host.isNotEmpty) opts['host'] = host;
      final path = _str(tr['path']);
      if (path != null) opts['path'] = path;
      if (opts.isNotEmpty) m['h2-opts'] = opts;
    case 'httpupgrade':
      m['network'] = 'ws';
      final opts = <String, Object?>{'v2ray-http-upgrade': true};
      final path = _str(tr['path']);
      if (path != null) opts['path'] = path;
      final host = _str(tr['host']);
      if (host != null) opts['headers'] = {'Host': host};
      m['ws-opts'] = opts;
  }
}

String? _str(Object? v) {
  if (v == null) return null;
  final s = '$v'.trim();
  return s.isEmpty ? null : s;
}

String _reqStr(Map<String, Object?> o, String key) {
  final s = _str(o[key]);
  if (s == null) throw FormatException('missing $key');
  return s;
}

int? _int(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

int _reqPort(Map<String, Object?> o, String key) {
  final p = _int(o[key]);
  if (p == null || p < 1 || p > 65535) throw FormatException('missing or invalid $key');
  return p;
}

int? _firstPortFromRange(String? ports) {
  if (ports == null || ports.isEmpty) return null;
  final m = RegExp(r'\d+').firstMatch(ports);
  return m == null ? null : int.tryParse(m.group(0)!);
}

int? _intSeconds(Object? v) {
  final n = _int(v);
  if (n != null) return n;
  final s = _str(v)?.toLowerCase();
  if (s == null) return null;
  final m = RegExp(r'^(\d+)\s*([smh])$').firstMatch(s);
  if (m == null) return null;
  final val = int.parse(m.group(1)!);
  return switch (m.group(2)) {
    'm' => val * 60,
    'h' => val * 3600,
    _ => val,
  };
}

List<String> _strList(Object? v) {
  if (v is String && v.trim().isNotEmpty) return [v.trim()];
  if (v is List) return [for (final x in v) if ('$x'.trim().isNotEmpty) '$x'.trim()];
  return const [];
}
