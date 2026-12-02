import 'dart:convert';

import 'package:yaml/yaml.dart';

import 'clash_profile.dart' show plain;
import '../l10n/l10n.dart';

/// Override layer (SPEC §3.11, §3.9 ④): visual → yaml_merge → script, each
/// kind in priority order. Overrides edit the candidate config map; the
/// managed layer runs afterwards, so they can never change app-owned keys.

enum OverrideKind {
  visual('visual'),
  merge('yaml_merge'),
  script('script');

  const OverrideKind(this.id);
  final String id;
  static OverrideKind byId(String id) => values.firstWhere((k) => k.id == id, orElse: () => merge);
}

class OverrideItem {
  const OverrideItem({
    required this.id,
    required this.name,
    required this.kind,
    required this.content,
    this.priority = 0,
  });
  final int id;
  final String name;
  final OverrideKind kind;
  final String content;
  final int priority;
}

class ScriptOutcome {
  const ScriptOutcome({this.config, this.logs = const [], this.error});
  final Map<String, Object?>? config;
  final List<String> logs;
  final String? error;
}

/// Runs a script in the core's sandbox (core/tools/script.go).
typedef ScriptRunner = Future<ScriptOutcome> Function(String js, Map<String, Object?> config, String profileName);

class OverrideError implements Exception {
  OverrideError(this.item, this.message);
  final OverrideItem item;
  final String message;
  @override
  String toString() => tr('「{0}」：{1}', [item.name, message]);
}

class OverrideResult {
  OverrideResult(this.config);
  Map<String, Object?> config;

  /// console.log output per script override id.
  final logs = <int, List<String>>{};
  final notes = <String>[];
}

/// Applies [items] to [config] in the fixed kind order, then priority.
/// Throws [OverrideError] naming the override that failed.
Future<OverrideResult> applyOverrides(
  Map<String, Object?> config,
  List<OverrideItem> items, {
  required String profileName,
  ScriptRunner? script,
}) async {
  // Stable whatever List.sort does: same kind and priority keep the stored
  // order (the index is the last key).
  final indexed = [...items.indexed]..sort((a, b) {
      final k = a.$2.kind.index.compareTo(b.$2.kind.index);
      if (k != 0) return k;
      final p = a.$2.priority.compareTo(b.$2.priority);
      return p != 0 ? p : a.$1.compareTo(b.$1);
    });
  final sorted = [for (final (_, it) in indexed) it];
  final r = OverrideResult(deepCopy(config));
  for (final it in sorted) {
    switch (it.kind) {
      case OverrideKind.visual:
        final v = _parseMap(it, it.content);
        r.config = applyVisual(r.config, v, r.notes);
      case OverrideKind.merge:
        final m = _parseMap(it, it.content);
        r.config = applyMerge(r.config, m);
      case OverrideKind.script:
        if (script == null) throw OverrideError(it, tr('当前平台无法运行脚本'));
        final out = await script(it.content, r.config, profileName);
        r.logs[it.id] = out.logs;
        if (out.error != null) throw OverrideError(it, out.error!);
        if (out.config == null) throw OverrideError(it, tr('脚本没有返回配置'));
        r.config = out.config!;
    }
  }
  return r;
}

Map<String, Object?> _parseMap(OverrideItem it, String text) {
  if (text.trim().isEmpty) return {};
  Object? doc;
  try {
    doc = loadYaml(text);
  } on YamlException catch (e) {
    throw OverrideError(it, tr('YAML 格式错误：{0}', [e.message]));
  }
  if (doc == null) return {};
  if (doc is! Map) throw OverrideError(it, tr('内容必须是键值对（映射）'));
  return Map<String, Object?>.from(plain(doc) as Map);
}

Map<String, Object?> deepCopy(Map<String, Object?> m) => plain(m) as Map<String, Object?>;

// ============================================================ yaml_merge

/// Clash Verge Rev "Merge" semantics, plus the list operators other clients
/// use, so community snippets work unchanged:
///
/// * top-level keys are lowercased; maps merge recursively; lists and scalars
///   are replaced; `dns` merges one level deep; `hosts` is replaced (CVR);
/// * `prepend-rules` / `append-rules` / `prepend-proxies` / `append-proxies` /
///   `prepend-proxy-groups` / `append-proxy-groups` (Clash Verge classic);
///   `append-rules` goes before the terminal `MATCH` rule (SPEC §3.11);
/// * `+key` prepends, `key+` appends, `key!` replaces without merging
///   (Clash Party / mihomo-party style), at any depth.
Map<String, Object?> applyMerge(Map<String, Object?> config, Map<String, Object?> merge) {
  final out = deepCopy(config);
  final m = {for (final e in merge.entries) e.key.toLowerCase(): e.value};

  const listKeys = {'rules', 'proxies', 'proxy-groups'};
  final ops = <(String, String, List<Object?>)>[];
  for (final e in m.entries) {
    for (final op in const ['prepend', 'append']) {
      final key = e.key.startsWith('$op-') ? e.key.substring(op.length + 1) : null;
      if (key != null && listKeys.contains(key) && e.value is List) ops.add((op, key, e.value as List));
    }
  }
  for (final e in m.entries) {
    final special = ops.any((o) => e.key == '${o.$1}-${o.$2}');
    if (special) continue;
    if (e.key == 'dns' && out['dns'] is Map && e.value is Map) {
      // One level only (CVR); list operators still work inside.
      final dns = Map<String, Object?>.from(out['dns'] as Map);
      for (final d in (e.value as Map).entries) {
        final k = '${d.key}';
        if (k.startsWith('+') || k.endsWith('+') || k.endsWith('!')) {
          _mergeKey(dns, k, d.value);
        } else {
          dns[k] = d.value;
        }
      }
      out['dns'] = dns;
    } else if (e.key == 'hosts') {
      out['hosts'] = e.value;
    } else {
      _mergeKey(out, e.key, e.value);
    }
  }
  for (final (op, key, items) in ops) {
    final cur = [...(out[key] as List? ?? const [])];
    if (op == 'prepend') {
      out[key] = [...items, ...cur];
    } else if (key == 'rules') {
      out[key] = insertBeforeTerminal(cur, items);
    } else {
      out[key] = [...cur, ...items];
    }
  }
  return out;
}

void _mergeKey(Map<String, Object?> target, String key, Object? value) {
  if (key.length > 1 && key.startsWith('+') && value is List) {
    final k = key.substring(1);
    target[k] = [...value, ...(target[k] is List ? target[k] as List : const [])];
  } else if (key.length > 1 && key.endsWith('+') && value is List) {
    final k = key.substring(0, key.length - 1);
    final cur = target[k] is List ? target[k] as List : const [];
    target[k] = k == 'rules' ? insertBeforeTerminal(cur, value) : [...cur, ...value];
  } else if (key.length > 1 && key.endsWith('!')) {
    target[key.substring(0, key.length - 1)] = value;
  } else if (target[key] is Map && value is Map) {
    final inner = Map<String, Object?>.from(target[key] as Map);
    for (final e in value.entries) {
      _mergeKey(inner, '${e.key}', e.value);
    }
    target[key] = inner;
  } else {
    target[key] = value;
  }
}

List<Object?> insertBeforeTerminal(List<Object?> rules, List<Object?> add) {
  final out = [...rules];
  final i = out.indexWhere((r) => r is String && r.trim().toUpperCase().startsWith('MATCH,'));
  out.insertAll(i < 0 ? out.length : i, add);
  return out;
}

// ============================================================ visual

/// Keys a visual override may carry (SPEC §3.11). The `delete*` lists follow
/// Clash Verge Rev's prepend / append / delete editors.
const visualKeys = {
  'prependRules', 'appendRules', 'deleteRules',
  'prependProxies', 'appendProxies', 'deleteProxies',
  'addGroups', 'patchGroups', 'deleteGroups',
  'dns', 'sniffer', 'tun', 'hosts',
};

Map<String, Object?> applyVisual(Map<String, Object?> config, Map<String, Object?> v, List<String> notes) {
  final out = deepCopy(config);
  for (final k in v.keys) {
    if (!visualKeys.contains(k)) notes.add(tr('可视化覆写：不认识的键「{0}」已忽略', [k]));
  }
  List<Object?> list(String k) => v[k] is List ? v[k] as List : const [];
  Set<String> names(String k) => {for (final x in list(k)) '$x'};
  String? nameOf(Object? x) => x is Map ? x['name'] as String? : (x is String ? x : null);

  // proxies
  final delProxies = names('deleteProxies');
  var proxies = [
    for (final p in (out['proxies'] as List? ?? const [])) if (!delProxies.contains(nameOf(p))) p,
  ];
  proxies = [...list('prependProxies'), ...proxies, ...list('appendProxies')];
  if (proxies.isNotEmpty || out.containsKey('proxies')) out['proxies'] = proxies;
  final addedProxyNames = [
    for (final p in [...list('prependProxies'), ...list('appendProxies')]) ?nameOf(p),
  ];

  // groups
  final delGroups = names('deleteGroups');
  final removed = {...delProxies, ...delGroups};
  var groups = <Object?>[
    for (final g in (out['proxy-groups'] as List? ?? const []))
      if (!delGroups.contains(nameOf(g)))
        g is Map
            ? {
                ...g.cast<String, Object?>(),
                if (g['proxies'] is List) 'proxies': [for (final m in g['proxies'] as List) if (!removed.contains('$m')) m],
              }
            : g,
  ];
  groups = [...list('addGroups'), ...groups];
  final patches = v['patchGroups'];
  if (patches is Map) {
    for (final e in patches.entries) {
      final i = groups.indexWhere((g) => nameOf(g) == '${e.key}');
      if (i < 0) {
        notes.add(tr('可视化覆写：要修改的策略组「{0}」不存在', [e.key]));
        continue;
      }
      if (e.value is Map) groups[i] = applyMerge(Map<String, Object?>.from(groups[i] as Map), (e.value as Map).cast());
    }
  }
  // Like CVR: new proxies show up in the first select group.
  if (addedProxyNames.isNotEmpty) {
    final i = groups.indexWhere((g) => g is Map && '${g['type']}'.toLowerCase() == 'select');
    if (i >= 0) {
      final g = Map<String, Object?>.from(groups[i] as Map);
      final cur = [for (final m in (g['proxies'] as List? ?? const [])) if (!addedProxyNames.contains(m)) m];
      g['proxies'] = [...addedProxyNames, ...cur];
      groups[i] = g;
    }
  }
  if (groups.isNotEmpty || out.containsKey('proxy-groups')) out['proxy-groups'] = groups;

  // rules
  final delRules = names('deleteRules');
  var rules = [for (final r in (out['rules'] as List? ?? const [])) if (!delRules.contains('$r'.trim())) r];
  rules = [...list('prependRules'), ...rules];
  rules = insertBeforeTerminal(rules, list('appendRules'));
  if (rules.isNotEmpty || out.containsKey('rules')) out['rules'] = rules;

  for (final k in const ['dns', 'sniffer', 'hosts']) {
    if (v[k] is Map) {
      out[k] = out[k] is Map && k != 'hosts'
          ? applyMerge(Map<String, Object?>.from(out[k] as Map), (v[k] as Map).cast())
          : v[k];
    }
  }
  if (v['tun'] is Map) {
    // Only parameters; the switch belongs to the managed layer (SPEC §3.11).
    final t = Map<String, Object?>.from(v['tun'] as Map)..remove('enable');
    out['tun'] = {...(out['tun'] is Map ? (out['tun'] as Map).cast<String, Object?>() : const {}), ...t};
  }
  return out;
}

/// Pretty JSON for the script editor's preview.
String prettyJson(Object? v) => const JsonEncoder.withIndent('  ').convert(v);
