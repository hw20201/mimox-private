import 'dart:convert';

import '../l10n/l10n.dart';
import 'share_link.dart';

/// Supported ciphers in mihomo v1.19.34 native `adapter/outbound/openvpn.go`.
const openVpnSupportedCiphers = [
  'AES-256-GCM',
  'AES-128-GCM',
  'AES-192-GCM',
  'CHACHA20-POLY1305',
  'AES-256-CBC',
  'AES-128-CBC',
  'AES-192-CBC',
];

/// Supported HMAC digests in mihomo v1.19.34 native OpenVPN.
const openVpnSupportedAuths = ['SHA256', 'SHA512', 'SHA384', 'SHA1', 'MD5'];

const openVpnCompLzoChoices = ['', 'yes', 'no', 'adaptive'];
const openVpnKeyDirections = ['', '0', '1'];

bool isOpenVpnNode(ProxyMap spec) =>
    '${spec['type'] ?? ''}'.toLowerCase() == 'openvpn';

bool looksLikePem(String s) =>
    s.contains('-----BEGIN ') && s.contains('-----END ');

/// mihomo v1.19.34 `DecodeStaticKey`: hex body (lines starting with `#` and
/// the BEGIN/END markers skipped) decoding to exactly 256 bytes.
bool isOpenVpnStaticKey(String s) {
  final hex = StringBuffer();
  for (final raw in s.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('-----BEGIN OpenVPN Static key') ||
        line.startsWith('-----END OpenVPN Static key')) {
      continue;
    }
    hex.write(line);
  }
  final h = hex.toString();
  return h.length == 512 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(h);
}

/// mihomo v1.19.34 `DecodeTLSCryptV2ClientKey`: a PEM block of type
/// "OpenVPN tls-crypt-v2 client key" whose body is longer than 256 bytes.
bool isOpenVpnTlsCryptV2ClientKey(String s) {
  final m = RegExp(
    r'-----BEGIN OpenVPN tls-crypt-v2 client key-----([\s\S]*?)-----END OpenVPN tls-crypt-v2 client key-----',
  ).firstMatch(s);
  if (m == null) return false;
  final body = m.group(1)!.replaceAll(RegExp(r'\s'), '');
  try {
    return base64.decode(body).length > 256;
  } on FormatException {
    return false;
  }
}

/// Why the control-channel key [key] of [type] (tls-auth / tls-crypt /
/// tls-crypt-v2, or '' for none) would be rejected by mihomo, or null.
String? openVpnControlKeyProblem(String type, String key) {
  if (type.isEmpty) return null;
  final k = key.trim();
  if (k.isEmpty) return tr('请填写 {0} 密钥内容', [type]);
  if (type == 'tls-crypt-v2') {
    return isOpenVpnTlsCryptV2ClientKey(k)
        ? null
        : tr('tls-crypt-v2 密钥应是「OpenVPN tls-crypt-v2 client key」PEM');
  }
  return isOpenVpnStaticKey(k)
      ? null
      : tr('{0} 密钥应是 OpenVPN Static key V1（256 字节十六进制）', [type]);
}

/// True when [text] looks like an OpenVPN `.ovpn` client profile.
bool looksLikeOvpn(String text) {
  final hasRemote =
      RegExp(r'^\s*remote\s+\S+', caseSensitive: false, multiLine: true)
          .hasMatch(text);
  if (!hasRemote) return false;
  return RegExp(
    r'^\s*(?:client\b|dev\s+(?:tun|tap)|proto\s+(?:udp|tcp)|<ca>|<connection>|cipher\s+|data-ciphers\s+|auth-user-pass\b)',
    caseSensitive: false,
    multiLine: true,
  ).hasMatch(text);
}

/// Parses a standard `.ovpn` profile into a native mihomo `type: openvpn`
/// proxy map (`mihomo v1.19.34` `adapter/outbound/openvpn.go`).
ProxyMap parseOvpn(String text, {String? fallbackName}) {
  String remote = '';
  int? port;
  String? remoteProto;
  String? globalProto;
  String cipher = '';
  List<String> dataCiphers = const [];
  String fallbackCipher = '';
  String auth = '';
  String compLzo = '';
  String keyDirection = '';
  String username = '';
  String password = '';
  String ca = '';
  String cert = '';
  String key = '';
  String tlsAuth = '';
  String tlsCrypt = '';
  String tlsCryptV2 = '';
  int? mtu;
  final dns = <String>[];
  bool needsUserPass = false;

  String? activeTag;
  final tagBuf = StringBuffer();
  var inConnection = false;
  var connectionIndex = 0;

  for (final rawLine in const LineSplitter().convert(text)) {
    final trimmed = rawLine.trim();
    if (activeTag != null) {
      if (trimmed.toLowerCase() == '</$activeTag>') {
        final content = tagBuf.toString().trim();
        switch (activeTag) {
          case 'ca':
            ca = content;
          case 'cert':
            cert = content;
          case 'key':
            key = content;
          case 'tls-auth':
            tlsAuth = content;
          case 'tls-crypt':
            tlsCrypt = content;
          case 'tls-crypt-v2':
            tlsCryptV2 = content;
          case 'auth-user-pass':
            final creds = const LineSplitter()
                .convert(content)
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList();
            if (creds.isNotEmpty) username = creds[0];
            if (creds.length >= 2) password = creds[1];
        }
        activeTag = null;
        tagBuf.clear();
      } else {
        tagBuf.writeln(rawLine);
      }
      continue;
    }

    if (trimmed.isEmpty || trimmed.startsWith('#') || trimmed.startsWith(';')) {
      continue;
    }

    if (trimmed.toLowerCase() == '</connection>') {
      inConnection = false;
      continue;
    }

    final openTag = RegExp(r'^<([a-z0-9_-]+)>$', caseSensitive: false)
        .firstMatch(trimmed);
    if (openTag != null) {
      final tag = openTag.group(1)!.toLowerCase();
      if (tag == 'connection') {
        inConnection = true;
        connectionIndex++;
        continue;
      }
      activeTag = tag;
      tagBuf.clear();
      continue;
    }

    // Only apply directives from the first <connection> block; ignore fallback blocks.
    if (inConnection && connectionIndex > 1) continue;

    final tokens = _tokenizeOvpnLine(trimmed);
    if (tokens.isEmpty) continue;
    final dir = tokens.first.toLowerCase();
    final args = tokens.skip(1).toList();

    switch (dir) {
      case 'verify-x509-name' || 'peer-fingerprint':
        throw FormatException(
          tr('内置 OpenVPN 暂不支持 {0} 服务端证书校验约束，为避免静默失效已拒绝导入', [dir]),
        );
      case 'dev':
        if (args.isNotEmpty && args.first.toLowerCase().startsWith('tap')) {
          throw FormatException(tr('内置 OpenVPN 仅支持 TUN 模式（dev tun），不支持 TAP 模式'));
        }
      case 'remote':
        if (remote.isEmpty && args.isNotEmpty) {
          remote = args[0];
          if (args.length >= 2) {
            final p = int.tryParse(args[1]);
            if (p != null && p > 0 && p <= 65535) port = p;
          }
          if (args.length >= 3) {
            remoteProto = _normalizeProto(args[2]);
          }
        }
      case 'port' || 'rport':
        if (port == null && args.isNotEmpty) {
          final p = int.tryParse(args[0]);
          if (p != null && p > 0 && p <= 65535) port = p;
        }
      case 'proto':
        if (args.isNotEmpty) {
          if (inConnection) {
            remoteProto ??= _normalizeProto(args[0]);
          } else {
            globalProto = _normalizeProto(args[0]);
          }
        }
      case 'cipher':
        if (cipher.isEmpty && args.isNotEmpty) {
          cipher = _normalizeCipher(args[0]);
        }
      case 'data-ciphers':
        if (args.isNotEmpty) {
          final list = [
            for (final c in args[0].split(':'))
              if (openVpnSupportedCiphers.contains(_normalizeCipher(c)))
                _normalizeCipher(c),
          ];
          if (list.isNotEmpty) {
            dataCiphers = list;
            if (cipher.isEmpty) cipher = list.first;
          }
        }
      case 'data-ciphers-fallback':
        if (args.isNotEmpty) {
          final norm = _normalizeCipher(args[0]);
          if (openVpnSupportedCiphers.contains(norm)) fallbackCipher = norm;
        }
      case 'auth':
        if (args.isNotEmpty) auth = args[0].toUpperCase();
      case 'key-direction':
        if (args.isNotEmpty && (args[0] == '0' || args[0] == '1')) {
          keyDirection = args[0];
        }
      case 'auth-user-pass':
        needsUserPass = true;
      case 'comp-lzo':
        compLzo = args.isEmpty ? 'adaptive' : args[0].toLowerCase();
      case 'compress':
        if (args.isNotEmpty && args[0].toLowerCase().contains('lzo')) {
          compLzo = 'yes';
        }
      case 'tun-mtu' || 'mtu':
        if (args.isNotEmpty) {
          final v = int.tryParse(args[0]);
          if (v != null && v >= 576 && v <= 9000) mtu = v;
        }
      case 'dhcp-option':
        if (args.length >= 2 && args[0].toUpperCase() == 'DNS') {
          final ip = args[1].trim();
          if (ip.isNotEmpty && !dns.contains(ip)) dns.add(ip);
        }
      case 'ca' || 'cert' || 'key' || 'tls-auth' || 'tls-crypt' || 'tls-crypt-v2':
        if (args.isNotEmpty && args[0] != '[inline]') {
          if (dir == 'tls-auth' && args.length >= 2 && (args[1] == '0' || args[1] == '1')) {
            keyDirection = args[1];
          }
          throw FormatException(
            tr('请将 {0} 证书内容内联写入 .ovpn（<{0}>...</{0}>），不支持引用外部文件路径', [dir]),
          );
        }
        if (dir == 'tls-auth' && args.length >= 2 && (args[1] == '0' || args[1] == '1')) {
          keyDirection = args[1];
        }
    }
  }

  if (activeTag != null) {
    throw FormatException(tr('.ovpn 内联标签 <{0}> 未闭合', [activeTag]));
  }
  if (inConnection) {
    throw FormatException(tr('.ovpn 内联标签 <{0}> 未闭合', ['connection']));
  }
  if (remote.isEmpty) {
    throw FormatException(tr('.ovpn 缺少 remote 服务器地址'));
  }
  port ??= 1194;
  final proto = remoteProto ?? globalProto ?? 'udp';
  if (cipher.isEmpty) {
    cipher = 'AES-256-GCM';
    if (dataCiphers.isEmpty) {
      // OpenVPN 2.6 default negotiation list so AES-128-GCM-only servers succeed.
      dataCiphers = const ['AES-256-GCM', 'AES-128-GCM', 'CHACHA20-POLY1305'];
    }
  } else if (!openVpnSupportedCiphers.contains(cipher)) {
    throw FormatException(tr('内置 OpenVPN 不支持加密算法：{0}', [cipher]));
  } else if (dataCiphers.isEmpty) {
    // Preserve explicit cipher as fallback while allowing modern GCM/ChaCha negotiation.
    dataCiphers = <String>{
      cipher,
      'AES-256-GCM',
      'AES-128-GCM',
      'CHACHA20-POLY1305',
    }.toList();
    if (fallbackCipher.isEmpty) fallbackCipher = cipher;
  }
  if (auth.isEmpty) auth = 'SHA256';
  if (!openVpnSupportedAuths.contains(auth)) {
    throw FormatException(tr('内置 OpenVPN 不支持摘要算法：{0}', [auth]));
  }
  if (ca.isEmpty || !looksLikePem(ca)) {
    throw FormatException(tr('.ovpn 缺少有效的内联 <ca> PEM 证书'));
  }
  final controlKeys = [
    if (tlsAuth.isNotEmpty) 'tls-auth',
    if (tlsCrypt.isNotEmpty) 'tls-crypt',
    if (tlsCryptV2.isNotEmpty) 'tls-crypt-v2',
  ];
  if (controlKeys.length > 1) {
    throw FormatException(
      tr('tls-auth、tls-crypt 和 tls-crypt-v2 不能同时设置（当前包含：{0}）', [controlKeys.join(' / ')]),
    );
  }
  final controlKeyError = openVpnControlKeyProblem(
    controlKeys.isEmpty ? '' : controlKeys.single,
    tlsAuth.isNotEmpty ? tlsAuth : (tlsCrypt.isNotEmpty ? tlsCrypt : tlsCryptV2),
  );
  if (controlKeyError != null) throw FormatException(controlKeyError);
  final hasPartialCert = cert.isNotEmpty != key.isNotEmpty;
  if (hasPartialCert) {
    throw FormatException(tr('客户端证书（cert）和私钥（key）必须同时提供'));
  }
  if (cert.isNotEmpty && (!looksLikePem(cert) || !looksLikePem(key))) {
    throw FormatException(tr('内联 <cert> 或 <key> 不是有效的 PEM 格式'));
  }
  final hasCertAuth = cert.isNotEmpty && key.isNotEmpty;
  final hasUserPass = username.isNotEmpty;
  if (!hasCertAuth && !hasUserPass && !needsUserPass) {
    throw FormatException(tr('.ovpn 缺少认证信息（需要内联 cert/key 或 auth-user-pass）'));
  }

  final name = (fallbackName != null && fallbackName.trim().isNotEmpty)
      ? fallbackName.trim()
      : 'OpenVPN ($remote)';

  return <String, Object?>{
    'name': name,
    'type': 'openvpn',
    'server': remote,
    'port': port,
    'proto': proto,
    'cipher': cipher,
    if (dataCiphers.isNotEmpty) 'data-ciphers': dataCiphers,
    if (fallbackCipher.isNotEmpty) 'data-ciphers-fallback': fallbackCipher,
    'auth': auth,
    if (compLzo.isNotEmpty) 'comp-lzo': compLzo,
    'ca': ca,
    if (cert.isNotEmpty) 'cert': cert,
    if (key.isNotEmpty) 'key': key,
    if (tlsAuth.isNotEmpty) 'tls-auth': tlsAuth,
    if (tlsAuth.isNotEmpty && keyDirection.isNotEmpty) 'key-direction': keyDirection,
    if (tlsCrypt.isNotEmpty) 'tls-crypt': tlsCrypt,
    if (tlsCryptV2.isNotEmpty) 'tls-crypt-v2': tlsCryptV2,
    if (username.isNotEmpty) 'username': username,
    if (password.isNotEmpty) 'password': password,
    'mtu': ?mtu,
    // Only override DNS when the profile explicitly declares dhcp-option DNS,
    // so server-pushed intranet DNS keeps working when omitted.
    if (dns.isNotEmpty) ...{
      'remote-dns-resolve': true,
      'dns': dns,
    },
    'udp': true,
  };
}

String _normalizeProto(String raw) {
  final s = raw.trim().toLowerCase();
  if (s.startsWith('tcp')) return 'tcp';
  return 'udp';
}

String _normalizeCipher(String raw) {
  final up = raw.trim().toUpperCase();
  if (up == 'AES-CBC') return 'AES-128-CBC';
  return up;
}

List<String> _tokenizeOvpnLine(String line) {
  final out = <String>[];
  final buf = StringBuffer();
  var inQuote = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') {
      inQuote = !inQuote;
      continue;
    }
    if (!inQuote && (ch == '#' || ch == ';')) break;
    if (!inQuote && (ch == ' ' || ch == '\t')) {
      if (buf.isNotEmpty) {
        out.add(buf.toString());
        buf.clear();
      }
      continue;
    }
    buf.write(ch);
  }
  if (buf.isNotEmpty) out.add(buf.toString());
  return out;
}
