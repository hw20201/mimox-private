import '../l10n/l10n.dart';
import 'share_link.dart' show ProxyMap;

/// A node's own front proxy (前置代理): an HTTP or SOCKS5 proxy the node's
/// connection to its server goes through. Stored inside the node's mihomo
/// map under this app-owned key; the generator turns it into a separate
/// proxy and points the node's `dialer-proxy` at it, so it works for a
/// single node (自建节点 run on its own) and survives renames.
///
/// mihomo v1.19.34: `dialer-proxy` (adapter/outbound/base.go) chains any
/// outbound; Xray outbounds run in the plugin and cannot be chained to a
/// mihomo proxy, so a node with a front always runs on mihomo.
const nodeFrontKey = 'x-mimox-front';

const frontTypes = ['http', 'socks5'];

/// True when [spec] goes through another proxy ([nodeFrontKey] or a
/// `dialer-proxy` reference).
bool hasFrontProxy(Map<String, Object?> spec) =>
    spec[nodeFrontKey] is Map || '${spec['dialer-proxy'] ?? ''}'.trim().isNotEmpty;

/// Why [raw] is not a usable front proxy, or null.
String? frontProblem(Object? raw) {
  if (raw is! Map) return tr('前置代理的格式不对');
  final type = '${raw['type'] ?? ''}';
  if (!frontTypes.contains(type)) return tr('前置代理类型只能是 HTTP 或 SOCKS5');
  if ('${raw['server'] ?? ''}'.trim().isEmpty) return tr('请填写前置代理的服务器地址');
  final port = raw['port'] is int ? raw['port'] as int : int.tryParse('${raw['port'] ?? ''}');
  if (port == null || port <= 0 || port > 65535) return tr('前置代理的端口要在 1–65535 之间');
  if (raw['tls'] == true && type != 'http') return tr('只有 HTTP 前置代理可以启用 TLS');
  return null;
}

/// The mihomo proxy for a front proxy [raw] (already checked by
/// [frontProblem]) named [name].
ProxyMap frontProxyMap(Map raw, String name) {
  final type = '${raw['type']}';
  final user = '${raw['username'] ?? ''}';
  final pass = '${raw['password'] ?? ''}';
  return {
    'name': name,
    'type': type,
    'server': '${raw['server']}'.trim(),
    'port': raw['port'] is int ? raw['port'] : int.parse('${raw['port']}'),
    if (user.isNotEmpty) 'username': user,
    if (pass.isNotEmpty) 'password': pass,
    if (type == 'http' && raw['tls'] == true) 'tls': true,
    if (type == 'http' && raw['tls'] == true && raw['skip-cert-verify'] == true) 'skip-cert-verify': true,
    if (type == 'socks5') 'udp': true,
  };
}
