import 'package:yaml/yaml.dart';

import 'share_link.dart';
import 'subscription_nodes.dart';
import '../l10n/l10n.dart';

/// A Clash / mihomo YAML document split into the layers the model stores
/// (SPEC §5.3): proxies → nodes, proxy-groups → groups, rules, providers, and
/// everything else kept verbatim in [extra] (SPEC §3.1 lossless round trip).
class ClashProfile {
  ClashProfile({
    required this.proxies,
    required this.groups,
    required this.rules,
    required this.proxyProviders,
    required this.ruleProviders,
    required this.extra,
    this.warnings = const [],
  });

  final List<ProxyMap> proxies;
  final List<Map<String, Object?>> groups;
  final List<String> rules;
  final Map<String, Map<String, Object?>> proxyProviders;
  final Map<String, Map<String, Object?>> ruleProviders;

  /// Top-level keys the model does not interpret (dns, sniffer, hosts, ...).
  final Map<String, Object?> extra;

  /// Non-fatal notes for the import preview (e.g. relay converted).
  final List<String> warnings;

  bool get isProviderOnly => proxies.isEmpty && proxyProviders.isNotEmpty;
}

const _modelledKeys = {'proxies', 'proxy-groups', 'rules', 'proxy-providers', 'rule-providers'};

/// Converts parsed YAML (YamlMap/YamlList/scalars) into plain Dart collections,
/// keeping key order.
Object? plain(Object? node) {
  if (node is YamlMap) {
    return <String, Object?>{for (final e in node.entries) e.key.toString(): plain(e.value)};
  }
  if (node is Map) {
    return <String, Object?>{for (final e in node.entries) e.key.toString(): plain(e.value)};
  }
  if (node is YamlList || node is List) {
    return [for (final v in node as List) plain(v)];
  }
  return node;
}

/// Returns the YAML document as a map, or null if it is not a YAML mapping.
Map<String, Object?>? tryLoadYamlMap(String text) {
  try {
    final doc = loadYaml(text);
    final p = plain(doc);
    return p is Map<String, Object?> ? p : null;
  } on YamlException {
    return null;
  } on ArgumentError {
    return null;
  }
}

bool looksLikeClash(Map<String, Object?> m) => m['proxies'] is List || m['proxy-providers'] is Map;

/// Parses a Clash / mihomo YAML document. Throws [FormatException] when it is
/// not one, or when it contains something we cannot convert faithfully.
ClashProfile parseClashProfile(String text) {
  final m = tryLoadYamlMap(text);
  if (m == null || !looksLikeClash(m)) {
    throw const FormatException('not a Clash/mihomo YAML config (no proxies or proxy-providers)');
  }
  return clashProfileFromMap(m);
}

ClashProfile clashProfileFromMap(Map<String, Object?> m, {bool nodesOnly = false}) {
  final warnings = <String>[];
  if (nodesOnly) {
    // 机场策略在解析前丢弃，避免 relay 转换和无效组影响正常节点。
    m = {'proxies': m['proxies'], if (m['proxy-providers'] != null) 'proxy-providers': m['proxy-providers']};
  }
  for (final key in const ['proxies', 'proxy-groups', 'rules']) {
    if (m[key] != null && m[key] is! List) {
      throw FormatException('$key is not a list');
    }
  }

  final proxies = <ProxyMap>[];
  final seenNames = <String>{};
  for (final (i, p) in ((m['proxies'] as List?) ?? const []).indexed) {
    if (p is! Map<String, Object?>) {
      throw FormatException('proxies[$i] is not a mapping');
    }
    final name = p['name'];
    if (nodesOnly && isSubscriptionInfoName(name)) continue;
    if (name is! String || name.isEmpty) throw FormatException('proxies[$i] has no name');
    if (p['type'] is! String) throw FormatException('proxy "$name" has no type');
    if (!seenNames.add(name)) {
      throw FormatException('duplicate proxy name "$name"');
    }
    proxies.add(Map<String, Object?>.of(p));
  }

  final groups = <Map<String, Object?>>[];
  for (final (i, g) in ((m['proxy-groups'] as List?) ?? const []).indexed) {
    if (g is! Map<String, Object?>) throw FormatException('proxy-groups[$i] is not a mapping');
    if (g['name'] is! String) throw FormatException('proxy-groups[$i] has no name');
    groups.add(Map<String, Object?>.of(g));
  }

  final rules = [for (final r in (m['rules'] as List?) ?? const []) r.toString()];

  Map<String, Map<String, Object?>> providers(String key) {
    final raw = m[key];
    if (raw == null) return {};
    if (raw is! Map<String, Object?>) throw FormatException('$key is not a mapping');
    return {
      for (final e in raw.entries)
        if (e.value is Map<String, Object?>) e.key: Map<String, Object?>.of(e.value as Map<String, Object?>),
    };
  }

  final profile = ClashProfile(
    proxies: proxies,
    groups: groups,
    rules: rules,
    proxyProviders: {
      for (final e in providers('proxy-providers').entries)
        e.key: nodesOnly ? subscriptionProxyProvider(e.value) : e.value,
    },
    ruleProviders: providers('rule-providers'),
    extra: {for (final e in m.entries) if (!_modelledKeys.contains(e.key)) e.key: e.value},
    warnings: warnings,
  );
  convertRelayGroups(profile);
  return profile;
}

/// mihomo has deprecated `type: relay` and new versions refuse to start with
/// it (SPEC §3.9 ⑤). A relay group [A, B, C] becomes chained copies
/// "G » B" (dialer-proxy A) and "G » C" (dialer-proxy "G » B"); G itself turns
/// into a select group holding only the last copy, so rules that target G
/// keep working and the original A/B/C are left untouched for other groups.
void convertRelayGroups(ClashProfile p) {
  final proxyByName = {for (final x in p.proxies) x['name'] as String: x};
  final taken = {for (final x in [...p.proxies, ...p.groups]) '${x['name']}'};
  for (final g in p.groups) {
    if (g['type'] != 'relay') continue;
    final name = g['name'] as String;
    final members = [for (final x in (g['proxies'] as List?) ?? const []) x.toString()];
    if (members.length < 2) {
      throw FormatException('relay group "$name" needs at least two members');
    }
    String prev = members.first; // first hop may be a proxy or a group
    for (final hop in members.skip(1)) {
      final src = proxyByName[hop];
      if (src == null) {
        throw FormatException(
            'relay group "$name": "$hop" is a group or provider, which cannot be chained with dialer-proxy');
      }
      final baseName = '$name » $hop';
      var copyName = baseName;
      for (var i = 2; !taken.add(copyName); i++) {
        copyName = '$baseName ($i)';
      }
      final copy = Map<String, Object?>.of(src)
        ..['name'] = copyName
        ..['dialer-proxy'] = prev;
      p.proxies.add(copy);
      proxyByName[copyName] = copy;
      prev = copyName;
    }
    g
      ..['type'] = 'select'
      ..['proxies'] = [prev]
      ..remove('use');
    p.warnings.add(tr('策略组「{0}」原为 relay（mihomo 已弃用），已转换为 dialer-proxy 链：{1}', [name, members.join(' → ')]));
  }
}
