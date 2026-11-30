import 'dart:convert';

import '../l10n/l10n.dart';
import 'share_link.dart';
import 'xray.dart' show XrayEndpoint;

const openVpnSupportedCiphers = [
  'AES-256-GCM',
  'AES-128-GCM',
  'AES-192-GCM',
  'AES-256-CBC',
  'AES-128-CBC',
  'AES-192-CBC',
];

const openVpnSupportedAuths = ['SHA256', 'SHA512', 'SHA1'];

bool isOpenVpnNode(ProxyMap spec) =>
    '${spec['type'] ?? ''}'.toLowerCase() == 'openvpn';

/// True when [text] looks like an OpenVPN `.ovpn` client profile.
bool looksLikeOvpn(String text) {
  final hasRemote =
      RegExp(r'^\s*remote\s+\S+', caseSensitive: false, multiLine: true)
          .hasMatch(text);
  if (!hasRemote) return false;
  return RegExp(
    r'^\s*(?:client\b|dev\s+(?:tun|tap)|proto\s+(?:udp|tcp)|<ca>|cipher\s+|data-ciphers\s+|auth-user-pass\b)',
    caseSensitive: false,
    multiLine: true,
  ).hasMatch(text);
}

/// Parses a standard `.ovpn` profile into a MimoX `type: openvpn` proxy map
/// backed by the in-process Go userspace OpenVPN bridge (`core/ovpnplug`).
ProxyMap parseOvpn(String text, {String? fallbackName}) {
  String remote = '';
  int? port;
  String proto = 'udp';
  String cipher = '';
  String auth = '';
  String compress = '';
  String username = '';
  String password = '';
  String ca = '';
  String cert = '';
  String key = '';
  bool needsUserPass = false;

  String? activeTag;
  final tagBuf = StringBuffer();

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
          case 'auth-user-pass':
            final creds = const LineSplitter()
                .convert(content)
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList();
            if (creds.isNotEmpty) username = creds[0];
            if (creds.length >= 2) password = creds[1];
          case 'tls-auth' || 'tls-crypt' || 'tls-crypt-v2':
            throw FormatException(
              tr('内置用户态 OpenVPN 引擎暂不支持 {0} 预共享控制密钥', [activeTag]),
            );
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

    final openTag = RegExp(r'^<([a-z0-9_-]+)>$', caseSensitive: false)
        .firstMatch(trimmed);
    if (openTag != null) {
      activeTag = openTag.group(1)!.toLowerCase();
      tagBuf.clear();
      continue;
    }

    final tokens = _tokenizeOvpnLine(trimmed);
    if (tokens.isEmpty) continue;
    final dir = tokens.first.toLowerCase();
    final args = tokens.skip(1).toList();

    switch (dir) {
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
            proto = _normalizeProto(args[2]);
          }
        }
      case 'port':
        if (port == null && args.isNotEmpty) {
          final p = int.tryParse(args[0]);
          if (p != null && p > 0 && p <= 65535) port = p;
        }
      case 'proto':
        if (args.isNotEmpty) {
          proto = _normalizeProto(args[0]);
        }
      case 'cipher':
        if (cipher.isEmpty && args.isNotEmpty) {
          cipher = args[0].toUpperCase();
        }
      case 'data-ciphers':
        if (cipher.isEmpty && args.isNotEmpty) {
          for (final cand in args[0].split(':')) {
            final up = cand.trim().toUpperCase();
            if (openVpnSupportedCiphers.contains(up)) {
              cipher = up;
              break;
            }
          }
        }
      case 'auth':
        if (args.isNotEmpty) {
          auth = args[0].toUpperCase();
        }
      case 'auth-user-pass':
        needsUserPass = true;
      case 'compress':
        final v = args.isEmpty ? '' : args[0].toLowerCase();
        if (v.isEmpty || v == 'stub' || v == 'stub-v2') {
          compress = 'stub';
        } else {
          throw FormatException(tr('内置 OpenVPN 暂不支持压缩算法：{0}', [args[0]]));
        }
      case 'comp-lzo':
        final v = args.isEmpty ? 'yes' : args[0].toLowerCase();
        if (v == 'no') {
          compress = 'lzo-no';
        } else {
          throw FormatException(tr('内置 OpenVPN 暂不支持 LZO 压缩（comp-lzo）'));
        }
      case 'tls-auth' || 'tls-crypt' || 'tls-crypt-v2':
        throw FormatException(
          tr('内置用户态 OpenVPN 引擎暂不支持 {0} 预共享控制密钥', [dir]),
        );
      case 'ca' || 'cert' || 'key':
        if (args.isNotEmpty && args[0] != '[inline]') {
          throw FormatException(
            tr('请将 {0} 证书内容内联写入 .ovpn（<{0}>...</{0}>），不支持引用外部文件路径', [dir]),
          );
        }
    }
  }

  if (activeTag != null) {
    throw FormatException(tr('.ovpn 内联标签 <{0}> 未闭合', [activeTag]));
  }
  if (remote.isEmpty) {
    throw FormatException(tr('.ovpn 缺少 remote 服务器地址'));
  }
  port ??= 1194;
  if (cipher.isEmpty) cipher = 'AES-256-GCM';
  if (!openVpnSupportedCiphers.contains(cipher)) {
    throw FormatException(tr('内置 OpenVPN 不支持加密算法：{0}', [cipher]));
  }
  if (auth.isEmpty) auth = 'SHA256';
  if (!openVpnSupportedAuths.contains(auth)) {
    throw FormatException(tr('内置 OpenVPN 不支持摘要算法：{0}', [auth]));
  }

  final hasCertAuth = ca.isNotEmpty && cert.isNotEmpty && key.isNotEmpty;
  final hasUserPass = username.isNotEmpty && password.isNotEmpty;
  if (!hasCertAuth && !hasUserPass && !needsUserPass) {
    throw FormatException(tr('.ovpn 缺少认证信息（需要内联 ca/cert/key 或 auth-user-pass）'));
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
    'auth': auth,
    if (compress.isNotEmpty) 'compress': compress,
    if (username.isNotEmpty) 'username': username,
    if (password.isNotEmpty) 'password': password,
    if (ca.isNotEmpty) 'ca': ca,
    if (cert.isNotEmpty) 'cert': cert,
    if (key.isNotEmpty) 'key': key,
  };
}

String _normalizeProto(String raw) {
  final s = raw.trim().toLowerCase();
  if (s.startsWith('tcp')) return 'tcp';
  return 'udp';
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

/// The mihomo `socks5` proxy entry pointing at the in-process OpenVPN bridge.
ProxyMap openVpnSocksProxy(
  String name,
  XrayEndpoint ep, {
  Object? dialerProxy,
}) =>
    {
      'name': name,
      'type': 'socks5',
      'server': '127.0.0.1',
      'port': ep.port,
      'username': ep.user,
      'password': ep.pass,
      'udp': false,
      'dialer-proxy': ?dialerProxy,
    };

/// Builds the JSON payload placed under `x-mimox-openvpn` for `core/ovpnplug`.
Map<String, Object?> openVpnPluginConfig(
  List<(String name, ProxyMap spec, XrayEndpoint ep)> nodes,
) =>
    {
      'nodes': [
        for (final (name, spec, ep) in nodes)
          {
            'name': name,
            'listen': '127.0.0.1',
            'port': ep.port,
            'socksUser': ep.user,
            'socksPass': ep.pass,
            'remote': '${spec['server'] ?? ''}',
            'remotePort': (spec['port'] as num?)?.toInt() ?? 1194,
            'proto': '${spec['proto'] ?? 'udp'}',
            if ('${spec['username'] ?? ''}'.isNotEmpty)
              'username': '${spec['username']}',
            if ('${spec['password'] ?? ''}'.isNotEmpty)
              'password': '${spec['password']}',
            if ('${spec['ca'] ?? ''}'.isNotEmpty) 'ca': '${spec['ca']}',
            if ('${spec['cert'] ?? ''}'.isNotEmpty) 'cert': '${spec['cert']}',
            if ('${spec['key'] ?? ''}'.isNotEmpty) 'key': '${spec['key']}',
            if ('${spec['cipher'] ?? ''}'.isNotEmpty)
              'cipher': '${spec['cipher']}',
            if ('${spec['auth'] ?? ''}'.isNotEmpty) 'auth': '${spec['auth']}',
            if ('${spec['compress'] ?? ''}'.isNotEmpty)
              'compress': '${spec['compress']}',
          },
      ],
    };
