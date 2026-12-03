import 'engine_capability.dart';
import 'engine_issue_presenter.dart';
import 'clash_profile.dart' show ClashProfile, convertRelayGroups;
import 'member_ref.dart';
import 'merge_patch.dart' show deepEquals;
import 'openvpn.dart';
import 'share_link.dart';
import 'xray.dart';
import 'yaml_writer.dart';
import '../l10n/l10n.dart';

/// A node as the generator sees it: the effective mihomo map (user patch
/// already applied) plus its permanent id.
class GenNode {
  const GenNode({
    required this.id,
    required this.spec,
    required this.displayName,
    this.stale = false,
    this.xray,
    this.unavailable,
    this.configKey,
  });
  final int id;
  final ProxyMap spec;
  final String displayName;
  final bool stale;

  /// Set when the Xray plugin runs this node (SPEC §6.4): mihomo then gets a
  /// socks5 proxy of the same name that points at the plugin.
  final XrayOutbound? xray;

  /// Set when no engine may run this node (M2-ENG-01): the config fails with
  /// this reason instead of running the node somewhere the user did not
  /// choose (mihomo for a node locked to Xray, a direct connection, ...).
  final EngineIssue? unavailable;

  /// The identity of the stored node this input was made from
  /// (ProfileRepo's nodeConfigKey), carried to [GenResult.configKeyByNodeId].
  final NodeConfigKey? configKey;
}

/// What a deployment runs for one node: the stored fields its proxy and its
/// backend are generated from. Equal keys, the same proxy on the same
/// backend. Made by ProfileRepo's nodeConfigKey.
final class NodeConfigKey {
  const NodeConfigKey(this._fields);
  final Record _fields;

  @override
  bool operator ==(Object other) => other is NodeConfigKey && other._fields == _fields;

  @override
  int get hashCode => _fields.hashCode;
}

class GenGroup {
  const GenGroup({required this.name, required this.spec, required this.members});
  final String name;

  /// mihomo group fields except name / proxies (type, url, interval, use, filter, ...).
  final Map<String, Object?> spec;
  final List<MemberRef> members;
}

/// "Add to the current group" (SPEC §3.4), anchored by group name because
/// subscription groups are replaced wholesale on update.
class GroupAddition {
  const GroupAddition({required this.id, required this.groupName, required this.member, this.head = false});
  final int id;
  final String groupName;
  final MemberRef member;
  final bool head;
}

/// App-owned settings for the managed layer (SPEC §3.9 ⑥).
class ManagedSettings {
  const ManagedSettings({
    this.mixedPort = 7890,
    this.allowLan = false,
    this.lanUser,
    this.lanPassword,
    this.ipv6 = true,
    this.mode = 'rule',
    this.tunStack = 'gvisor',
    this.tunMtu = 1500,
    this.dns,
    this.dnsForce = false,
    this.sniffer = true,
    this.advanced = const {},
  });

  /// docs/M3.3.md R7 高级设置: nested mihomo keys. Merged over the source's
  /// values before overrides (so overrides still win); `port`, `socks-port`,
  /// `profile` and the TUN extras go through the managed layer instead.
  final Map<String, Object?> advanced;

  /// F-SET-3: TUN parameters; the switch itself is owned by the platform.
  final String tunStack;
  final int tunMtu;

  /// F-SET-2: custom DNS; null = the default template. Used when the source
  /// has no `dns`, or always when [dnsForce] is set.
  final Map<String, Object?>? dns;
  final bool dnsForce;

  /// F-SET-3: adds a default sniffer when the source has none.
  final bool sniffer;

  /// rule / global / direct (F-RUN-2). App-owned because mihomo's embed mode
  /// on Android refuses `PATCH /configs`; switching re-applies the config.
  final String mode;
  final int mixedPort;
  final bool allowLan;
  final String? lanUser;
  final String? lanPassword;
  final bool ipv6;
}

class GenInput {
  const GenInput({
    this.baseExtra = const {},
    required this.nodes,
    required this.groups,
    this.rules = const [],
    this.prependRules = const [],
    this.appendRules = const [],
    this.proxyProviders = const {},
    this.ruleProviders = const {},
    this.additions = const [],
    this.managed = const ManagedSettings(),
    this.notes = const [],
  });

  final Map<String, Object?> baseExtra;

  /// Warnings found while assembling the input (e.g. borrowing, SPEC §3.8.2).
  final List<GenIssue> notes;

  /// Every node to write into `proxies` (the profile's own + referenced library nodes).
  final List<GenNode> nodes;
  final List<GenGroup> groups;
  final List<String> rules;
  final List<String> prependRules;
  final List<String> appendRules;
  final Map<String, Map<String, Object?>> proxyProviders;
  final Map<String, Map<String, Object?>> ruleProviders;
  final List<GroupAddition> additions;
  final ManagedSettings managed;
}

class GenIssue {
  const GenIssue(this.layer, this.message);

  /// Which layer of SPEC §3.9 the problem belongs to, for the UI.
  final String layer;
  final String message;
  @override
  String toString() => '[$layer] $message';
}

class GenResult {
  GenResult();
  String? yaml;
  final errors = <GenIssue>[];
  final warnings = <GenIssue>[];

  /// Generated proxy name ↔ node id (SPEC §3.3), for translating REST answers.
  final nameByNodeId = <int, String>{};
  final nodeIdByName = <String, int>{};

  /// Node id → [GenNode.configKey] of the input each proxy was written
  /// from, for the nodes whose proxy runs as written: [finalizeConfig] drops
  /// a node whose proxy an override changed, renamed or removed. A node
  /// without a key is not trackable: nothing says what runs under its name.
  final configKeyByNodeId = <int, NodeConfigKey>{};

  /// Additions whose target group no longer exists (SPEC §3.4 orphaned).
  final orphanedAdditionIds = <int>[];

  /// Target of the terminal MATCH rule: the home page's default exit (SPEC §7).
  String? matchTarget;

  /// The candidate before the managed layer (input to overrides, SPEC §3.9 ④).
  Map<String, Object?> config = {};

  /// The Xray plugin config (SPEC §6.4), or null when no node runs on Xray.
  /// Written into the YAML under [xrayPluginKey] by the managed layer.
  Map<String, Object?>? xrayPlugin;

  /// Nodes the generator placed on the Xray plugin (each has its inbound
  /// and outbound in [xrayPlugin]).
  final xrayNodeIds = <int>{};

  /// Nodes whose proxy an override changed, renamed or removed
  /// ([finalizeConfig]): what runs under their name is not what was
  /// generated for them.
  final rewrittenNodeIds = <int>{};

  /// The nodes the final config, after the overrides, runs on the plugin:
  /// placed there, and their SOCKS proxy to it still as generated. The
  /// per-node backend a deployment records.
  Set<int> get xrayRunIds => xrayNodeIds.difference(rewrittenNodeIds);

  /// Why nodes could not be placed on any engine (each also in [errors]).
  final engineIssues = <EngineIssue>[];

  bool get ok => errors.isEmpty && yaml != null;
}

/// Keys the app owns. Whatever a subscription or override says about them is
/// dropped before the app writes its own values (SPEC §3.9 ⑥).
const managedKeys = {
  'external-controller', 'external-controller-tls', 'external-controller-unix', 'external-controller-pipe',
  'external-controller-cors', 'external-ui', 'external-ui-url', 'external-ui-name', 'external-doh-server',
  'secret', 'port', 'socks-port', 'redir-port', 'tproxy-port', 'mixed-port', 'listeners', 'tunnels', 'allow-lan',
  'bind-address', 'authentication', 'skip-auth-prefixes', 'lan-allowed-ips', 'lan-disallowed-ips', 'tun',
  'profile', 'ipv6', 'mode', xrayPluginKey, selectKey,
};

/// Top-level key of the Xray plugin config (core/xrayplug.Key). App-owned:
/// a subscription or override can never start an Xray process.
const xrayPluginKey = 'x-mimox-xray';

/// The user's choice per group ({group: member}), added by ConfigApplier when
/// the config goes to the core, so it starts on the chosen nodes
/// (core/engine/selections.go).
const selectKey = 'x-mimox-select';

/// Groups whose members can come from somewhere other than `proxies`.
bool _hasDynamicMembers(Map<String, Object?> spec) =>
    (spec['use'] is List && (spec['use'] as List).isNotEmpty) ||
    spec['include-all'] == true ||
    spec['include-all-proxies'] == true ||
    spec['include-all-providers'] == true;

/// Builds the candidate config (SPEC §3.9 ① ② ③ ⑥ ⑦). Overrides (④) arrive
/// in M3; relay conversion (⑤) already happened at import time.
///
/// [xrayEndpoints] gives each Xray node (by id) its loopback socks port and
/// account (SPEC §6.4); the app allocates them (XrayPorts) when it is going
/// to run the result. Null: placeholders, for checks that never run it.
GenResult generateConfig(GenInput input, {Map<int, XrayEndpoint>? xrayEndpoints}) {
  final r = GenResult()..warnings.addAll(input.notes);

  // ---- proxy names: unique, never clashing with groups or built-ins
  final groupNames = {for (final g in input.groups) g.name};
  final taken = <String>{...builtinOutbounds, ...groupNames};
  final proxies = <Map<String, Object?>>[];
  final xrayNodes = <(XrayOutbound, XrayEndpoint, bool)>[];
  for (final n in input.nodes) {
    var name = n.displayName.trim().isEmpty ? '节点 ${n.id}' : n.displayName.trim();
    if (taken.contains(name)) {
      var i = 2;
      while (taken.contains('$name ${_circled(i)}')) {
        i++;
      }
      name = '$name ${_circled(i)}';
    }
    taken.add(name);
    r.nameByNodeId[n.id] = name;
    r.nodeIdByName[name] = n.id;
    if (n.configKey case final k?) r.configKeyByNodeId[n.id] = k;
    if (n.unavailable case final issue?) {
      r.errors.add(GenIssue(tr('托管层'), issue.explain(name)));
      r.engineIssues.add(issue);
      continue;
    }
    final x = n.xray;
    if (x != null && hasDialerProxy(n.spec)) {
      // The plugin dials the server itself; a dialer-proxy set in mihomo would be skipped.
      r.warnings.add(GenIssue(tr('托管层'), tr('节点「{0}」由 Xray 运行，它的链式前置代理不会生效', [name])));
    }
    if (x != null) {
      final ep = xrayEndpoints == null ? XrayEndpoint(20000 + xrayNodes.length, 'check', 'check') : xrayEndpoints[n.id];
      if (ep == null) {
        r.errors.add(GenIssue(tr('托管层'), tr('Xray 节点「{0}」没有分配本地端口', [name])));
        continue;
      }
      final udp = n.spec['udp'] != false;
      xrayNodes.add((x, ep, udp));
      r.xrayNodeIds.add(n.id);
      proxies.add(xraySocksProxy(name, ep, udp: udp));
      continue;
    }
    final spec = <String, Object?>{
      'name': name,
      for (final e in n.spec.entries)
        if (e.key != 'name') e.key: e.value,
    };
    if (isOpenVpnNode(spec)) {
      final hasCertKey = '${spec['cert'] ?? ''}'.trim().isNotEmpty &&
          '${spec['key'] ?? ''}'.trim().isNotEmpty;
      final hasUser = '${spec['username'] ?? ''}'.trim().isNotEmpty;
      if (!hasCertKey && !hasUser) {
        r.errors.add(GenIssue(tr('用户层'), tr('OpenVPN 节点「{0}」缺少用户名或客户端证书，请先编辑节点填写认证信息', [name])));
      }
    }
    if ('${spec['type'] ?? ''}'.toLowerCase() == 'wireguard') {
      final rawMtu = spec['mtu'];
      final mtu = rawMtu is num ? rawMtu.toInt() : int.tryParse('${rawMtu ?? ''}');
      if (mtu == null || mtu <= 0) {
        spec['mtu'] = 1280;
      }
      // Note: Do NOT auto-lock `ip-version: ipv4` on IPv4-only tunnels here,
      // because Mihomo applies `ip-version` to outer endpoint resolution too
      // (which would break IPv6-only or dual-stack failover endpoints). Inner
      // tunnel IPv4/IPv6 isolation and outer dual-stack failover are enforced
      // independently in Go (`core/engine/wg_dualstack.go`).
    }
    proxies.add(spec);
  }

  // ---- dialer-proxy references (mihomo refuses the whole config otherwise)
  final dialTargets = {...builtinOutbounds, ...groupNames, for (final p in proxies) '${p['name']}'};
  for (final p in proxies) {
    final dp = '${p['dialer-proxy'] ?? ''}'.trim();
    if (dp.isEmpty || dialTargets.contains(dp)) continue;
    final msg = tr('节点「{0}」的链式前置代理「{1}」不在当前配置里', [p['name'], dp]);
    if (input.proxyProviders.isNotEmpty) {
      // Could be a provider's node: only the core knows.
      r.warnings.add(GenIssue(tr('静态检查'), msg));
    } else {
      r.errors.add(GenIssue(tr('静态检查'), msg));
    }
  }
  if (xrayNodes.isNotEmpty) {
    r.xrayPlugin = xrayPluginConfigWithUdp(xrayNodes);
  }

  // ---- groups with resolved members (+ group additions)
  final additionsByGroup = <String, List<GroupAddition>>{};
  for (final a in input.additions) {
    if (groupNames.contains(a.groupName)) {
      (additionsByGroup[a.groupName] ??= []).add(a);
    } else {
      r.orphanedAdditionIds.add(a.id);
    }
  }
  if (r.orphanedAdditionIds.isNotEmpty) {
    // SPEC §3.4: keep the user's nodes visible in the first select group.
    final fallback = input.groups.where((g) => g.spec['type'] == 'select').firstOrNull;
    if (fallback != null) {
      for (final a in input.additions.where((a) => r.orphanedAdditionIds.contains(a.id))) {
        (additionsByGroup[fallback.name] ??= []).add(a);
      }
      r.warnings.add(GenIssue(tr('用户层'), tr('{0} 个加入的节点所在的策略组已不存在，暂时放进「{1}」，请重新选择目标组', [r.orphanedAdditionIds.length, fallback.name])));
    } else {
      r.warnings.add(GenIssue(tr('用户层'), tr('{0} 个加入的节点所在的策略组已不存在，且没有可用的手选组', [r.orphanedAdditionIds.length])));
    }
  }

  String? resolve(MemberRef m, String group) {
    switch (m) {
      case NodeRef(:final nodeId):
        final name = r.nameByNodeId[nodeId];
        if (name == null) r.warnings.add(GenIssue(tr('订阅层'), tr('策略组「{0}」引用的节点 #{1} 已不存在，已跳过', [group, nodeId])));
        return name;
      case GroupRef(:final name):
        if (!groupNames.contains(name)) {
          r.errors.add(GenIssue(tr('订阅层'), tr('策略组「{0}」引用了不存在的策略组「{1}」', [group, name])));
          return null;
        }
        return name;
      case BuiltinRef(:final name):
        return name;
    }
  }

  final groups = <Map<String, Object?>>[];
  for (final g in input.groups) {
    final adds = additionsByGroup[g.name] ?? const [];
    final members = <String>[];
    void add(MemberRef m) {
      final n = resolve(m, g.name);
      if (n != null && !members.contains(n) && n != g.name) members.add(n);
    }

    for (final a in adds.where((a) => a.head)) {
      add(a.member);
    }
    for (final m in g.members) {
      add(m);
    }
    for (final a in adds.where((a) => !a.head)) {
      add(a.member);
    }

    if (members.isEmpty && !_hasDynamicMembers(g.spec)) {
      // SPEC §3.9 ⑦: never quietly turn an empty group into DIRECT.
      r.errors.add(GenIssue(tr('静态检查'), tr('策略组「{0}」为空', [g.name])));
    }
    groups.add({
      'name': g.name,
      'type': g.spec['type'],
      if (members.isNotEmpty) 'proxies': members,
      for (final e in g.spec.entries)
        if (!const {'name', 'type', 'proxies'}.contains(e.key)) e.key: e.value,
    });
  }
  _checkGroupCycles(input.groups, r);

  // ---- rules: prepend + base + append (append goes before the terminal rule)
  final rules = <String>[...input.prependRules, ...input.rules];
  if (input.appendRules.isNotEmpty) {
    final terminal = rules.indexWhere(_isTerminal);
    rules.insertAll(terminal < 0 ? rules.length : terminal, input.appendRules);
  }
  final targets = {...builtinOutbounds, ...groupNames, ...r.nameByNodeId.values};
  for (final (i, rule) in rules.indexed) {
    final t = ruleTarget(rule);
    if (t != null && !targets.contains(t)) {
      r.errors.add(GenIssue(tr('静态检查'), tr('规则 #{0}「{1}」的目标「{2}」不存在', [i + 1, rule, t])));
    }
  }
  final terminal = rules.indexWhere(_isTerminal);
  if (terminal >= 0) r.matchTarget = ruleTarget(rules[terminal]);
  if (terminal >= 0 && terminal < rules.length - 1) {
    r.warnings.add(GenIssue(tr('静态检查'), tr('MATCH 之后还有 {0} 条规则，它们永远不会命中', [rules.length - terminal - 1])));
  }

  // ---- assemble the content; the managed layer is added by [finalizeConfig]
  final m = input.managed;
  final hasDns = input.baseExtra['dns'] != null;
  r.config = <String, Object?>{
    for (final e in input.baseExtra.entries)
      if (!managedKeys.contains(e.key.toLowerCase()) && !(e.key.toLowerCase() == 'dns' && m.dnsForce)) e.key: e.value,
    // F-SET-2: sources without their own DNS (node library, Base64, borrowed
    // rules) get the default template; Android's TUN hijacks :53 into mihomo.
    if (!hasDns || m.dnsForce) 'dns': m.dns ?? defaultDns(ipv6: m.ipv6),
    if (m.sniffer && input.baseExtra['sniffer'] == null) 'sniffer': defaultSniffer(),
    if (proxies.isNotEmpty) 'proxies': proxies,
    if (groups.isNotEmpty) 'proxy-groups': groups,
    if (input.proxyProviders.isNotEmpty) 'proxy-providers': input.proxyProviders,
    if (input.ruleProviders.isNotEmpty) 'rule-providers': input.ruleProviders,
    if (rules.isNotEmpty) 'rules': rules,
  };
  final adv = {for (final e in m.advanced.entries) if (!managedKeys.contains(e.key.toLowerCase())) e.key: e.value};
  if (adv.isNotEmpty) r.config = deepMerge(r.config, adv);
  _injectChainedProxyDnsPolicies(r.config, proxies, groups);
  if (m.allowLan && m.lanUser == null) {
    r.errors.add(GenIssue(tr('托管层'), tr('允许局域网连接时必须设置认证（SPEC F-SET-1）')));
  }
  r.yaml = toYaml(managedLayer(r.config, m, xray: r.xrayPlugin));
  return r;
}

/// SPEC §3.9 ⑥: drops every app-owned key, then writes the app's values
/// first. TUN keeps the stack / MTU an override chose (SPEC §3.11). The Xray
/// plugin config goes last, under [xrayPluginKey].
Map<String, Object?> managedLayer(Map<String, Object?> config, ManagedSettings m, {Map<String, Object?>? xray}) {
  final tun = config['tun'] is Map ? (config['tun'] as Map) : const {};
  return <String, Object?>{
    'mixed-port': m.mixedPort,
    'allow-lan': m.allowLan,
    if (m.allowLan) 'bind-address': '*',
    if (m.allowLan && m.lanUser != null) 'authentication': ['${m.lanUser}:${m.lanPassword ?? ''}'],
    'ipv6': m.ipv6,
    'mode': m.mode,
    if (m.advanced['port'] is int) 'port': m.advanced['port'],
    if (m.advanced['socks-port'] is int) 'socks-port': m.advanced['socks-port'],
    'profile': {'store-selected': true, 'store-fake-ip': true, ...?(m.advanced['profile'] as Map?)?.cast<String, Object?>()},
    'tun': {
      ...?(m.advanced['tun'] as Map?)?.cast<String, Object?>(),
      'enable': false,
      'stack': tun['stack'] ?? m.tunStack,
      'mtu': tun['mtu'] ?? m.tunMtu,
      'dns-hijack': tun['dns-hijack'] ?? const ['any:53', 'tcp://any:53'],
    },
    for (final e in config.entries)
      if (!managedKeys.contains(e.key.toLowerCase())) e.key: e.value,
    xrayPluginKey: ?xray,
  };
}

/// After the override layer (SPEC §3.9 ④ → ⑤ ⑥ ⑦): converts any relay groups
/// introduced by overrides, re-applies the managed layer, and re-runs the
/// static checks (including group cycle detection and unreachable rules).
void finalizeConfig(GenResult r, Map<String, Object?> config, ManagedSettings m) {
  // SPEC §3.9 ⑤: convert any relay groups added by overrides.
  final rawGroups = config['proxy-groups'];
  if (rawGroups is List && rawGroups.any((g) => g is Map && '${g['type']}'.toLowerCase() == 'relay')) {
    final cp = ClashProfile(
      proxies: [for (final p in (config['proxies'] as List? ?? const [])) if (p is Map) Map<String, Object?>.from(p)],
      groups: [for (final g in rawGroups) if (g is Map) Map<String, Object?>.from(g)],
      rules: [for (final x in (config['rules'] as List? ?? const [])) '$x'],
      proxyProviders: const {},
      ruleProviders: const {},
      extra: const {},
      warnings: <String>[],
    );
    try {
      convertRelayGroups(cp);
      config['proxies'] = cp.proxies;
      config['proxy-groups'] = cp.groups;
      for (final w in cp.warnings) {
        r.warnings.add(GenIssue(tr('覆写后检查'), w));
      }
    } on FormatException catch (e) {
      r.errors.add(GenIssue(tr('覆写后检查'), e.message));
    }
  }
  // A node keeps its identity only while its proxy runs as generated: one
  // an override changed (server, type, dialer-proxy, ...), renamed or
  // removed is no longer what the stored node describes. Rules, DNS and
  // groups leave the proxies, and so the identities, alone.
  final generated = _proxiesByName(r.config);
  final overridden = _proxiesByName(config);
  for (final MapEntry(key: id, value: name) in r.nameByNodeId.entries) {
    if (overridden[name] == null || !deepEquals(generated[name], overridden[name])) r.rewrittenNodeIds.add(id);
  }
  r.configKeyByNodeId.removeWhere((id, _) => r.rewrittenNodeIds.contains(id));
  r.config = config;
  final groups = [for (final g in (config['proxy-groups'] as List? ?? const [])) if (g is Map) g];
  final proxies = [for (final p in (config['proxies'] as List? ?? const [])) if (p is Map) '${p['name']}'];
  final groupNames = [for (final g in groups) '${g['name']}'];
  final groupSet = groupNames.toSet();
  final all = <String>{};
  for (final n in [...proxies, ...groupNames]) {
    if (!all.add(n) || builtinOutbounds.contains(n)) r.errors.add(GenIssue(tr('覆写后检查'), tr('名称「{0}」重复', [n])));
  }
  final targets = {...builtinOutbounds, ...all};
  final edges = <String, List<String>>{};
  for (final g in groups) {
    final gName = '${g['name']}';
    final members = [for (final x in (g['proxies'] as List? ?? const [])) '$x'];
    edges[gName] = [for (final x in members) if (groupSet.contains(x)) x];
    for (final x in members) {
      if (!targets.contains(x)) r.errors.add(GenIssue(tr('覆写后检查'), tr('策略组「{0}」引用了不存在的「{1}」', [gName, x])));
    }
    if (members.isEmpty && !_hasDynamicMembers(g.cast<String, Object?>())) {
      r.errors.add(GenIssue(tr('覆写后检查'), tr('策略组「{0}」为空', [gName])));
    }
  }
  _checkEdgesCycles(groupNames, edges, r, tr('覆写后检查'));
  final rules = [for (final x in (config['rules'] as List? ?? const [])) '$x'];
  for (final (i, rule) in rules.indexed) {
    final t = ruleTarget(rule);
    if (t != null && !targets.contains(t)) r.errors.add(GenIssue(tr('覆写后检查'), tr('规则 #{0}「{1}」的目标「{2}」不存在', [i + 1, rule, t])));
  }
  final terminal = rules.indexWhere(_isTerminal);
  r.matchTarget = terminal >= 0 ? ruleTarget(rules[terminal]) : null;
  if (terminal >= 0 && terminal < rules.length - 1) {
    r.warnings.add(GenIssue(tr('覆写后检查'), tr('MATCH 之后还有 {0} 条规则，它们永远不会命中', [rules.length - terminal - 1])));
  }
  r.yaml = toYaml(managedLayer(config, m, xray: r.xrayPlugin));
}

Map<String, Map> _proxiesByName(Map<String, Object?> config) => {
      for (final p in (config['proxies'] as List? ?? const [])) if (p is Map) '${p['name']}': p,
    };

/// F-SET-3 default sniffer: restores hostnames from HTTP/TLS and overrides
/// stale/polluted destination IPs. QUIC (UDP 443) sniffing is omitted by
/// default because holding UDP/443 flows and rewriting DstIP stalls WeChat,
/// Xiaohongshu, and Weibo CDN image transfers (UDP:443 -> 0 B received).
Map<String, Object?> defaultSniffer() => {
      'enable': true,
      'parse-pure-ip': true,
      'override-destination': true,
      'sniff': {
        'HTTP': {'ports': [80, '8080-8880'], 'override-destination': true},
        'TLS': {'ports': [443, 8443], 'override-destination': true},
      },
      'skip-domain': ['Mijia Cloud', '+.push.apple.com'],
    };

/// Built-in DNS presets offered in the DNS settings page.
enum DnsPreset {
  /// Follow OS / router DNS (Windows adapters, Android LinkProperties via
  /// UpdateSystemDNS) with overseas DoH fallback routed via proxy. Avoids
  /// hardcoding mainland DoH servers that can poison endpoints behind a
  /// flipped router or on overseas networks.
  system,

  /// Mainland China encrypted DoH (AliDNS / DNSPod) for ISPs that hijack
  /// plaintext UDP/53 DNS, with overseas DoH fallback routed via proxy.
  cnDoh,

  /// Pure overseas encrypted DoH (Cloudflare / Google) for overseas networks
  /// or routers where 1.1.1.1 / 8.8.8.8 are directly reachable.
  overseasDoh,
}

/// Rule-based fake-ip filter: keeps Google/overseas domains on fake-ip (zero
/// CN DNS pollution) while returning real IPs for private/LAN and `geosite:cn`
/// (WeChat, Xiaohongshu, Weibo, QQ, Alipay, etc.) so domestic apps never cache
/// `198.18.x.x` fake-IPs that blackhole into `GEOIP,private,DIRECT`.
const _defaultFakeIpFilter = [
  'DOMAIN-SUFFIX,google.cn,fake-ip',
  'DOMAIN-SUFFIX,g.cn,fake-ip',
  'DOMAIN-SUFFIX,googleapis.cn,fake-ip',
  'DOMAIN-SUFFIX,xn--ngstr-lra8j.com,fake-ip',
  'GEOSITE,google,fake-ip',
  'GEOSITE,private,real-ip',
  'GEOSITE,cn,real-ip',
  'DOMAIN-SUFFIX,lan,real-ip',
  'DOMAIN-SUFFIX,local,real-ip',
  'DOMAIN-SUFFIX,localdomain,real-ip',
  'DOMAIN-SUFFIX,msftconnecttest.com,real-ip',
  'DOMAIN-SUFFIX,msftncsi.com,real-ip',
  'DOMAIN-WILDCARD,time.*.com,real-ip',
  'DOMAIN-WILDCARD,ntp.*.com,real-ip',
  'DOMAIN-SUFFIX,pool.ntp.org,real-ip',
  'DOMAIN-WILDCARD,*.stun.*.*,real-ip',
  'DOMAIN-WILDCARD,*.stun.*.*.*,real-ip',
  'DOMAIN,localhost.ptlogin2.qq.com,real-ip',
  'MATCH,fake-ip',
];

const _defaultFallbackFilter = {
  'geoip': true,
  'geoip-code': 'CN',
  'ipcidr': ['240.0.0.0/4', '0.0.0.0/32', '203.208.32.0/19'],
  'domain': [
    '+.google.com',
    '+.google.cn',
    '+.g.cn',
    '+.googleapis.com',
    '+.googleapis.cn',
    '+.xn--ngstr-lra8j.com',
    '+.gvt1.com',
  ],
};

/// Builds a mihomo `dns:` map for [preset].
Map<String, Object?> dnsPresetConfig(DnsPreset preset, {bool ipv6 = true}) {
  final base = <String, Object?>{
    'enable': true,
    'ipv6': ipv6,
    'enhanced-mode': 'fake-ip',
    'fake-ip-range': '198.18.0.1/16',
    'fake-ip-filter-mode': 'rule',
    'fake-ip-filter': List<String>.from(_defaultFakeIpFilter),
    'respect-rules': true,
  };
  switch (preset) {
    case DnsPreset.system:
      // Proxy server endpoints follow OS / router DNS (`system`) so flipped
      // routers and overseas networks never race against mainland DoH, while
      // domestic `direct-nameserver` / `nameserver` keep battle-tested mainland
      // DoH so WeChat / Xiaohongshu / Weibo CDNs stay fast and immune to
      // Android carrier UDP/53 glitches or roaming-SIM overseas CDN routing.
      return {
        ...base,
        'default-nameserver': ['223.5.5.5', '119.29.29.29', 'system'],
        'proxy-server-nameserver': ['system'],
        'direct-nameserver': ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query'],
        'nameserver': ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query'],
        'fallback': ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
        'fallback-filter': _defaultFallbackFilter,
      };
    case DnsPreset.cnDoh:
      return {
        ...base,
        'default-nameserver': ['223.5.5.5', '119.29.29.29'],
        'proxy-server-nameserver': ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query'],
        'direct-nameserver': ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query'],
        'nameserver': ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query'],
        'fallback': ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
        'fallback-filter': _defaultFallbackFilter,
      };
    case DnsPreset.overseasDoh:
      return {
        ...base,
        'default-nameserver': ['1.1.1.1', '8.8.8.8'],
        'proxy-server-nameserver': ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
        'direct-nameserver': ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
        'nameserver': ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
      };
  }
}

/// Returns the default DNS map with ONLY `proxy-server-nameserver` replaced.
/// Used by smart DNS auto-recovery so switching node-endpoint DNS never
/// disrupts `direct-nameserver` / `nameserver` for domestic apps.
Map<String, Object?> defaultDnsWithProxyServerNameservers(
  List<String> proxyServerNameservers, {
  bool ipv6 = true,
}) =>
    {
      ...defaultDns(ipv6: ipv6),
      'proxy-server-nameserver': List<String>.from(proxyServerNameservers),
    };

/// Default DNS (SPEC F-SET-2, P0): follows OS / router DNS (`system`) with
/// overseas DoH fallback routed via proxy through `respect-rules`.
Map<String, Object?> defaultDns({bool ipv6 = true}) =>
    dnsPresetConfig(DnsPreset.system, ipv6: ipv6);

String? normalizePublicDomain(Object? raw) {
  if (raw is! String) return null;
  var h = raw.trim().toLowerCase();
  if (h.isEmpty) return null;
  if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
  if (h.endsWith('.')) h = h.substring(0, h.length - 1);
  if (h.isEmpty || !h.contains('.')) return null;
  if (h == 'localhost' ||
      h.endsWith('.local') ||
      h.endsWith('.lan') ||
      h.endsWith('.localdomain') ||
      h.endsWith('.home.arpa')) {
    return null;
  }
  try {
    Uri.parseIPv4Address(h);
    return null;
  } catch (_) {}
  try {
    Uri.parseIPv6Address(h);
    return null;
  } catch (_) {}
  if (!RegExp(r'^[a-z0-9.-]+$').hasMatch(h)) return null;
  return h;
}

List<String> _proxyDomainHosts(Map<String, Object?> p) {
  final out = <String>[];
  void add(Object? raw) {
    final h = normalizePublicDomain(raw);
    if (h != null && !out.contains(h)) out.add(h);
  }

  add(p['server']);
  final peers = p['peers'];
  if (peers is List) {
    for (final peer in peers) {
      if (peer is Map) add(peer['server']);
    }
  }
  return out;
}

/// mihomo splits the `#fragment` on `&` and `=` in `parseNameServer`, so proxy
/// names containing those characters cannot be safely encoded as `#proxyName`.
bool _canEncodeMihomoDnsProxy(String name) =>
    name.isNotEmpty &&
    !name.contains('&') &&
    !name.contains('=') &&
    !name.contains('\r') &&
    !name.contains('\n');

/// For any domain-based node using `dialer-proxy` (e.g. a chained WireGuard
/// endpoint such as `mo-mfm.prod.surfshark.com`), auto-adds a
/// `dns.proxy-server-nameserver-policy` entry resolving that domain via
/// overseas DoH through the front proxy so local DNS pollution never breaks
/// chained landing nodes.
///
/// Safety guards:
/// - Never touches domains also used by any non-chained (direct) node, to avoid
///   bootstrap deadlocks.
/// - Never overwrites user or subscription policies for the same domain.
/// - Skips IP literals, LAN/single-label domains, built-in targets, and front
///   names containing `&` / `=` that mihomo's fragment parser cannot represent.
void _injectChainedProxyDnsPolicies(
  Map<String, Object?> config,
  List<Map<String, Object?>> proxies,
  List<Map<String, Object?>> groups,
) {
  final rawDns = config['dns'];
  if (rawDns is! Map) return;
  if (rawDns['enable'] == false) return;

  final validTargets = <String>{
    for (final p in proxies)
      if (p['name'] is String && (p['name'] as String).isNotEmpty) p['name'] as String,
    for (final g in groups)
      if (g['name'] is String && (g['name'] as String).isNotEmpty) g['name'] as String,
  };

  final directHosts = <String>{};
  for (final p in proxies) {
    final dialer = (p['dialer-proxy'] is String) ? (p['dialer-proxy'] as String).trim() : '';
    if (dialer.isEmpty || dialer == 'DIRECT' || !validTargets.contains(dialer)) {
      directHosts.addAll(_proxyDomainHosts(p));
    }
  }

  final chainedTargetsByHost = <String, List<String>>{};
  for (final p in proxies) {
    final name = p['name'] is String ? p['name'] as String : '';
    final dialer = (p['dialer-proxy'] is String) ? (p['dialer-proxy'] as String).trim() : '';
    if (dialer.isEmpty ||
        builtinOutbounds.contains(dialer) ||
        !validTargets.contains(dialer) ||
        dialer == name ||
        !_canEncodeMihomoDnsProxy(dialer)) {
      continue;
    }
    for (final host in _proxyDomainHosts(p)) {
      if (directHosts.contains(host)) continue;
      final list = chainedTargetsByHost.putIfAbsent(host, () => <String>[]);
      if (!list.contains(dialer)) list.add(dialer);
    }
  }
  if (chainedTargetsByHost.isEmpty) return;

  final dns = Map<String, Object?>.from(rawDns.cast<String, Object?>());
  final existingPolicy = dns['proxy-server-nameserver-policy'];
  final policy = existingPolicy is Map
      ? Map<String, Object?>.from(existingPolicy.cast<String, Object?>())
      : <String, Object?>{};
  final existingLowerKeys = {for (final k in policy.keys) k.trim().toLowerCase()};

  var added = false;
  for (final entry in chainedTargetsByHost.entries) {
    if (existingLowerKeys.contains(entry.key)) continue;
    final dialers = entry.value;
    final servers = <String>[];
    if (dialers.length == 1) {
      final enc = Uri.encodeComponent(dialers.first);
      servers.add('https://1.1.1.1/dns-query#$enc');
      servers.add('https://8.8.8.8/dns-query#$enc');
    } else {
      for (final d in dialers.take(3)) {
        servers.add('https://1.1.1.1/dns-query#${Uri.encodeComponent(d)}');
      }
      servers.add('https://8.8.8.8/dns-query#${Uri.encodeComponent(dialers.first)}');
    }
    policy[entry.key] = servers;
    added = true;
  }
  if (!added) return;

  // mihomo requires `proxy-server-nameserver` to be non-empty whenever
  // `proxy-server-nameserver-policy` is set.
  final psn = dns['proxy-server-nameserver'];
  if (psn is! List || psn.isEmpty) {
    dns['proxy-server-nameserver'] = ['system'];
  }
  dns['proxy-server-nameserver-policy'] = policy;
  config['dns'] = dns;
}

bool _isTerminal(String rule) => rule.trim().toUpperCase().startsWith('MATCH,');

/// The outbound a rule points at, or null when it cannot be checked
/// (SUB-RULE targets sub-rule sets, not outbounds).
String? ruleTarget(String rule) {
  final s = rule.trim();
  final upper = s.toUpperCase();
  if (upper.startsWith('SUB-RULE,')) return null;
  if (upper.startsWith('AND,') || upper.startsWith('OR,') || upper.startsWith('NOT,')) {
    final close = s.lastIndexOf(')');
    if (close < 0) return null;
    final rest = s.substring(close + 1).split(',').where((e) => e.trim().isNotEmpty).toList();
    return rest.isEmpty ? null : rest.first.trim();
  }
  final parts = s.split(',').map((e) => e.trim()).toList();
  if (upper.startsWith('MATCH,')) return parts.length > 1 ? parts[1] : null;
  return parts.length > 2 ? parts[2] : null;
}

void _checkGroupCycles(List<GenGroup> groups, GenResult r) {
  final edges = {
    for (final g in groups) g.name: [for (final m in g.members) if (m is GroupRef) m.name],
  };
  _checkEdgesCycles([for (final g in groups) g.name], edges, r, tr('静态检查'));
}

void _checkEdgesCycles(List<String> names, Map<String, List<String>> edges, GenResult r, String layer) {
  final state = <String, int>{}; // 1 visiting, 2 done
  bool visit(String n, List<String> path) {
    if (state[n] == 2) return false;
    if (state[n] == 1) {
      r.errors.add(GenIssue(layer, tr('策略组循环引用：{0}', [[...path, n].join(' → ')])));
      return true;
    }
    state[n] = 1;
    for (final next in edges[n] ?? const <String>[]) {
      if (visit(next, [...path, n])) return true;
    }
    state[n] = 2;
    return false;
  }

  for (final name in names) {
    if (visit(name, [])) break;
  }
}

String _circled(int i) => i >= 2 && i <= 20 ? String.fromCharCode(0x2460 + i - 1) : '($i)';

/// Maps merge key by key; anything else in [over] replaces [base].
Map<String, Object?> deepMerge(Map<String, Object?> base, Map<String, Object?> over) {
  final out = Map<String, Object?>.of(base);
  for (final e in over.entries) {
    final a = out[e.key], b = e.value;
    out[e.key] = a is Map && b is Map ? deepMerge(a.cast<String, Object?>(), b.cast<String, Object?>()) : b;
  }
  return out;
}
