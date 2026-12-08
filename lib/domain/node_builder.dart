import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;

import '../l10n/l10n.dart';
import 'openvpn.dart';
import 'nowhere.dart';
import 'share_link.dart';
import 'xray.dart';

/// The "fill in a node" form (F-PRX-7): which choices go together, and what
/// each core can run. Checked against the pinned sources (docs/M4.md):
///
/// mihomo v1.19.34 (adapter/outbound):
/// - vless: network tcp / ws (+ v2ray-http-upgrade) / grpc / http / xhttp;
///   REALITY on tcp, grpc and xhttp only (ws/http ignore reality-opts);
///   flow only on tcp with TLS/REALITY.
/// - vmess: network tcp / ws (+ v2ray-http-upgrade) / grpc / http (no xhttp).
/// - trojan: network tcp / ws (+ v2ray-http-upgrade) / grpc (no http, no xhttp);
///   always TLS; REALITY on tcp and grpc.
/// - hysteria2 (ports, hop-interval, obfs salamander), tuic, anytls, ss,
///   wireguard (+ amnezia-wg-option), openvpn (native `adapter/outbound/openvpn.go`:
///   udp/tcp, 7 ciphers incl. CHACHA20-POLY1305, 5 HMAC auths, comp-lzo,
///   inline PEM ca/cert/key, tls-auth + key-direction / tls-crypt / tls-crypt-v2,
///   username/password, mtu), socks5, http.
///
/// Xray v1.260327.0 (infra/conf):
/// - transports raw / ws / httpupgrade / grpc / http (tcp headerType=http) / xhttp;
///   REALITY on raw, xhttp and grpc only; allowInsecure removed (only a
///   pinned certificate); outbounds vless / vmess / trojan / shadowsocks /
///   hysteria (v2) / socks / http / wireguard (no amnezia-wg-option);
///   no tuic, no anytls, no openvpn.
/// - wireguard (both): mihomo private-key / ip / ipv6 / public-key /
///   pre-shared-key / reserved / mtu / allowed-ips / persistent-keepalive;
///   Xray secretKey / address (CIDR) / peers[endpoint, publicKey,
///   preSharedKey, keepAlive, allowedIPs] / reserved (empty or 3 bytes) / mtu.
/// - shadowsocks methods: aes-128-gcm, aes-256-gcm, chacha20-ietf-poly1305,
///   xchacha20-ietf-poly1305, 2022-blake3-*.
enum NodeProto {
  vless('VLESS'),
  vmess('VMess'),
  trojan('Trojan'),
  shadowsocks('Shadowsocks'),
  hysteria2('Hysteria2'),
  tuic('TUIC v5'),
  anytls('AnyTLS'),
  nowhere('Nowhere'),
  wireguard('WireGuard'),
  openvpn('OpenVPN'),
  socks5('SOCKS5'),
  http('HTTP');

  const NodeProto(this.label);
  final String label;
}

enum NodeNet {
  tcp('TCP'),
  ws('WebSocket'),
  httpupgrade('HTTPUpgrade'),
  grpc('gRPC'),
  http('HTTP 伪装'),
  xhttp('XHTTP');

  const NodeNet(this.label);
  final String label;
}

enum NodeSec {
  none('无'),
  tls('TLS'),
  reality('REALITY');

  const NodeSec(this.label);
  final String label;
}

const ssCiphers = [
  '2022-blake3-aes-128-gcm',
  '2022-blake3-aes-256-gcm',
  '2022-blake3-chacha20-poly1305',
  'aes-128-gcm',
  'aes-256-gcm',
  'chacha20-ietf-poly1305',
  'xchacha20-ietf-poly1305',
];
const vmessCiphers = ['auto', 'aes-128-gcm', 'chacha20-poly1305', 'none', 'zero'];
const fingerprints = ['chrome', 'firefox', 'safari', 'ios', 'edge', 'random'];
const xhttpModes = ['auto', 'packet-up', 'stream-up', 'stream-one'];
const httpMethods = ['', 'GET', 'POST', 'HEAD', 'PUT'];
const tuicCongestion = ['bbr', 'cubic', 'new_reno'];
const tuicUdpModes = ['native', 'quic'];
const ovpnProtos = ['udp', 'tcp'];
const ovpnControlKeyTypes = ['', 'tls-auth', 'tls-crypt', 'tls-crypt-v2'];
/// Shadowsocks obfuscation modes:
/// - ''          : none (both cores)
/// - 'obfs-http' : simple-obfs / obfs-local HTTP header obfuscation (mihomo)
/// - 'obfs-tls'  : simple-obfs / obfs-local TLS obfuscation (mihomo)
/// - 'xray-http' : v2rayNG / Xray TCP HTTP header obfuscation (Xray)
const ssObfsModes = ['', 'obfs-http', 'obfs-tls', 'xray-http'];

/// Transports a protocol can use (empty: the protocol has its own).
List<NodeNet> netsOf(NodeProto p) => switch (p) {
      NodeProto.vless || NodeProto.vmess => const [
        NodeNet.tcp,
        NodeNet.ws,
        NodeNet.httpupgrade,
        NodeNet.grpc,
        NodeNet.http,
        NodeNet.xhttp,
      ],
      NodeProto.trojan => const [
        NodeNet.tcp,
        NodeNet.ws,
        NodeNet.httpupgrade,
        NodeNet.grpc,
        NodeNet.xhttp,
      ],
      _ => const [],
    };

/// Security layers for a protocol over a transport (empty: fixed by the protocol).
List<NodeSec> secsOf(NodeProto p, NodeNet n) {
  final reality = n == NodeNet.tcp || n == NodeNet.grpc || n == NodeNet.xhttp;
  return switch (p) {
    NodeProto.vless => [NodeSec.none, NodeSec.tls, if (reality) NodeSec.reality],
    NodeProto.vmess => const [NodeSec.none, NodeSec.tls],
    NodeProto.trojan => [NodeSec.tls, if (reality) NodeSec.reality],
    _ => const [],
  };
}

/// Protocols whose TLS is built in (SNI / certificate fields, no choice).
bool hasBuiltinTls(NodeProto p) =>
    p == NodeProto.hysteria2 || p == NodeProto.tuic || p == NodeProto.anytls;

class NodeDraft {
  NodeDraft({this.concord = false});

  final bool concord;

  NodeProto proto = NodeProto.vless;
  String name = '', server = '';
  int? port = 443;

  // credentials
  String uuid = '', password = '', username = '';
  String ssCipher = ssCiphers.first, vmessCipher = 'auto';
  String ssObfsMode = '', ssObfsHost = '', ssObfsPath = '';
  bool ssTfo = false;
  bool vision = false;

  // transport
  NodeNet net = NodeNet.tcp;
  String path = '', host = '', serviceName = '', xhttpMode = 'auto', httpMethod = '';

  // security
  NodeSec sec = NodeSec.reality;
  String sni = '', fingerprint = 'chrome', alpn = '', pinSha256 = '';
  bool insecure = false;
  bool echEnable = false;
  String echQueryServerName = '', echConfig = '';
  String realityPublicKey = '', realityShortId = '', spiderX = '';

  // hysteria2
  String hopPorts = '', hopInterval = '', obfsPassword = '', up = '', down = '';

  // nowhere
  String nowhereNetwork = 'tcp';
  bool nowhereMorph = true;
  String nowhereGrade = 'full', nowhereCipher = 'chacha';
  String nowhereTcpPrelude = '', nowhereUdpPrelude = '';
  String nowhereHandshakeTimeout = '', nowhereSetupTimeout = '';

  // tuic
  String congestion = 'bbr', udpRelayMode = 'native';

  // wireguard (+ optional AmneziaWG obfuscation)
  String wgPrivateKey = '', wgPeerPublicKey = '', wgPreSharedKey = '';
  String wgAddress4 = '', wgAddress6 = '', wgReserved = '', wgMtu = '', wgKeepalive = '';
  String wgAllowedIps = '0.0.0.0/0, ::/0';
  String wgAwgJc = '', wgAwgJmin = '', wgAwgJmax = '', wgAwgS1 = '', wgAwgS2 = '';
  String wgAwgH1 = '', wgAwgH2 = '', wgAwgH3 = '', wgAwgH4 = '';

  // openvpn (mihomo v1.19.34 native outbound)
  String ovpnProto = 'udp';
  String ovpnCipher = 'AES-256-GCM';
  String ovpnAuth = 'SHA256';
  String ovpnCompLzo = '';
  String ovpnCa = '', ovpnCert = '', ovpnKey = '';
  String ovpnControlKeyType = '', ovpnKeyDirection = '', ovpnControlKey = '';
  String ovpnMtu = '';

  bool udp = true;

  // Chained front proxy (链式代理: name of an existing encrypted node or group).
  String dialerProxy = '';

  bool get hasDialerProxy => proto != NodeProto.nowhere && dialerProxy.trim().isNotEmpty;

  /// Keeps the choices consistent after [proto] or [net] changed.
  void normalize() {
    final nets = netsOf(proto);
    if (nets.isNotEmpty && !nets.contains(net)) net = NodeNet.tcp;
    final secs = secsOf(proto, net);
    if (secs.isNotEmpty && !secs.contains(sec)) {
      sec = secs.contains(NodeSec.tls) ? NodeSec.tls : secs.first;
    }
    if (!visionAllowed) vision = false;
    if (!usesTls) echEnable = false;
    if (proto == NodeProto.shadowsocks) {
      if (!ssObfsModes.contains(ssObfsMode)) ssObfsMode = '';
      if (ssObfsMode != 'obfs-http' && ssObfsMode != 'obfs-tls') ssTfo = false;
    }
    // Only mihomo supports dialer-proxy chaining.
    if (!mihomoOk) dialerProxy = '';
    if (!insecureAllowed) insecure = false;
    if (proto == NodeProto.vmess && !vmessCiphers.contains(vmessCipher)) {
      vmessCipher = 'auto';
    }
    if (proto == NodeProto.openvpn) {
      if (!ovpnProtos.contains(ovpnProto)) ovpnProto = 'udp';
      if (!openVpnSupportedCiphers.contains(ovpnCipher)) ovpnCipher = 'AES-256-GCM';
      if (!openVpnSupportedAuths.contains(ovpnAuth)) ovpnAuth = 'SHA256';
      if (!openVpnCompLzoChoices.contains(ovpnCompLzo)) ovpnCompLzo = '';
      if (!ovpnControlKeyTypes.contains(ovpnControlKeyType)) {
        ovpnControlKeyType = '';
      }
      if (!openVpnKeyDirections.contains(ovpnKeyDirection)) {
        ovpnKeyDirection = '';
      }
      if (ovpnControlKeyType != 'tls-auth') ovpnKeyDirection = '';
      if (ovpnControlKeyType.isEmpty) ovpnControlKey = '';
    }
  }

  bool get usesTls =>
      hasBuiltinTls(proto) || (netsOf(proto).isNotEmpty && sec == NodeSec.tls);
  bool get usesReality => netsOf(proto).isNotEmpty && sec == NodeSec.reality;

  /// Protocols whose `udp` toggle actually takes effect on the running core
  /// (HTTP has no UDP; Hysteria2 / TUIC / OpenVPN always carry UDP in mihomo).
  bool get udpConfigurable =>
      proto != NodeProto.http &&
      proto != NodeProto.hysteria2 &&
      proto != NodeProto.tuic &&
      proto != NodeProto.openvpn;

  /// True when the outer handshake requires UDP (so an HTTP front cannot chain it).
  bool get requiresUdpFront =>
      proto == NodeProto.wireguard ||
      proto == NodeProto.hysteria2 ||
      proto == NodeProto.tuic ||
      (proto == NodeProto.openvpn && ovpnProto != 'tcp');

  /// Skipping TLS certificate verification is only supported by mihomo (Xray
  /// removed allowInsecure and requires pinned SHA-256 instead). Hiding /
  /// clearing it whenever mihomo cannot run the node prevents zero-core dead ends.
  bool get insecureAllowed => usesTls && mihomoOk && pinSha256.trim().isEmpty;

  /// Hostname available for ECH DNS query when explicit ECH fields are blank.
  String get _echFallbackHost {
    if (sni.trim().isNotEmpty) return sni.trim();
    final s = server.trim();
    if (s.isNotEmpty && InternetAddressLike.parse(s) == null) return s;
    return '';
  }

  bool get _hasXrayEchSource =>
      echConfig.trim().isNotEmpty ||
      echQueryServerName.trim().isNotEmpty ||
      _echFallbackHost.isNotEmpty;

  /// xtls-rprx-vision: VLESS over raw TCP with TLS or REALITY (both cores).
  bool get visionAllowed =>
      proto == NodeProto.vless && net == NodeNet.tcp && sec != NodeSec.none;

  bool get hasAmneziaWg =>
      proto == NodeProto.wireguard &&
      [
        wgAwgJc,
        wgAwgJmin,
        wgAwgJmax,
        wgAwgS1,
        wgAwgS2,
        wgAwgH1,
        wgAwgH2,
        wgAwgH3,
        wgAwgH4,
      ].any((v) => v.trim().isNotEmpty);

  // ---------------------------------------------------------------- engines

  /// Why mihomo cannot run this draft, or null.
  String? get mihomoBlocker {
    if (!concord && (proto == NodeProto.vmess || proto == NodeProto.trojan) &&
        net == NodeNet.xhttp) {
      return tr('mihomo 的 {0} 不支持 XHTTP', [proto.label]);
    }
    if (proto == NodeProto.shadowsocks && ssObfsMode == 'xray-http') {
      return tr('mihomo 的 Shadowsocks 不支持 Xray TCP HTTP 伪装，请用 Xray 运行或改选 obfs-local');
    }
    return null;
  }

  /// Why Xray cannot run this draft, or null.
  String? get xrayBlocker {
    if (concord || proto == NodeProto.nowhere) return tr('当前节点由内置核心直接运行');
    switch (proto) {
      case NodeProto.tuic:
      case NodeProto.anytls:
        return tr('Xray 没有 {0} 出站', [proto.label]);
      case NodeProto.openvpn:
        return tr('Xray 没有 {0} 出站', [proto.label]);
      case NodeProto.socks5:
      case NodeProto.http:
        return tr('MimoX 只用 mihomo 运行 {0} 节点', [proto.label]);
      default:
    }
    if (proto == NodeProto.shadowsocks &&
        (ssObfsMode == 'obfs-http' || ssObfsMode == 'obfs-tls')) {
      return tr('Xray 不支持 Shadowsocks simple-obfs（obfs-local）插件，请用 mihomo 运行');
    }
    if (hasAmneziaWg) {
      return tr('Xray 不支持 AmneziaWG 混淆参数，只能用 mihomo 运行');
    }
    if (hasDialerProxy) {
      return tr('链式代理只能由 mihomo 串联，Xray 运行时会绕过它');
    }
    if (proto == NodeProto.hysteria2) {
      for (final b in [up, down]) {
        final bps = xrayBandwidthBytesPerSec(b);
        if (bps != null && bps > 0 && bps < xrayMinBrutalBytesPerSec) {
          return tr('Xray 要求带宽至少 0.5 Mbps');
        }
      }
    }
    if (insecure && pinSha256.trim().isEmpty && usesTls) {
      return tr('Xray 已不支持跳过证书验证，可以改填证书指纹');
    }
    if (usesTls && echEnable && !_hasXrayEchSource && mihomoOk) {
      return tr('Xray 启用 ECH 时需要填写 SNI、ECH 查询域名或静态配置');
    }
    return null;
  }

  bool get mihomoOk => mihomoBlocker == null;
  bool get xrayOk => xrayBlocker == null;

  /// The engine MimoX recommends (F-PRX-12, same rule as the auto engine).
  String get recommended {
    if (concord || proto == NodeProto.nowhere) return 'mihomo';
    if (!mihomoOk) return 'xray';
    if (!xrayOk) return 'mihomo';
    return net == NodeNet.xhttp && netsOf(proto).isNotEmpty ? 'xray' : 'mihomo';
  }

  // ---------------------------------------------------------------- validation

  /// The first missing or bad field, or null.
  String? get problem {
    if (!mihomoOk && !xrayOk) return '$mihomoBlocker；$xrayBlocker';
    if (server.trim().isEmpty) return tr('请填写服务器地址');
    final p = port;
    if (p == null || p <= 0 || p > 65535) return tr('端口要在 1–65535 之间');
    switch (proto) {
      case NodeProto.vless:
      case NodeProto.vmess:
        if (!_uuid.hasMatch(uuid.trim())) return tr('UUID 格式不对');
      case NodeProto.tuic:
        if (!_uuid.hasMatch(uuid.trim())) return tr('UUID 格式不对');
        if (password.isEmpty) return tr('请填写密码');
      case NodeProto.trojan:
      case NodeProto.shadowsocks:
      case NodeProto.hysteria2:
      case NodeProto.anytls:
        if (password.isEmpty) return tr('请填写密码');
      case NodeProto.nowhere:
        return nowhereConfigProblem(_nowhereMap());
      case NodeProto.wireguard:
        if (!_wgKey(wgPrivateKey)) return tr('私钥应是 WireGuard 密钥（44 位 Base64）');
        if (!_wgKey(wgPeerPublicKey)) return tr('对端公钥应是 WireGuard 密钥（44 位 Base64）');
        if (wgPreSharedKey.trim().isNotEmpty && !_wgKey(wgPreSharedKey)) {
          return tr('预共享密钥应是 WireGuard 密钥（44 位 Base64）');
        }
        final hasV4 = wgAddress4.trim().isNotEmpty;
        final hasV6 = wgAddress6.trim().isNotEmpty;
        if (!hasV4 && !hasV6) return tr('请填写本机 IPv4 或 IPv6 地址，例如 10.0.0.2');
        if (hasV4 && !_ip(wgAddress4, v6: false)) return tr('本机 IPv4 地址不对，例如 10.0.0.2');
        if (hasV6 && !_ip(wgAddress6, v6: true)) {
          return tr('本机 IPv6 地址不对');
        }
        if (wgReserved.trim().isNotEmpty && _reserved == null) {
          return tr('Reserved 写成三个 0–255 的数，例如 1,2,3');
        }
        final mtu = int.tryParse(wgMtu.trim());
        if (wgMtu.trim().isNotEmpty && (mtu == null || mtu < 576 || mtu > 9000)) {
          return tr('MTU 要在 576–9000 之间');
        }
        if (wgKeepalive.trim().isNotEmpty && int.tryParse(wgKeepalive.trim()) == null) {
          return tr('保活间隔填秒数');
        }
        if (_allowed.isEmpty) return tr('请填写允许的 IP');
        for (final entry in _awgEntries) {
          if (entry.$2.trim().isNotEmpty && int.tryParse(entry.$2.trim()) == null) {
            return tr('AmneziaWG {0} 必须填写整数', [entry.$1.toUpperCase()]);
          }
        }
      case NodeProto.openvpn:
        if (ovpnCa.trim().isEmpty || !looksLikePem(ovpnCa)) {
          return tr('OpenVPN 需要填写有效的 CA 证书（PEM 格式）');
        }
        final hasCert = ovpnCert.trim().isNotEmpty;
        final hasKey = ovpnKey.trim().isNotEmpty;
        if (hasCert != hasKey) {
          return tr('客户端证书（cert）和私钥（key）必须同时提供');
        }
        if (hasCert && (!looksLikePem(ovpnCert) || !looksLikePem(ovpnKey))) {
          return tr('客户端证书或私钥不是有效的 PEM 格式');
        }
        if (!hasCert && username.trim().isEmpty) {
          return tr('OpenVPN 需要填写「用户名」或「客户端证书 + 私钥」');
        }
        final keyProblem = openVpnControlKeyProblem(ovpnControlKeyType, ovpnControlKey);
        if (keyProblem != null) return keyProblem;
        final mtu = int.tryParse(ovpnMtu.trim());
        if (ovpnMtu.trim().isNotEmpty && (mtu == null || mtu < 576 || mtu > 9000)) {
          return tr('MTU 要在 576–9000 之间');
        }
      case NodeProto.socks5:
      case NodeProto.http:
        break;
    }
    if (usesTls && echEnable && !mihomoOk && !_hasXrayEchSource) {
      return tr('Xray 启用 ECH 时需要填写 SNI、ECH 查询域名或静态配置');
    }
    if (proto == NodeProto.shadowsocks && ssCipher.startsWith('2022-')) {
      final keyLen = ssCipher.contains('128') ? 16 : 32;
      final key = _tryBase64(password.split(':').last);
      if (key == null || key.length != keyLen) {
        return tr('{0} 的密码要是 {1} 字节密钥的 Base64', [ssCipher, keyLen]);
      }
    }
    if (usesReality) {
      if (!_realityKey(realityPublicKey)) return tr('REALITY 公钥应是 43 位 Base64URL（32 字节 X25519 公钥）');
      if (!RegExp(r'^[0-9a-fA-F]{0,16}$').hasMatch(realityShortId.trim()) ||
          realityShortId.trim().length.isOdd) {
        return tr('Short ID 是 0–16 位偶数长度的十六进制');
      }
      if (sni.trim().isEmpty) return tr('REALITY 需要填写 SNI（伪装的网站域名）');
    }
    if (pinSha256.trim().isNotEmpty) {
      final hex = pinSha256.trim().replaceAll(':', '');
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hex)) {
        return tr('证书指纹应为 SHA-256 十六进制');
      }
    }
    if (proto == NodeProto.hysteria2) {
      if (hopPorts.trim().isNotEmpty && !_validPortSpec(hopPorts)) {
        return tr('跳跃端口写成 20000-30000 或 443,8443（范围 1–65535）');
      }
      // Salamander's PSK is at least 4 bytes (Xray finalmask/salamander).
      if (obfsPassword.isNotEmpty && utf8.encode(obfsPassword).length < 4) {
        return tr('混淆密码至少 4 个字节');
      }
      final iv = int.tryParse(hopInterval.trim());
      if (hopInterval.trim().isNotEmpty && (iv == null || iv < 5)) {
        return tr('跳跃间隔至少 5 秒');
      }
      for (final b in [up, down]) {
        if (b.trim().isNotEmpty &&
            !RegExp(r'^\d+(\.\d+)?\s*([kmgtKMGT]?(bps|b)?)?$', caseSensitive: false)
                .hasMatch(b.trim())) {
          return tr('带宽写成 100 或 100 Mbps');
        }
      }
    }
    return null;
  }

  List<(String, String)> get _awgEntries => [
        ('jc', wgAwgJc),
        ('jmin', wgAwgJmin),
        ('jmax', wgAwgJmax),
        ('s1', wgAwgS1),
        ('s2', wgAwgS2),
        ('h1', wgAwgH1),
        ('h2', wgAwgH2),
        ('h3', wgAwgH3),
        ('h4', wgAwgH4),
      ];

  Map<String, Object?> get _awgMap => {
        for (final (k, raw) in _awgEntries) k: ?int.tryParse(raw.trim()),
      };

  static bool _wgKey(String k) {
    final t = k.trim();
    if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(t)) return true;
    final b = _tryBase64(t);
    return b != null && b.length == 32;
  }

  static bool _realityKey(String k) {
    final t = k.trim();
    if (t.length != 43 || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(t)) return false;
    try {
      return base64Url.decode(base64Url.normalize(t)).length == 32;
    } on FormatException {
      return false;
    }
  }

  static bool _validPortSpec(String raw) {
    final clean = raw.replaceAll(' ', '');
    if (!RegExp(r'^\d+(-\d+)?(,\d+(-\d+)?)*$').hasMatch(clean)) return false;
    for (final seg in clean.split(',')) {
      final parts = seg.split('-');
      final a = int.tryParse(parts[0]);
      if (a == null || a < 1 || a > 65535) return false;
      if (parts.length == 2) {
        final b = int.tryParse(parts[1]);
        if (b == null || b < 1 || b > 65535 || b < a) return false;
      }
    }
    return true;
  }

  static bool _ip(String v, {required bool v6}) {
    final a = v.trim().split('/').first;
    final ip = InternetAddressLike.parse(a);
    return ip != null && ip.v6 == v6;
  }

  List<int>? get _reserved {
    final parts = wgReserved.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (parts.length != 3) return null;
    final n = [for (final p in parts) int.tryParse(p)];
    if (n.any((x) => x == null || x < 0 || x > 255)) return null;
    return n.cast<int>();
  }

  List<String> get _allowed => [
        for (final e in wgAllowedIps.split(','))
          if (e.trim().isNotEmpty) e.trim(),
      ];

  static String _cidr(String v, int bits) => v.trim().contains('/') ? v.trim() : '${v.trim()}/$bits';

  static final _uuid = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

  // ---------------------------------------------------------------- output

  String get _name => name.trim().isNotEmpty ? name.trim() : '${server.trim()}:$port';

  String get _echParam {
    if (!usesTls || !echEnable) return '';
    final cfg = echConfig.trim();
    if (cfg.isNotEmpty) return cfg.contains('-----BEGIN') ? stripEchPem(cfg) : cfg;
    final qsn = echQueryServerName.trim();
    if (qsn.isNotEmpty) return qsn;
    if (sni.trim().isNotEmpty) return '1';
    if (_echFallbackHost.isNotEmpty) return _echFallbackHost;
    return '1';
  }

  Map<String, Object?> _nowhereMap() => {
        'name': _name,
        'type': 'nowhere',
        'server': server.trim(),
        'port': port,
        'password': password.trim(),
        'network': nowhereNetwork,
        'udp': udp,
        'morph': nowhereMorph,
        'grade': nowhereGrade,
        'cipher': nowhereCipher,
        if (sni.trim().isNotEmpty) 'sni': sni.trim(),
        if (pinSha256.trim().isNotEmpty) 'pin': pinSha256.trim(),
        if (nowhereTcpPrelude.isNotEmpty) 'tcp-prelude': nowhereTcpPrelude,
        if (nowhereUdpPrelude.isNotEmpty) 'udp-prelude': nowhereUdpPrelude,
        if (nowhereHandshakeTimeout.trim().isNotEmpty)
          'handshake-timeout': int.tryParse(nowhereHandshakeTimeout.trim()) ?? nowhereHandshakeTimeout.trim(),
        if (nowhereSetupTimeout.trim().isNotEmpty)
          'setup-timeout': int.tryParse(nowhereSetupTimeout.trim()) ?? nowhereSetupTimeout.trim(),
      };

  /// A share link for the protocols that have one both cores read.
  String? get shareLink {
    if (proto == NodeProto.nowhere) return exportShareLink(_nowhereMap()).link;
    final s = server.trim();
    final h = s.contains(':') && !s.startsWith('[') ? '[$s]' : s;
    final frag = Uri.encodeComponent(_name);
    String q(Map<String, String> m) => m.entries
        .where((e) => e.value.isNotEmpty)
        .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
        .join('&');
    final isHttpObfs = net == NodeNet.http;
    final stream = <String, String>{
      'type': isHttpObfs ? 'tcp' : net.name,
      if (isHttpObfs) 'headerType': 'http',
      if (isHttpObfs && httpMethod.isNotEmpty) 'method': httpMethod,
      if (net == NodeNet.ws ||
          net == NodeNet.httpupgrade ||
          net == NodeNet.xhttp ||
          isHttpObfs)
        'path': path.trim().isEmpty ? '/' : path.trim(),
      if (net == NodeNet.ws ||
          net == NodeNet.httpupgrade ||
          net == NodeNet.xhttp ||
          isHttpObfs)
        'host': host.trim(),
      if (net == NodeNet.grpc) 'serviceName': serviceName.trim(),
      if (net == NodeNet.xhttp) 'mode': xhttpMode,
    };
    final tls = <String, String>{
      'security': sec.name,
      if (sec != NodeSec.none) 'sni': sni.trim(),
      if (sec != NodeSec.none) 'fp': fingerprint,
      if (sec == NodeSec.tls) 'alpn': alpn.replaceAll(' ', ''),
      if (sec == NodeSec.tls) 'pcs': pinSha256.trim().replaceAll(':', '').toLowerCase(),
      if (sec == NodeSec.tls && _echParam.isNotEmpty) 'ech': _echParam,
      if (sec == NodeSec.tls && insecure && pinSha256.trim().isEmpty) 'allowInsecure': '1',
      if (sec == NodeSec.reality) 'pbk': realityPublicKey.trim(),
      if (sec == NodeSec.reality) 'sid': realityShortId.trim(),
      if (sec == NodeSec.reality) 'spx': spiderX.trim(),
    };
    switch (proto) {
      case NodeProto.vless:
        return 'vless://${uuid.trim()}@$h:$port?${q({'encryption': 'none', if (vision) 'flow': 'xtls-rprx-vision', ...stream, ...tls})}#$frag';
      case NodeProto.trojan:
        return 'trojan://${Uri.encodeComponent(password)}@$h:$port?${q({...stream, ...tls})}#$frag';
      case NodeProto.vmess:
        final j = {
          'v': '2',
          'ps': _name,
          'add': s,
          'port': '$port',
          'id': uuid.trim(),
          'aid': '0',
          'scy': vmessCipher,
          'net': isHttpObfs ? 'tcp' : net.name,
          'type': isHttpObfs ? 'http' : (net == NodeNet.xhttp ? xhttpMode : 'none'),
          'host': host.trim(),
          'path': net == NodeNet.grpc ? serviceName.trim() : (path.trim().isEmpty ? '/' : path.trim()),
          'tls': sec == NodeSec.tls ? 'tls' : '',
          'sni': sec == NodeSec.tls ? sni.trim() : '',
          'alpn': sec == NodeSec.tls ? alpn.replaceAll(' ', '') : '',
          'fp': sec == NodeSec.tls ? fingerprint : '',
          if (sec == NodeSec.tls && _echParam.isNotEmpty) 'ech': _echParam,
          if (sec == NodeSec.tls && insecure && pinSha256.trim().isEmpty) 'allowInsecure': '1',
        };
        return 'vmess://${base64.encode(utf8.encode(jsonEncode(j)))}';
      case NodeProto.shadowsocks:
        final user = base64Url.encode(utf8.encode('$ssCipher:$password')).replaceAll('=', '');
        return 'ss://$user@$h:$port#$frag';
      case NodeProto.hysteria2:
        return 'hysteria2://${Uri.encodeComponent(password)}@$h:$port/?${q({
          'sni': sni.trim(),
          if (obfsPassword.isNotEmpty) 'obfs': 'salamander',
          'obfs-password': obfsPassword,
          'mport': hopPorts.replaceAll(' ', ''),
          'alpn': alpn.replaceAll(' ', ''),
          'pinSHA256': pinSha256.trim().replaceAll(':', '').toLowerCase(),
          if (_echParam.isNotEmpty) 'ech': _echParam,
          if (insecure && pinSha256.trim().isEmpty) 'insecure': '1',
          'up': up.trim(),
          'down': down.trim(),
        })}#$frag';
      default:
        return null;
    }
  }

  /// The node as a mihomo / built-in core map (null when mihomo cannot run it).
  Map<String, Object?>? toMihomo() {
    final m = _toMihomoBase();
    if (m != null && hasDialerProxy) m['dialer-proxy'] = dialerProxy.trim();
    return m;
  }

  Map<String, Object?>? _toMihomoBase() {
    if (!mihomoOk) return null;
    if (proto == NodeProto.nowhere) return _nowhereMap();
    final link = shareLink;
    if (link != null) {
      final p = parseShareLink(link);
      p['udp'] = udp;
      if (proto == NodeProto.shadowsocks &&
          (ssObfsMode == 'obfs-http' || ssObfsMode == 'obfs-tls')) {
        p['plugin'] = 'obfs';
        p['plugin-opts'] = <String, Object?>{
          'mode': ssObfsMode == 'obfs-tls' ? 'tls' : 'http',
          if (ssObfsHost.trim().isNotEmpty) 'host': ssObfsHost.trim(),
        };
        if (ssTfo) p['tfo'] = true;
      }
      if (proto == NodeProto.vmess && net == NodeNet.http && httpMethod.isNotEmpty) {
        final ho = Map<String, Object?>.from((p['http-opts'] as Map?) ?? const {});
        ho['method'] = httpMethod;
        p['http-opts'] = ho;
      }
      if (proto == NodeProto.vmess && sec == NodeSec.tls && pinSha256.trim().isNotEmpty) {
        p['fingerprint'] = pinSha256.trim().replaceAll(':', '').toLowerCase();
      }
      if (proto == NodeProto.hysteria2 && hopPorts.trim().isNotEmpty && hopInterval.trim().isNotEmpty) {
        // mihomo's hop-interval is a string ("30" or a range "30-60"); an int
        // turns into float64 3E+01 on the JSON path (offline delay tests).
        p['hop-interval'] = hopInterval.trim();
      }
      return p;
    }
    final echOpts = echOptsFromParam(_echParam);
    final tlsCommon = <String, Object?>{
      if (sni.trim().isNotEmpty) 'sni': sni.trim(),
      if (alpn.trim().isNotEmpty) 'alpn': [for (final a in alpn.split(',')) if (a.trim().isNotEmpty) a.trim()],
      if (insecure && pinSha256.trim().isEmpty) 'skip-cert-verify': true,
      if (pinSha256.trim().isNotEmpty) 'fingerprint': pinSha256.trim().replaceAll(':', '').toLowerCase(),
      'ech-opts': ?echOpts,
    };
    final base = <String, Object?>{'name': _name, 'server': server.trim(), 'port': port};
    return switch (proto) {
      NodeProto.tuic => {
          ...base,
          'type': 'tuic',
          'uuid': uuid.trim(),
          'password': password,
          'congestion-controller': congestion,
          'udp-relay-mode': udpRelayMode,
          'udp': udp,
          ...tlsCommon,
          if (!tlsCommon.containsKey('alpn')) 'alpn': ['h3'],
        },
      NodeProto.anytls => {
          ...base,
          'type': 'anytls',
          'password': password,
          'client-fingerprint': fingerprint,
          'udp': udp,
          ...tlsCommon,
        },
      NodeProto.wireguard => {
          ...base,
          'type': 'wireguard',
          'private-key': wgPrivateKey.trim(),
          'public-key': wgPeerPublicKey.trim(),
          if (wgPreSharedKey.trim().isNotEmpty) 'pre-shared-key': wgPreSharedKey.trim(),
          if (wgAddress4.trim().isNotEmpty) 'ip': wgAddress4.trim().split('/').first,
          if (wgAddress6.trim().isNotEmpty) 'ipv6': wgAddress6.trim().split('/').first,
          'allowed-ips': _allowed,
          if (_reserved != null) 'reserved': _reserved,
          if (wgMtu.trim().isNotEmpty) 'mtu': int.parse(wgMtu.trim()),
          if (wgKeepalive.trim().isNotEmpty) 'persistent-keepalive': int.parse(wgKeepalive.trim()),
          if (_awgMap.isNotEmpty) 'amnezia-wg-option': _awgMap,
          'udp': udp,
        },
      NodeProto.openvpn => {
          ...base,
          'type': 'openvpn',
          'proto': ovpnProto,
          'cipher': ovpnCipher,
          'auth': ovpnAuth,
          if (ovpnCompLzo.isNotEmpty) 'comp-lzo': ovpnCompLzo,
          'ca': ovpnCa.trim(),
          if (ovpnCert.trim().isNotEmpty) 'cert': ovpnCert.trim(),
          if (ovpnKey.trim().isNotEmpty) 'key': ovpnKey.trim(),
          if (ovpnControlKeyType == 'tls-auth' && ovpnControlKey.trim().isNotEmpty)
            'tls-auth': ovpnControlKey.trim(),
          if (ovpnControlKeyType == 'tls-auth' &&
              ovpnControlKey.trim().isNotEmpty &&
              ovpnKeyDirection.isNotEmpty)
            'key-direction': ovpnKeyDirection,
          if (ovpnControlKeyType == 'tls-crypt' && ovpnControlKey.trim().isNotEmpty)
            'tls-crypt': ovpnControlKey.trim(),
          if (ovpnControlKeyType == 'tls-crypt-v2' && ovpnControlKey.trim().isNotEmpty)
            'tls-crypt-v2': ovpnControlKey.trim(),
          if (username.trim().isNotEmpty) 'username': username.trim(),
          if (password.isNotEmpty) 'password': password,
          if (ovpnMtu.trim().isNotEmpty) 'mtu': int.parse(ovpnMtu.trim()),
          'udp': true,
        },
      NodeProto.socks5 => {
          ...base,
          'type': 'socks5',
          if (username.isNotEmpty) 'username': username,
          if (password.isNotEmpty) 'password': password,
          'udp': udp,
        },
      NodeProto.http => {
          ...base,
          'type': 'http',
          if (username.isNotEmpty) 'username': username,
          if (password.isNotEmpty) 'password': password,
        },
      _ => null,
    };
  }

  /// The node as an Xray outbound (null when Xray cannot run it).
  XrayOutbound? toXray() {
    if (!xrayOk) return null;
    if (proto == NodeProto.wireguard) {
      final host = server.trim().contains(':') && !server.trim().startsWith('[') ? '[${server.trim()}]' : server.trim();
      return {
        'protocol': 'wireguard',
        'settings': {
          'secretKey': wgPrivateKey.trim(),
          'address': [
            if (wgAddress4.trim().isNotEmpty) _cidr(wgAddress4, 32),
            if (wgAddress6.trim().isNotEmpty) _cidr(wgAddress6, 128),
          ],
          'peers': [
            {
              'publicKey': wgPeerPublicKey.trim(),
              'endpoint': '$host:$port',
              if (wgPreSharedKey.trim().isNotEmpty) 'preSharedKey': wgPreSharedKey.trim(),
              if (wgKeepalive.trim().isNotEmpty) 'keepAlive': int.parse(wgKeepalive.trim()),
              'allowedIPs': _allowed,
            },
          ],
          if (_reserved != null) 'reserved': _reserved,
          if (wgMtu.trim().isNotEmpty) 'mtu': int.parse(wgMtu.trim()),
          // The plugin runs unprivileged (Android app uid): always gVisor.
          'noKernelTun': true,
        },
      };
    }
    if (proto == NodeProto.shadowsocks && ssObfsMode == 'xray-http') {
      final req = <String, Object?>{
        'path': [ssObfsPath.trim().isEmpty ? '/' : ssObfsPath.trim()],
        if (ssObfsHost.trim().isNotEmpty) 'headers': {'Host': [ssObfsHost.trim()]},
      };
      return {
        'protocol': 'shadowsocks',
        'settings': {
          'servers': [
            {'address': server.trim(), 'port': port, 'method': ssCipher, 'password': password},
          ],
        },
        'streamSettings': {
          'network': 'tcp',
          'security': 'none',
          'tcpSettings': {
            'header': {'type': 'http', 'request': req},
          },
        },
      };
    }
    final link = shareLink;
    if (link == null) return null;
    if (proto == NodeProto.hysteria2) {
      return xrayHysteria2FromMihomo(
        parseShareLink(link),
        hopInterval: hopInterval.trim().isEmpty ? null : hopInterval.trim(),
      );
    }
    final o = xrayOutboundFromLink(link);
    if (proto == NodeProto.vmess && net == NodeNet.http && httpMethod.isNotEmpty) {
      final ss = o['streamSettings'] as Map?;
      final ts = ss?['tcpSettings'] as Map?;
      final hdr = ts?['header'] as Map?;
      final req = hdr?['request'] as Map?;
      if (req != null) req['method'] = httpMethod;
    }
    if (proto == NodeProto.vmess && sec == NodeSec.tls && pinSha256.trim().isNotEmpty) {
      final tls = ((o['streamSettings'] as Map)['tlsSettings'] as Map);
      tls['pinnedPeerCertSha256'] = pinSha256.trim().replaceAll(':', '').toLowerCase();
    }
    return o;
  }
}

List<int>? _tryBase64(String s) {
  try {
    return base64.decode(base64.normalize(s.trim()));
  } on FormatException {
    return null;
  }
}

/// IP parsing without DNS (dart:io's [InternetAddress.tryParse]).
class InternetAddressLike {
  const InternetAddressLike(this.v6);
  final bool v6;
  static InternetAddressLike? parse(String s) {
    final a = InternetAddress.tryParse(s);
    return a == null ? null : InternetAddressLike(a.type == InternetAddressType.IPv6);
  }
}
