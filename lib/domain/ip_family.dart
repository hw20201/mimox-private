import 'dart:io' show InternetAddress, InternetAddressType;

/// docs/M3.2.md R5: whether a node connects over IPv4 or IPv6.
enum IpFamily { v4, v6, dual, domain }

/// From the node's `ip-version`, else from `server` when it is an IP literal.
/// A domain stays [IpFamily.domain]: no DNS lookup is made for a label.
IpFamily? ipFamilyOf(Map<String, Object?> spec) {
  switch (spec['ip-version']) {
    case 'ipv4' || 'ipv4-prefer':
      return IpFamily.v4;
    case 'ipv6' || 'ipv6-prefer':
      return IpFamily.v6;
    case 'dual':
      return IpFamily.dual;
  }
  var server = spec['server'];
  if (server is! String || server.isEmpty) return null;
  if (server.startsWith('[') && server.endsWith(']')) server = server.substring(1, server.length - 1);
  final ip = InternetAddress.tryParse(server);
  if (ip == null) return IpFamily.domain;
  return ip.type == InternetAddressType.IPv6 ? IpFamily.v6 : IpFamily.v4;
}

String ipFamilyLabel(IpFamily f) => switch (f) {
      IpFamily.v4 => 'v4',
      IpFamily.v6 => 'v6',
      IpFamily.dual => 'v4/v6',
      IpFamily.domain => 'DNS',
    };
