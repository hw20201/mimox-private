import 'dart:io' show InternetAddress;

import 'util/link_url.dart';

final _nowhereKey = RegExp(r'^[0-9a-f]{32}$');
final _nowherePin = RegExp(r'^[0-9a-f]{64}$');
const _preludeFields = ['tcp-prelude', 'udp-prelude'];
const _timeoutFields = ['handshake-timeout', 'setup-timeout'];

/// Returns a safe validation message, without credentials, or null when valid.
/// Missing UDP follows Concord's YAML default (false); links default to true.
String? nowhereConfigProblem(Map<String, Object?> p) {
  final server = p['server'];
  if (server is! String ||
      server.contains('%') ||
      (InternetAddress.tryParse(server) == null && !_validDns(server))) {
    return 'Nowhere requires a server hostname or IP address';
  }
  final port = _integer(p['port']);
  if (port == null || port < 1 || port > 65535) {
    return 'Nowhere port must be between 1 and 65535';
  }
  final password = p['password'];
  if (password is! String || !_nowhereKey.hasMatch(password)) {
    return 'Nowhere password must be exactly 32 lowercase hexadecimal characters';
  }
  final network = p['network']?.toString().toLowerCase() ?? '';
  if (network.isNotEmpty && network != 'tcp' && network != 'udp') {
    return 'Nowhere network must be tcp or udp';
  }
  for (final field in ['morph', 'udp']) {
    if (p[field] != null && _boolean(p[field]) == null) {
      return 'Nowhere $field must be a boolean';
    }
  }
  if (p['grade'] != null && !const {'full', 'core'}.contains(p['grade'])) {
    return 'Nowhere grade must be full or core';
  }
  if (p['cipher'] != null && !const {'chacha', 'aes'}.contains(p['cipher'])) {
    return 'Nowhere cipher must be chacha or aes';
  }
  final sni = p['sni'];
  if (sni != null && (sni is! String || !_validSni(sni))) {
    return 'Nowhere SNI must be an ASCII DNS name of at most 253 bytes';
  }
  final pin = p['pin'];
  if (pin != null &&
      (pin is! String || (pin.isNotEmpty && !_nowherePin.hasMatch(pin)))) {
    return 'Nowhere pin must be 64 lowercase hexadecimal characters';
  }
  for (final field in _preludeFields) {
    if (p[field] != null &&
        !const {'', 'fade', 'full8', 'low7'}.contains(p[field])) {
      return 'Nowhere $field must be fade, full8 or low7';
    }
  }
  for (final field in _timeoutFields) {
    if (p[field] == null) continue;
    final value = _integer(p[field]);
    if (value == null || value < 0 || value > 300000) {
      return 'Nowhere $field must be between 0 and 300000 milliseconds';
    }
  }
  if (p['tls'] != null && _boolean(p['tls']) != true) {
    return 'Nowhere TLS is always enabled';
  }
  if ((p['skip-cert-verify'] != null &&
          _boolean(p['skip-cert-verify']) != false) ||
      (p['client-fingerprint']?.toString().isNotEmpty ?? false) ||
      p['alpn'] != null ||
      p['reality-opts'] != null ||
      p['ech-opts'] != null) {
    return 'Nowhere does not support generic TLS, REALITY or ECH overrides';
  }
  if (p['dialer-proxy']?.toString().isNotEmpty ?? false) {
    return 'Nowhere does not support a dialer-proxy';
  }
  return null;
}

/// Parses the canonical Nowhere URL plus lossless application extensions for
/// target UDP, preludes and millisecond timeouts. Throws a safe FormatException.
Map<String, Object?> parseNowhereLink(String line) {
  final text = line.trim();
  final LinkUrl link;
  try {
    // LinkUrl deliberately tolerates bad percent escapes for older protocols.
    // These options affect authentication and wire compatibility, so be strict.
    Uri.decodeComponent(text);
    Uri.parse(text);
    link = LinkUrl.parse(text);
  } on FormatException {
    throw const FormatException('invalid Nowhere link or percent encoding');
  } on ArgumentError {
    throw const FormatException('invalid Nowhere link or percent encoding');
  }
  if (link.scheme != 'nowhere') {
    throw const FormatException('not a Nowhere link');
  }
  if (link.password != null || link.path.isNotEmpty) {
    throw const FormatException(
      'Nowhere links require a key without a password segment or path',
    );
  }
  final authority = text
      .substring(text.indexOf('://') + 3)
      .split(RegExp(r'[/?#]'))
      .first;
  final hostPort = authority.substring(authority.lastIndexOf('@') + 1);
  if (!hostPort.startsWith('[') && ':'.allMatches(hostPort).length > 1) {
    throw const FormatException('Nowhere IPv6 hosts must be bracketed');
  }
  final query = link.query;
  for (final field in [
    'tls',
    'insecure',
    'skip-cert-verify',
    'client-fingerprint',
    'alpn',
    'reality-opts',
    'ech-opts',
    'dialer-proxy',
  ]) {
    if (query.containsKey(field)) {
      throw const FormatException(
        'Nowhere links do not support generic TLS or dialer overrides',
      );
    }
  }
  final p = <String, Object?>{
    'name': link.fragment.isNotEmpty
        ? link.fragment
        : '${hostForUrl(link.host)}:${link.port ?? ''}',
    'type': 'nowhere',
    'server': link.host,
    'port': link.port,
    'password': link.userInfo,
    'network': query['net'] ?? 'tcp',
    'udp': _linkFlag(query, 'udp', fallback: true),
    'morph': _linkFlag(query, 'morph', fallback: true),
    'grade': query['grade'] ?? 'full',
    'cipher': query['cipher'] ?? 'chacha',
    for (final field in ['sni', 'pin', ..._preludeFields])
      if (query.containsKey(field)) field: query[field],
  };
  if (p['network'] != 'tcp' && p['network'] != 'udp') {
    throw const FormatException('Nowhere net must be tcp or udp');
  }
  for (final field in _timeoutFields) {
    if (!query.containsKey(field)) continue;
    final value = _integer(query[field]);
    if (value == null) {
      throw FormatException(
        'Nowhere $field must be an integer number of milliseconds',
      );
    }
    p[field] = value;
  }
  final problem = nowhereConfigProblem(p);
  if (problem != null) throw FormatException(problem);
  return p;
}

/// Exports a validated config, recording every represented field in [used].
/// UDP is explicit because omitted YAML UDP is false while a link defaults true.
String exportNowhereLink(Map<String, Object?> p, Set<String> used) {
  final problem = nowhereConfigProblem(p);
  if (problem != null) throw FormatException(problem);
  used.addAll({
    'name',
    'type',
    'server',
    'port',
    'password',
    'network',
    'udp',
    'morph',
    'grade',
    'cipher',
    'sni',
    'pin',
    ..._preludeFields,
    ..._timeoutFields,
  });
  final network = p['network']?.toString().toLowerCase();
  final query = buildQuery({
    'net': network == null || network.isEmpty ? 'tcp' : network,
    'morph': (_boolean(p['morph']) ?? true) ? '1' : '0',
    'grade': p['grade']?.toString() ?? 'full',
    'cipher': p['cipher']?.toString() ?? 'chacha',
    'udp': (_boolean(p['udp']) ?? false) ? '1' : '0',
    for (final field in ['sni', 'pin', ..._preludeFields])
      field: p[field]?.toString(),
    for (final field in _timeoutFields)
      if (p[field] != null) field: _integer(p[field]).toString(),
  });
  final host = hostForUrl(p['server'] as String);
  final name = Uri.encodeComponent(p['name']?.toString() ?? '');
  return 'nowhere://${p['password']}@$host:${_integer(p['port'])}?$query#$name';
}

bool _linkFlag(
  Map<String, String> query,
  String field, {
  required bool fallback,
}) {
  final value = query[field];
  if (value == null) return fallback;
  if (value == '1') return true;
  if (value == '0') return false;
  throw FormatException('Nowhere $field must be 0 or 1');
}

int? _integer(Object? value) {
  if (value is int) return value;
  if (value is String && RegExp(r'^[0-9]+$').hasMatch(value)) {
    return int.tryParse(value);
  }
  return null;
}

bool? _boolean(Object? value) => switch (value) {
  true || 1 || 'true' || '1' => true,
  false || 0 || 'false' || '0' => false,
  _ => null,
};

bool _validSni(String value) =>
    value.isEmpty ||
    value == 'none' ||
    (InternetAddress.tryParse(value) == null && _validDns(value));

bool _validDns(String value) {
  if (value.isEmpty || value.length > 253) return false;
  final dns = value.endsWith('.')
      ? value.substring(0, value.length - 1)
      : value;
  return dns
      .split('.')
      .every(
        (label) =>
            label.isNotEmpty &&
            label.length <= 63 &&
            RegExp(r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?$')
                .hasMatch(label),
      );
}
