import '../l10n/l10n.dart';

/// Desktop TUN (M5, SPEC §6.5.6 / §6.5.7): what the user's core must listen
/// on so the TUN service can hand traffic over, and the per-program rules in
/// the form the service takes.
///
/// The core gets loopback socks listeners with one random account: `mimox-tun`
/// (the core's own rules apply) and one per forced policy group
/// (`proxy: <group>`, so that program's traffic goes to that group).
class TunPlan {
  const TunPlan({required this.corePort, required this.user, required this.pass, this.groupPorts = const {}});
  final int corePort;
  final String user, pass;

  /// Forced policy group → its listener port.
  final Map<String, int> groupPorts;

  Map<String, Object?> _listener(String name, int port, {String? proxy}) => {
        'name': name,
        'type': 'socks',
        'listen': '127.0.0.1',
        'port': port,
        'udp': true,
        'users': [
          {'username': user, 'password': pass},
        ],
        'proxy': ?proxy,
      };

  /// Listeners to add to the core's config (after the user's own).
  List<Map<String, Object?>> get listeners => [
        _listener('mimox-tun', corePort),
        for (final (i, e) in groupPorts.entries.indexed) _listener('mimox-tun-g$i', e.value, proxy: e.key),
      ];
}

/// One stored per-program rule (proxifier_rules), as far as the TUN needs it.
class ProcessRule {
  const ProcessRule({
    required this.id,
    required this.matchKind,
    required this.pattern,
    required this.action,
    this.targetProfileId,
    this.targetGroup,
    this.enabled = true,
    this.children = false,
  });
  final int id;
  final String matchKind, pattern, action;
  final int? targetProfileId;
  final String? targetGroup;
  final bool enabled;

  /// Programs this one starts (and theirs) follow the same rule (SPEC
  /// §6.5.4): a launcher starting the game from another folder.
  final bool children;
}

/// A rule for the service (core/svc Rule).
typedef SvcRule = ({String kind, String pattern, String action, int? port, bool children});

String svcKind(String matchKind) => switch (matchKind) {
      'exe_path' => 'path',
      'name_glob' => 'name-wildcard',
      'path_glob' => 'path-wildcard',
      _ => 'name',
    };

/// Groups the enabled force_group rules of [profileId] need listeners for.
Set<String> forcedGroups(List<ProcessRule> rules, int profileId) => {
      for (final r in rules)
        if (r.enabled && r.action == 'force_group' && r.targetProfileId == profileId && r.targetGroup != null) r.targetGroup!,
    };

/// Turns stored rules into service rules for the running [profileId], whose
/// config has [groups]. A forced group that is not there — a different
/// profile, or the group is gone — makes that program's new connections
/// fail (REJECT), never go direct (SPEC §6.5.5); [problems] says why.
({List<SvcRule> rules, Map<int, String> problems}) svcRules(
  List<ProcessRule> rules, {
  required int profileId,
  required Set<String> groups,
  required Map<String, int> groupPorts,
}) {
  final out = <SvcRule>[];
  final problems = <int, String>{};
  for (final r in rules) {
    if (!r.enabled) continue;
    final kind = svcKind(r.matchKind);
    switch (r.action) {
      case 'follow_rules':
        out.add((kind: kind, pattern: r.pattern, action: 'core', port: null, children: r.children));
      case 'direct':
        out.add((kind: kind, pattern: r.pattern, action: 'direct', port: null, children: r.children));
      case 'reject':
        out.add((kind: kind, pattern: r.pattern, action: 'reject', port: null, children: r.children));
      case 'force_group':
        final g = r.targetGroup;
        final port = g == null ? null : groupPorts[g];
        if (r.targetProfileId != profileId) {
          problems[r.id] = tr('策略组属于另一个配置，现在的配置里没有自动沿用，请重新选择');
        } else if (g == null || !groups.contains(g)) {
          problems[r.id] = tr('策略组「{0}」已不存在，请重新选择', [g ?? '']);
        } else if (port == null) {
          problems[r.id] = tr('策略组「{0}」没有可用的本地端口', [g]);
        }
        out.add(problems.containsKey(r.id)
            ? (kind: kind, pattern: r.pattern, action: 'reject', port: null, children: r.children)
            : (kind: kind, pattern: r.pattern, action: 'listener', port: port, children: r.children));
    }
  }
  return (rules: out, problems: problems);
}
