import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'mimo_dropdown.dart';
import '../app/providers.dart';
import '../domain/clash_profile.dart';
import '../domain/generator.dart';
import '../domain/member_ref.dart';
import '../domain/openvpn.dart';
import '../domain/share_link.dart';
import '../domain/yaml_writer.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'prism_bar.dart';
import 'prism_tiles.dart';

/// SPEC §6.3: schema-driven node editor. Basic fields stay open; transport,
/// TLS and advanced are folded. "YAML" edits the node map directly.
enum _K { text, secret, int, bool, choice, list, intList, multiline }

class _F {
  const _F(
    this.path,
    this.label,
    this.kind,
    this.section, {
    this.types,
    this.choices = const [],
    this.when,
    this.required = false,
    this.defaultValue,
  });
  final String path;
  final String label;
  final _K kind;
  final String section;
  final Set<String>? types;
  final List<String> choices;
  final bool Function(ProxyMap)? when;
  final bool required;
  final Object? defaultValue;
}

const nodeTypes = [
  'vless',
  'vmess',
  'trojan',
  'ss',
  'hysteria2',
  'tuic',
  'anytls',
  'socks5',
  'http',
  'wireguard',
  'openvpn',
  'nowhere',
];
const _streamTypes = {'vless', 'vmess', 'trojan'};
const _sniTypes = {'trojan', 'hysteria2', 'tuic', 'anytls'};
const _tlsToggleTypes = {'vless', 'vmess', 'socks5', 'http'};
const _alwaysTlsTypes = {'trojan', 'hysteria2', 'tuic', 'anytls'};
const _tlsAnyTypes = {'vless', 'vmess', 'trojan', 'hysteria2', 'tuic', 'anytls', 'socks5', 'http'};
const _echTypes = {'vless', 'vmess', 'trojan', 'hysteria2', 'tuic', 'anytls'};
const _udpTypes = {'vless', 'vmess', 'trojan', 'ss', 'anytls', 'wireguard', 'socks5'};
const _tfoTypes = {'vless', 'vmess', 'trojan', 'ss', 'anytls', 'openvpn', 'socks5', 'http'};
const _ipVerTypes = {'vless', 'vmess', 'trojan', 'ss', 'hysteria2', 'tuic', 'anytls', 'wireguard', 'openvpn', 'socks5', 'http'};

bool _requiresUdpFront(ProxyMap m) {
  final t = '${m['type'] ?? ''}'.toLowerCase();
  if (t == 'wireguard' || t == 'hysteria2' || t == 'tuic') return true;
  if (t == 'openvpn') return '${m['proto'] ?? 'udp'}'.toLowerCase() != 'tcp';
  return false;
}

bool _empty(Object? v) => v == null || v.toString().trim().isEmpty;

bool _net(ProxyMap m, String n) => (m['network'] ?? 'tcp') == n;

bool _hasTls(ProxyMap m) {
  final t = m['type']?.toString();
  return _alwaysTlsTypes.contains(t) || (_tlsToggleTypes.contains(t) && m['tls'] == true);
}

bool _hasReality(ProxyMap m) =>
    (_get(m, 'reality-opts.public-key')?.toString().trim().isNotEmpty ?? false);

bool _realityAllowed(ProxyMap m) {
  final t = m['type']?.toString();
  final net = (m['network'] ?? 'tcp').toString();
  if (t == 'vless') {
    return m['tls'] == true && (net == 'tcp' || net == 'grpc' || net == 'xhttp');
  }
  if (t == 'trojan') {
    return net == 'tcp' || net == 'grpc';
  }
  return false;
}

bool _echAllowed(ProxyMap m) =>
    _echTypes.contains(m['type']?.toString()) && _hasTls(m) && !_hasReality(m);

/// Removes fields that become invalid after changing `network`, `tls`, `obfs`,
/// or `reality-opts` so `core.validate` never fails on hidden leftover keys.
void pruneInconsistentNodeFields(ProxyMap m) {
  final t = m['type']?.toString();
  final net = (m['network'] ?? 'tcp').toString();
  if (t == 'vless' && (net != 'tcp' || m['tls'] != true)) {
    m.remove('flow');
  }
  if (!_realityAllowed(m)) {
    m.remove('reality-opts');
  }
  if (!_echAllowed(m)) {
    m.remove('ech-opts');
  }
  if (!_hasTls(m)) {
    m.remove('servername');
    m.remove('skip-cert-verify');
    m.remove('client-fingerprint');
    m.remove('alpn');
    m.remove('fingerprint');
  } else if (_hasReality(m)) {
    m.remove('alpn');
    if (_empty(m['client-fingerprint'])) m['client-fingerprint'] = 'chrome';
  }
  if (t == 'hysteria2' && (m['obfs']?.toString().isEmpty ?? true)) {
    m.remove('obfs-password');
  }
  if (_streamTypes.contains(t)) {
    if (net != 'ws') m.remove('ws-opts');
    if (net != 'grpc') m.remove('grpc-opts');
    if (net != 'h2') m.remove('h2-opts');
    if (net != 'http') m.remove('http-opts');
    if (net != 'xhttp') m.remove('xhttp-opts');
  }
  if (t == 'ss') {
    final plugin = '${m['plugin'] ?? ''}';
    if (plugin.isEmpty) {
      m.remove('plugin');
      m.remove('plugin-opts');
    } else if (plugin == 'obfs') {
      final opts = Map<String, Object?>.from((m['plugin-opts'] as Map?) ?? const {});
      if (opts['mode'] != 'http' && opts['mode'] != 'tls') opts['mode'] = 'http';
      opts.remove('path');
      opts.remove('tls');
      opts.remove('mux');
      m['plugin-opts'] = opts;
    } else if (plugin == 'v2ray-plugin') {
      final opts = Map<String, Object?>.from((m['plugin-opts'] as Map?) ?? const {});
      opts['mode'] = 'websocket';
      m['plugin-opts'] = opts;
    }
  }
  if (t == 'openvpn') {
    if (_empty(m['tls-auth'])) {
      m.remove('key-direction');
    } else {
      m.remove('tls-crypt');
      m.remove('tls-crypt-v2');
    }
    if (!_empty(m['tls-crypt'])) {
      m.remove('tls-crypt-v2');
    }
  }
}

/// Exposes the active form field paths for [m] (used by combination audit tests).
List<String> visibleNodeFormPaths(ProxyMap m) {
  final type = m['type']?.toString() ?? '';
  return [
    for (final f in _schema)
      if ((f.types == null || f.types!.contains(type)) &&
          (f.when?.call(m) ?? true))
        f.path,
  ];
}

/// Exposes the offered choices for a choice field on [m] (used by audit tests).
List<String> nodeFormChoices(ProxyMap m, String path) {
  final type = m['type']?.toString() ?? '';
  for (final f in _schema) {
    if (f.path == path &&
        (f.types == null || f.types!.contains(type)) &&
        (f.when?.call(m) ?? true)) {
      return f.choices;
    }
  }
  return const [];
}

List<_F> get _schema => <_F>[
  _F('name', tr('名称'), _K.text, tr('基础'), required: true),
  _F('server', tr('服务器地址'), _K.text, tr('基础'), required: true),
  _F('port', tr('端口'), _K.int, tr('基础'), required: true),
  _F(
    'uuid',
    'UUID',
    _K.text,
    tr('基础'),
    types: {'vless', 'vmess', 'tuic'},
    required: true,
  ),
  _F('username', tr('用户名'), _K.text, tr('基础'), types: {'socks5', 'http', 'openvpn'}),
  _F(
    'password',
    tr('密码'),
    _K.secret,
    tr('基础'),
    types: {'trojan', 'ss', 'hysteria2', 'tuic', 'anytls', 'socks5', 'http', 'openvpn'},
  ),
  _F(
    'password',
    tr('密码（32 位小写十六进制）'),
    _K.secret,
    tr('基础'),
    types: {'nowhere'},
    required: true,
  ),
  _F(
    'network',
    tr('承载网络'),
    _K.choice,
    tr('基础'),
    types: {'nowhere'},
    choices: ['tcp', 'udp'],
    defaultValue: 'tcp',
  ),
  _F(
    'morph',
    tr('启用 Morph'),
    _K.bool,
    tr('基础'),
    types: {'nowhere'},
    defaultValue: true,
  ),
  _F(
    'grade',
    tr('Morph 等级'),
    _K.choice,
    tr('基础'),
    types: {'nowhere'},
    choices: ['full', 'core'],
    defaultValue: 'full',
  ),
  _F(
    'cipher',
    tr('加密方式'),
    _K.choice,
    tr('基础'),
    types: {'nowhere'},
    choices: ['chacha', 'aes'],
    defaultValue: 'chacha',
  ),
  _F(
    'udp',
    tr('允许 UDP'),
    _K.bool,
    tr('基础'),
    types: {'nowhere'},
    defaultValue: false,
  ),
  _F('sni', 'SNI', _K.text, tr('高级'), types: {'nowhere'}),
  _F(
    'pin',
    tr('证书 pin（64 位小写十六进制）'),
    _K.text,
    tr('高级'),
    types: {'nowhere'},
  ),
  _F(
    'tcp-prelude',
    tr('TCP 前导'),
    _K.choice,
    tr('高级'),
    types: {'nowhere'},
    choices: ['', 'fade', 'full8', 'low7'],
  ),
  _F(
    'udp-prelude',
    tr('UDP 前导'),
    _K.choice,
    tr('高级'),
    types: {'nowhere'},
    choices: ['', 'fade', 'full8', 'low7'],
  ),
  _F(
    'handshake-timeout',
    tr('握手超时（毫秒）'),
    _K.int,
    tr('高级'),
    types: {'nowhere'},
  ),
  _F(
    'setup-timeout',
    tr('建立连接超时（毫秒）'),
    _K.int,
    tr('高级'),
    types: {'nowhere'},
  ),
  _F(
    'cipher',
    tr('加密方式'),
    _K.choice,
    tr('基础'),
    types: {'ss'},
    choices: [
      'aes-128-gcm',
      'aes-256-gcm',
      'chacha20-ietf-poly1305',
      'xchacha20-ietf-poly1305',
      '2022-blake3-aes-128-gcm',
      '2022-blake3-aes-256-gcm',
      '2022-blake3-chacha20-poly1305',
    ],
  ),
  _F(
    'plugin',
    tr('伪装插件'),
    _K.choice,
    tr('伪装混淆'),
    types: {'ss'},
    choices: ['', 'obfs', 'v2ray-plugin'],
  ),
  _F(
    'plugin-opts.mode',
    tr('伪装类型'),
    _K.choice,
    tr('伪装混淆'),
    types: {'ss'},
    choices: ['http', 'tls'],
    when: (m) => m['plugin'] == 'obfs',
  ),
  _F(
    'plugin-opts.host',
    tr('伪装 Host（如 apple.com）'),
    _K.text,
    tr('伪装混淆'),
    types: {'ss'},
    when: (m) => m['plugin'] == 'obfs' || m['plugin'] == 'v2ray-plugin',
  ),
  _F(
    'plugin-opts.path',
    tr('WebSocket 路径'),
    _K.text,
    tr('伪装混淆'),
    types: {'ss'},
    when: (m) => m['plugin'] == 'v2ray-plugin',
  ),
  _F(
    'plugin-opts.tls',
    tr('启用 TLS'),
    _K.bool,
    tr('伪装混淆'),
    types: {'ss'},
    when: (m) => m['plugin'] == 'v2ray-plugin',
  ),
  _F(
    'plugin-opts.mux',
    'Mux',
    _K.bool,
    tr('伪装混淆'),
    types: {'ss'},
    when: (m) => m['plugin'] == 'v2ray-plugin',
  ),
  _F(
    'cipher',
    tr('加密方式'),
    _K.choice,
    tr('基础'),
    types: {'vmess'},
    choices: ['auto', 'aes-128-gcm', 'chacha20-poly1305', 'none', 'zero'],
  ),
  _F('alterId', 'alterId', _K.int, tr('基础'), types: {'vmess'}),
  _F(
    'flow',
    'Flow',
    _K.choice,
    tr('基础'),
    types: {'vless'},
    choices: ['', 'xtls-rprx-vision'],
    when: (m) => _net(m, 'tcp') && m['tls'] == true,
  ),
  _F(
    'private-key',
    tr('私钥'),
    _K.secret,
    tr('基础'),
    types: {'wireguard'},
    required: true,
  ),
  _F(
    'public-key',
    tr('对端公钥'),
    _K.text,
    tr('基础'),
    types: {'wireguard'},
    required: true,
  ),
  _F('ip', tr('本机 IPv4'), _K.text, tr('基础'), types: {'wireguard'}),
  _F('ipv6', tr('本机 IPv6'), _K.text, tr('基础'), types: {'wireguard'}),
  _F('pre-shared-key', tr('预共享密钥'), _K.secret, tr('基础'), types: {'wireguard'}),
  _F('reserved', tr('Reserved（如 1,2,3）'), _K.intList, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('mtu', 'MTU', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('allowed-ips', tr('允许的 IP（逗号分隔）'), _K.list, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('persistent-keepalive', tr('保活间隔（秒）'), _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('remote-dns-resolve', tr('远端 DNS 解析'), _K.bool, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.jc', 'AmneziaWG Jc', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.jmin', 'AmneziaWG Jmin', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.jmax', 'AmneziaWG Jmax', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.s1', 'AmneziaWG S1', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.s2', 'AmneziaWG S2', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.h1', 'AmneziaWG H1', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.h2', 'AmneziaWG H2', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.h3', 'AmneziaWG H3', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F('amnezia-wg-option.h4', 'AmneziaWG H4', _K.int, 'WireGuard / AmneziaWG', types: {'wireguard'}),
  _F(
    'proto',
    tr('协议'),
    _K.choice,
    'OpenVPN',
    types: {'openvpn'},
    choices: ['udp', 'tcp'],
  ),
  _F(
    'cipher',
    tr('加密方式'),
    _K.choice,
    'OpenVPN',
    types: {'openvpn'},
    choices: openVpnSupportedCiphers,
  ),
  _F(
    'auth',
    tr('摘要算法'),
    _K.choice,
    'OpenVPN',
    types: {'openvpn'},
    choices: openVpnSupportedAuths,
  ),
  _F(
    'comp-lzo',
    'comp-lzo',
    _K.choice,
    'OpenVPN',
    types: {'openvpn'},
    choices: openVpnCompLzoChoices,
  ),
  _F('ca', tr('CA 证书（PEM）'), _K.multiline, 'OpenVPN', types: {'openvpn'}, required: true),
  _F('cert', tr('客户端证书（PEM）'), _K.multiline, 'OpenVPN', types: {'openvpn'}),
  _F('key', tr('客户端私钥（PEM）'), _K.multiline, 'OpenVPN', types: {'openvpn'}),
  _F(
    'tls-auth',
    'tls-auth',
    _K.multiline,
    'OpenVPN',
    types: {'openvpn'},
    when: (m) => _empty(m['tls-crypt']) && _empty(m['tls-crypt-v2']),
  ),
  _F(
    'key-direction',
    'key-direction',
    _K.choice,
    'OpenVPN',
    types: {'openvpn'},
    choices: openVpnKeyDirections,
    when: (m) => !_empty(m['tls-auth']),
  ),
  _F(
    'tls-crypt',
    'tls-crypt',
    _K.multiline,
    'OpenVPN',
    types: {'openvpn'},
    when: (m) => _empty(m['tls-auth']) && _empty(m['tls-crypt-v2']),
  ),
  _F(
    'tls-crypt-v2',
    'tls-crypt-v2',
    _K.multiline,
    'OpenVPN',
    types: {'openvpn'},
    when: (m) => _empty(m['tls-auth']) && _empty(m['tls-crypt']),
  ),
  _F('mtu', 'MTU', _K.int, 'OpenVPN', types: {'openvpn'}),
  _F('remote-dns-resolve', tr('远端 DNS 解析'), _K.bool, 'OpenVPN', types: {'openvpn'}),
  _F(
    'obfs',
    tr('混淆'),
    _K.choice,
    tr('基础'),
    types: {'hysteria2'},
    choices: ['', 'salamander'],
  ),
  _F(
    'obfs-password',
    tr('混淆密码'),
    _K.secret,
    tr('基础'),
    types: {'hysteria2'},
    when: (m) => m['obfs'] == 'salamander',
  ),
  _F('up', tr('上行带宽（如 50 Mbps）'), _K.text, tr('基础'), types: {'hysteria2'}),
  _F('down', tr('下行带宽'), _K.text, tr('基础'), types: {'hysteria2'}),
  _F(
    'congestion-controller',
    tr('拥塞控制'),
    _K.choice,
    tr('基础'),
    types: {'tuic'},
    choices: ['bbr', 'cubic', 'new_reno'],
  ),
  _F('udp', tr('允许 UDP'), _K.bool, tr('基础'), types: _udpTypes),
  // transport (strictly per-protocol choices accepted by mihomo)
  _F(
    'network',
    tr('传输协议'),
    _K.choice,
    tr('传输'),
    types: {'vless'},
    choices: ['tcp', 'ws', 'grpc', 'h2', 'http', 'xhttp'],
  ),
  _F(
    'network',
    tr('传输协议'),
    _K.choice,
    tr('传输'),
    types: {'vmess'},
    choices: ['tcp', 'ws', 'grpc', 'h2', 'http'],
  ),
  _F(
    'network',
    tr('传输协议'),
    _K.choice,
    tr('传输'),
    types: {'trojan'},
    choices: ['tcp', 'ws', 'grpc'],
  ),
  _F(
    'ws-opts.path',
    tr('WebSocket 路径'),
    _K.text,
    tr('传输'),
    types: _streamTypes,
    when: (m) => _net(m, 'ws'),
  ),
  _F(
    'ws-opts.headers.Host',
    'WebSocket Host',
    _K.text,
    tr('传输'),
    types: _streamTypes,
    when: (m) => _net(m, 'ws'),
  ),
  _F(
    'ws-opts.v2ray-http-upgrade',
    'HTTPUpgrade',
    _K.bool,
    tr('传输'),
    types: _streamTypes,
    when: (m) => _net(m, 'ws'),
  ),
  _F(
    'grpc-opts.grpc-service-name',
    tr('gRPC 服务名'),
    _K.text,
    tr('传输'),
    types: _streamTypes,
    when: (m) => _net(m, 'grpc'),
  ),
  _F(
    'xhttp-opts.path',
    tr('XHTTP 路径'),
    _K.text,
    tr('传输'),
    types: {'vless'},
    when: (m) => _net(m, 'xhttp'),
  ),
  _F(
    'xhttp-opts.host',
    'XHTTP Host',
    _K.text,
    tr('传输'),
    types: {'vless'},
    when: (m) => _net(m, 'xhttp'),
  ),
  _F(
    'h2-opts.path',
    tr('HTTP/2 路径'),
    _K.text,
    tr('传输'),
    types: {'vless', 'vmess'},
    when: (m) => _net(m, 'h2'),
  ),
  _F(
    'h2-opts.host',
    tr('HTTP/2 Host（逗号分隔）'),
    _K.list,
    tr('传输'),
    types: {'vless', 'vmess'},
    when: (m) => _net(m, 'h2'),
  ),
  _F(
    'http-opts.headers.Host',
    tr('HTTP 伪装 Host（如 apple.com）'),
    _K.list,
    tr('传输'),
    types: {'vless', 'vmess'},
    when: (m) => _net(m, 'http'),
  ),
  _F(
    'http-opts.path',
    tr('HTTP 伪装路径（默认 /）'),
    _K.list,
    tr('传输'),
    types: {'vless', 'vmess'},
    when: (m) => _net(m, 'http'),
  ),
  _F(
    'http-opts.method',
    tr('HTTP 请求方法'),
    _K.choice,
    tr('传输'),
    types: {'vless', 'vmess'},
    choices: ['', 'GET', 'POST', 'HEAD', 'PUT'],
    when: (m) => _net(m, 'http'),
  ),
  // TLS / Reality
  _F(
    'tls',
    tr('启用 TLS'),
    _K.bool,
    'TLS / Reality',
    types: _tlsToggleTypes,
  ),
  _F(
    'servername',
    'SNI',
    _K.text,
    'TLS / Reality',
    types: {'vless', 'vmess'},
    when: _hasTls,
  ),
  const _F('sni', 'SNI', _K.text, 'TLS / Reality', types: _sniTypes),
  _F(
    'skip-cert-verify',
    tr('跳过证书验证（不安全）'),
    _K.bool,
    'TLS / Reality',
    types: _tlsAnyTypes,
    when: _hasTls,
  ),
  _F(
    'client-fingerprint',
    tr('uTLS 指纹'),
    _K.choice,
    'TLS / Reality',
    types: {'vless', 'vmess', 'trojan', 'anytls'},
    choices: ['', 'chrome', 'firefox', 'safari', 'ios', 'edge', 'random'],
    when: _hasTls,
  ),
  _F(
    'alpn',
    tr('ALPN（逗号分隔）'),
    _K.list,
    'TLS / Reality',
    types: _echTypes,
    when: (m) => _hasTls(m) && !_hasReality(m),
  ),
  _F(
    'reality-opts.public-key',
    tr('Reality 公钥'),
    _K.text,
    'TLS / Reality',
    types: {'vless', 'trojan'},
    when: _realityAllowed,
  ),
  _F(
    'reality-opts.short-id',
    'Reality Short ID',
    _K.text,
    'TLS / Reality',
    types: {'vless', 'trojan'},
    when: _realityAllowed,
  ),
  _F(
    'ech-opts.enable',
    tr('启用 ECH（加密 SNI）'),
    _K.bool,
    'TLS / Reality',
    types: _echTypes,
    when: _echAllowed,
  ),
  _F(
    'ech-opts.query-server-name',
    tr('ECH 查询域名（如 cloudflare-ech.com）'),
    _K.text,
    'TLS / Reality',
    types: _echTypes,
    when: (m) => _echAllowed(m) && _get(m, 'ech-opts.enable') == true,
  ),
  _F(
    'ech-opts.config',
    tr('ECH 静态配置（Base64）'),
    _K.text,
    'TLS / Reality',
    types: _echTypes,
    when: (m) => _echAllowed(m) && _get(m, 'ech-opts.enable') == true,
  ),
  // advanced: real chained proxy (`dialer-proxy` referencing any existing encrypted node or group)
  _F(
    'dialer-proxy',
    tr('链式代理（前置节点 / 策略组）'),
    _K.text,
    tr('高级'),
    when: (m) => m['type'] != 'nowhere',
  ),
  _F(
    'ip-version',
    tr('IP 版本'),
    _K.choice,
    tr('高级'),
    types: _ipVerTypes,
    choices: ['', 'dual', 'ipv4', 'ipv6', 'ipv4-prefer', 'ipv6-prefer'],
  ),
  _F('tfo', 'TCP Fast Open', _K.bool, tr('高级'), types: _tfoTypes),
];

Object? _get(ProxyMap m, String path) {
  Object? cur = m;
  for (final k in path.split('.')) {
    if (cur is! Map) return null;
    cur = cur[k];
  }
  return cur;
}

void _set(ProxyMap m, String path, Object? v) {
  final keys = path.split('.');
  final chain = <Map<String, Object?>>[m];
  for (final k in keys.take(keys.length - 1)) {
    final next = chain.last[k];
    final map = next is Map
        ? Map<String, Object?>.from(next)
        : <String, Object?>{};
    chain.last[k] = map;
    chain.add(map);
  }
  if (v == null || v == '' || (v is List && v.isEmpty)) {
    chain.last.remove(keys.last);
  } else {
    chain.last[keys.last] = v;
  }
  // drop maps left empty
  for (var i = keys.length - 2; i >= 0; i--) {
    if (chain[i + 1].isEmpty) chain[i].remove(keys[i]);
  }
}

class NodeFormPage extends ConsumerStatefulWidget {
  /// Edits an existing node, or creates a library node when [nodeId] is null.
  const NodeFormPage({super.key, this.nodeId});
  final int? nodeId;
  @override
  ConsumerState<NodeFormPage> createState() => _NodeFormPageState();
}

class _NodeFormPageState extends ConsumerState<NodeFormPage> {
  ProxyMap _m = {
    'name': '',
    'type': 'vless',
    'server': '',
    'port': 443,
    'udp': true,
  };
  bool _yaml = false;
  final _yamlCtl = TextEditingController();
  final _ctls = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final c in _ctls.values) {
      c.dispose();
    }
    _yamlCtl.dispose();
    super.dispose();
  }

  String? _error;
  bool _loaded = false;
  bool _addToLibrary = false;
  bool _saving = false;
  ({List<String> groups, List<String> nodes}) _chainTargets = (
    groups: const [],
    nodes: const [],
  );

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final s = ref.read(appStateProvider);
    if (widget.nodeId != null) {
      final n = await s.repo.node(widget.nodeId!);
      if (n != null) _m = plain(s.repo.effectiveSpec(n)) as ProxyMap;
      if (!nodeTypes.contains(_m['type'])) {
        // No form for this protocol: edit the map directly.
        _yaml = true;
        _yamlCtl.text = toYaml(_m);
      }
    }
    _chainTargets = await s.repo.availableDialerTargets(
      excludeNodeId: widget.nodeId,
      requireUdp: _requiresUdpFront(_m),
    );
    if (mounted) setState(() => _loaded = true);
  }

  Future<void> _pickChainTarget(String ctlKey) async {
    final targets = await ref.read(appStateProvider).repo.availableDialerTargets(
      excludeNodeId: widget.nodeId,
      requireUdp: _requiresUdpFront(_m),
    );
    if (!mounted) return;
    setState(() => _chainTargets = targets);
    final cur = '${_m['dialer-proxy'] ?? ''}'.trim();
    final chosen = await prism.showSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            PrismTile(
              leading: const Icon(Icons.close),
              title: Text(tr('不使用链式代理')),
              onTap: () => Navigator.pop(ctx, ''),
            ),
            if (_chainTargets.groups.isNotEmpty) ...[
              _sheetHeader(ctx, tr('策略组')),
              for (final g in _chainTargets.groups)
                PrismTile(
                  leading: const Icon(Icons.layers_outlined),
                  title: Text(g),
                  trailing: cur == g ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(ctx, g),
                ),
            ],
            if (_chainTargets.nodes.isNotEmpty) ...[
              _sheetHeader(ctx, tr('已有节点')),
              for (final n in _chainTargets.nodes)
                PrismTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(n),
                  trailing: cur == n ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(ctx, n),
                ),
            ],
          ],
        ),
      ),
    );
    if (chosen != null && mounted) {
      setState(() {
        _set(_m, 'dialer-proxy', chosen);
        _ctls[ctlKey]?.text = chosen;
        pruneInconsistentNodeFields(_m);
      });
    }
  }

  /// Section caption inside a prism sheet.
  Widget _sheetHeader(BuildContext ctx, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: Text(
      text,
      style: prism.AppTextStyle.footnote.of(
        ctx,
        emphasized: true,
      ).copyWith(color: Theme.of(ctx).colorScheme.onSurfaceVariant),
    ),
  );

  void _toggleYaml(bool on) {
    if (on) {
      _yamlCtl.text = toYaml(_m);
      setState(() {
        _yaml = true;
        _error = null;
      });
      return;
    }
    final parsed = tryLoadYamlMap(_yamlCtl.text);
    if (parsed == null || parsed['type'] is! String) {
      setState(() => _error = tr('YAML 不是一个有效的节点（需要 type 等字段）'));
      return;
    }
    setState(() {
      _m = parsed;
      for (final c in _ctls.values) {
        c.dispose();
      }
      _ctls.clear(); // the map changed underneath: rebuild fields from it
      _yaml = false;
      _error = null;
    });
  }

  /// Checks the node with the real core before saving (SPEC §3.9 ⑧).
  Future<String?> _check(ProxyMap m) async {
    for (final f in _schema) {
      if (f.required &&
          (f.types == null || f.types!.contains(m['type'])) &&
          (_get(m, f.path) ?? '') == '') {
        return tr('请填写「{0}」', [f.label]);
      }
    }
    if (_hasReality(m) && _empty(m['client-fingerprint'])) {
      return tr('REALITY 节点必须设置 uTLS 浏览器指纹（如 chrome）');
    }
    // A front referenced by name lives elsewhere in the profile; stand in for
    // it so the core checks this node (the generator checks the name later).
    final dp = '${m['dialer-proxy'] ?? ''}'.trim();
    final r = generateConfig(
      GenInput(
        nodes: [
          GenNode(id: 1, spec: m, displayName: '${m['name'] ?? ''}'),
          if (dp.isNotEmpty && !builtinOutbounds.contains(dp) && dp != '${m['name'] ?? ''}'.trim())
            GenNode(id: 2, spec: {'name': dp, 'type': 'http', 'server': '127.0.0.1', 'port': 1}, displayName: dp),
        ],
        groups: const [
          GenGroup(name: 'P', spec: {'type': 'select'}, members: [NodeRef(1)]),
        ],
        rules: const ['MATCH,P'],
      ),
    );
    if (!r.ok) return r.errors.map((e) => e.message).join('\n');
    return ref.read(appStateProvider).validateConfig(r.yaml!);
  }

  Future<void> _save() async {
    if (_yaml) {
      final parsed = tryLoadYamlMap(_yamlCtl.text);
      if (parsed == null || parsed['type'] is! String) {
        setState(() => _error = tr('YAML 不是一个有效的节点（需要 type 等字段）'));
        return;
      }
      _m = parsed;
    }
    setState(() => _saving = true);
    try {
      final m = Map<String, Object?>.from(_m);
      if (m['name'] != null && m['name'] is! String) m['name'] = '${m['name']}';
      final err = await _check(m);
      if (!mounted) return;
      if (err != null) {
        setState(() => _error = err);
        return;
      }
      final s = ref.read(appStateProvider);
      if (widget.nodeId == null) {
        await s.createNode(m, addToLibrary: _addToLibrary);
      } else {
        await s.editNodes(() => s.repo.saveNodeSpec(widget.nodeId!, m));
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(_F f) {
    final v = _get(_m, f.path) ?? f.defaultValue;
    void set(Object? x) => setState(() {
          _set(_m, f.path, x);
          pruneInconsistentNodeFields(_m);
        });
    switch (f.kind) {
      case _K.bool:
        return PrismSwitchTile(
          title: Text(f.label),
          value: v == true,
          onChanged: (x) => set(_m['type'] == 'nowhere' ? x : (x ? true : null)),
        );
      case _K.choice:
        final choices = {...f.choices, if (v is String) v}.toList();
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: MimoDropdownField<String>(
            initialValue:
                (v as String?) ?? (f.choices.contains('') ? '' : null),
            decoration: InputDecoration(labelText: f.label),
            items: [
              for (final c in choices)
                DropdownMenuItem(
                  value: c,
                  child: Text(c.isEmpty ? tr('（不设置）') : c),
                ),
            ],
            onChanged: (x) => set(x),
          ),
        );
      default:
        final ctlKey = '${f.path}-${_m['type']}';
        final canPickChain = f.path == 'dialer-proxy' &&
            (_chainTargets.groups.isNotEmpty || _chainTargets.nodes.isNotEmpty);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // prism's InputDecoration has no floating label, so the label
              // (and its required mark) stays visible above the field.
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 4),
                child: Text(
                  f.label + (f.required ? ' *' : ''),
                  style: prism.AppTextStyle.footnote.of(context).copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              prism.TextField(
                // One controller per field, so the text survives rebuilds (e.g. an error banner).
                controller: _ctls.putIfAbsent(
                  ctlKey,
                  () => TextEditingController(
                    text: v == null ? '' : (v is List ? v.join(',') : '$v'),
                  ),
                ),
                obscureText: f.kind == _K.secret,
                keyboardType: f.kind == _K.int
                    ? TextInputType.number
                    : (f.kind == _K.multiline
                          ? TextInputType.multiline
                          : null),
                minLines: f.kind == _K.multiline ? 3 : 1,
                maxLines: f.kind == _K.multiline ? 6 : 1,
                style: f.kind == _K.multiline
                    ? const TextStyle(fontFamily: 'monospace', fontSize: 12)
                    : null,
                decoration: prism.InputDecoration(
                  suffixIcon: canPickChain
                      ? prism.IconButton(
                          tooltip: tr('选择前置节点或策略组'),
                          icon: const Icon(Icons.account_tree_outlined),
                          onPressed: () => _pickChainTarget(ctlKey),
                        )
                      : null,
                ),
                onChanged: (x) {
                  final next = switch (f.kind) {
                    _K.int => int.tryParse(x.trim()),
                    _K.list => [
                      for (final p in x.split(','))
                        if (p.trim().isNotEmpty) p.trim(),
                    ],
                    _K.intList => [
                      for (final p in x.split(','))
                        if (int.tryParse(p.trim()) != null)
                          int.parse(p.trim()),
                    ],
                    _ => x.trim(),
                  };
                  if (f.path == 'reality-opts.public-key' ||
                      f.path == 'dialer-proxy' ||
                      f.path == 'tls-auth' ||
                      f.path == 'tls-crypt' ||
                      f.path == 'tls-crypt-v2') {
                    set(next);
                  } else {
                    _set(_m, f.path, next);
                  }
                },
              ),
            ],
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return Scaffold(
        appBar: mimoBar(context, ''),
        body: const Center(child: prism.ActivityIndicator()),
      );
    }
    final type = _m['type'] as String? ?? '';
    final known = nodeTypes.contains(type);
    final fields = [
      for (final f in _schema)
        if ((f.types == null || f.types!.contains(type)) &&
            (f.when?.call(_m) ?? true))
          f,
    ];
    final sections = <String, List<_F>>{};
    for (final f in fields) {
      (sections[f.section] ??= []).add(f);
    }
    return Scaffold(
      appBar: mimoBar(context, widget.nodeId == null ? tr('新建节点') : tr('编辑节点'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: SizedBox(
              width: 150,
              child: prism.SegmentedControl<bool>(
                segments: [(false, tr('表单')), (true, 'YAML')],
                value: _yaml || !known,
                // The control has no disabled state: with an unknown protocol
                // the form is unavailable, so tapping does nothing.
                onChanged: (v) {
                  if (known) _toggleYaml(v);
                },
              ),
            ),
          ),
        ],
      ),
      body: AdaptiveListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: prism.Card(
                isError: true,
                padding: const EdgeInsets.all(12),
                child: Text(_error!),
              ),
            ),
          if (_yaml || !known)
            Padding(
              padding: const EdgeInsets.all(16),
              child: prism.TextField(
                controller: _yamlCtl,
                maxLines: null,
                minLines: 12,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                decoration: const prism.InputDecoration(),
              ),
            )
          else ...[
            if (widget.nodeId == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: MimoDropdownField<String>(
                  initialValue: type,
                  decoration: InputDecoration(labelText: tr('协议')),
                  items: [
                    for (final t in nodeTypes)
                      DropdownMenuItem(
                        value: t,
                        child: Text(t == 'nowhere' ? 'Nowhere' : t),
                      ),
                  ],
                  onChanged: (t) => setState(
                    () => _m = {
                      'name': _m['name'],
                      'type': t,
                      'server': _m['server'],
                      'port': _m['port'],
                      'udp': true,
                      if (t == 'ss') 'cipher': 'aes-256-gcm',
                      if (t == 'vmess') ...{'cipher': 'auto', 'alterId': 0},
                      if (t == 'nowhere') ...{
                        'network': 'tcp',
                        'morph': true,
                        'grade': 'full',
                        'cipher': 'chacha',
                      },
                      if (t == 'openvpn') ...{
                        'port': 1194,
                        'proto': 'udp',
                        'cipher': 'AES-256-GCM',
                        'auth': 'SHA256',
                      },
                    },
                  ),
                ),
              ),
            for (final e in sections.entries)
              if (e.key == tr('基础'))
                ...e.value.map(_field)
              else
                // Kept Material: prism's collapsible section is sliver-based
                // and not a drop-in for ExpansionTile inside this list.
                ExpansionTile(
                  title: Text(e.key),
                  children: e.value.map(_field).toList(),
                ),
            if (widget.nodeId == null)
              PrismSwitchTile(
                value: _addToLibrary,
                title: Text(tr('同时加入节点库')),
                subtitle: Text(tr('不开就只保存为自建节点')),
                onChanged: (v) => setState(() => _addToLibrary = v),
              ),
          ],
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: prism.FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const prism.ActivityIndicator(size: 18)
                : Text(tr('检查并保存')),
          ),
        ),
      ),
    );
  }
}
