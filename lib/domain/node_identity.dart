import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'share_link.dart';

/// Node fingerprints (SPEC §3.5).
///
/// * core = what identifies "the same machine and account":
///   type + server + port + primary credential.
/// * full = core + every transport / security parameter, so two entries that
///   differ only by WS path (same server, port and UUID) are told apart.
class NodeFingerprint {
  const NodeFingerprint(this.core, this.full);
  final String core;
  final String full;
}

NodeFingerprint fingerprint(ProxyMap p) {
  final type = p['type']?.toString() ?? '';
  final core = <String, Object?>{
    'type': type,
    'server': p['server']?.toString().toLowerCase(),
    'port': p['port']?.toString(),
    'cred': _credential(type, p),
  };
  final full = <String, Object?>{
    ...core,
    for (final k in _transportKeys)
      if (p[k] != null) k: p[k],
    if (type == 'nowhere') ..._nowhereTransport(p),
  };
  return NodeFingerprint(_hash(core), _hash(full));
}

Object? _credential(String type, ProxyMap p) => switch (type) {
      'vless' || 'vmess' => p['uuid'],
      'tuic' => p['uuid'] ?? p['token'],
      'wireguard' => p['public-key'],
      'openvpn' => '${p['proto'] ?? 'udp'}:${p['username'] ?? ''}:${p['cert'] ?? ''}',
      'socks5' || 'http' => '${p['username'] ?? ''}:${p['password'] ?? ''}',
      _ => p['password'],
    };

/// Parameters that make two otherwise identical entries different nodes.
const _transportKeys = [
  'network', 'ws-opts', 'grpc-opts', 'h2-opts', 'http-opts', 'xhttp-opts',
  'tls', 'servername', 'sni', 'alpn', 'flow', 'encryption', 'reality-opts',
  'cipher', 'plugin', 'plugin-opts', 'obfs', 'obfs-password', 'ports',
  'ip', 'ipv6', 'peers', 'reserved', 'dialer-proxy',
  'proto', 'auth', 'comp-lzo', 'key-direction', 'amnezia-wg-option',
];

// Keep imported defaults equal to an equivalent raw YAML node. An empty prelude
// inherits the environment and must stay distinct from an explicit fade policy.
Map<String, Object?> _nowhereTransport(ProxyMap p) {
  final network = p['network']?.toString().toLowerCase() ?? '';
  final sni = p['sni']?.toString() ?? '';
  return {
    'network': network.isEmpty ? 'tcp' : network,
    'udp': _nowhereBool(p['udp'], fallback: false),
    'morph': _nowhereBool(p['morph'], fallback: true),
    'grade': p['grade'] ?? 'full',
    'cipher': p['cipher'] ?? 'chacha',
    'sni': sni == 'none' ? '' : sni.toLowerCase(),
    'pin': p['pin'] ?? '',
    for (final field in ['tcp-prelude', 'udp-prelude']) field: p[field] ?? '',
    for (final field in ['handshake-timeout', 'setup-timeout'])
      field: int.tryParse(p[field]?.toString() ?? '') ?? p[field] ?? 0,
  };
}

Object? _nowhereBool(Object? value, {required bool fallback}) => switch (value) {
  null => fallback,
  true || 1 || 'true' || '1' => true,
  false || 0 || 'false' || '0' => false,
  _ => value,
};

String _hash(Map<String, Object?> m) => sha256.convert(utf8.encode(canonicalJson(m))).toString();

/// JSON with map keys sorted at every level, so equal maps hash equally.
String canonicalJson(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => k.toString()).toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalJson(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(canonicalJson).join(',')}]';
  return jsonEncode(v);
}

// ============================================================ update plan

/// A node already stored for this subscription.
class StoredNode {
  const StoredNode({
    required this.id,
    required this.type,
    required this.upstreamName,
    required this.fp,
    required this.hasUserData,
    this.upstreamId,
  });

  final int id;
  final String type;
  final String upstreamName;
  final String? upstreamId;
  final NodeFingerprint fp;

  /// user_patch, remark, favorite, or referenced by a selection / group addition.
  final bool hasUserData;
}

enum MatchStep { upstreamId, fullFingerprint, name, coreFingerprint }

class UpdatePlan {
  /// incoming index → stored node id, with the step that decided it.
  final Map<int, (int, MatchStep)> matched = {};

  /// incoming indices to insert as new nodes.
  final List<int> inserts = [];

  /// stored ids without user data that disappeared: delete.
  final List<int> deletes = [];

  /// stored ids with user data that disappeared: keep, mark stale.
  final List<int> stale = [];

  /// subset of [stale] that was ambiguous (not simply gone): ask the user.
  final Set<int> needsReview = {};

  /// incoming indices dropped as exact duplicates of an earlier entry.
  final List<int> duplicates = [];
}

/// Plans a subscription update (SPEC §3.5). Pure function; the caller applies
/// the plan inside one transaction.
///
/// Each step only matches keys that are unique on BOTH sides among the nodes
/// still unmatched; anything else falls through, and whatever is left at the
/// end is never given someone else's user data.
UpdatePlan planUpdate(List<StoredNode> old, List<ProxyMap> incoming, {String? Function(ProxyMap)? upstreamIdOf}) {
  final plan = UpdatePlan();

  // Incoming exact duplicates (same name and same full fingerprint): keep the first.
  final fps = [for (final p in incoming) fingerprint(p)];
  final seen = <String>{};
  final candidates = <int>[];
  for (var i = 0; i < incoming.length; i++) {
    final key = '${fps[i].full}\u0000${incoming[i]['name']}';
    if (seen.add(key)) {
      candidates.add(i);
    } else {
      plan.duplicates.add(i);
    }
  }

  final oldLeft = {for (final o in old) o.id: o};
  final newLeft = {for (final i in candidates) i};
  final ambiguousOld = <int>{};

  void step(MatchStep s, String? Function(StoredNode) oldKey, String? Function(int) newKey) {
    final oldBy = <String, List<int>>{};
    for (final o in oldLeft.values) {
      final k = oldKey(o);
      if (k != null) (oldBy[k] ??= []).add(o.id);
    }
    final newBy = <String, List<int>>{};
    for (final i in newLeft) {
      final k = newKey(i);
      if (k != null) (newBy[k] ??= []).add(i);
    }
    for (final e in oldBy.entries) {
      final news = newBy[e.key];
      if (news == null) continue;
      if (e.value.length == 1 && news.length == 1) {
        plan.matched[news.single] = (e.value.single, s);
        oldLeft.remove(e.value.single);
        newLeft.remove(news.single);
      } else {
        ambiguousOld.addAll(e.value);
      }
    }
  }

  if (upstreamIdOf != null) {
    step(MatchStep.upstreamId, (o) => o.upstreamId, (i) => upstreamIdOf(incoming[i]));
  }
  step(MatchStep.fullFingerprint, (o) => o.fp.full, (i) => fps[i].full);
  step(MatchStep.name, (o) => '${o.type}\u0000${o.upstreamName}',
      (i) => '${incoming[i]['type']}\u0000${incoming[i]['name']}');
  step(MatchStep.coreFingerprint, (o) => o.fp.core, (i) => fps[i].core);

  for (final o in oldLeft.values) {
    if (!o.hasUserData) {
      plan.deletes.add(o.id);
    } else {
      plan.stale.add(o.id);
      if (ambiguousOld.contains(o.id)) plan.needsReview.add(o.id);
    }
  }
  plan.inserts.addAll(newLeft.toList()..sort());
  return plan;
}
