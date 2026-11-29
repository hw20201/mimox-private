import 'generator.dart';
import 'member_ref.dart';
import '../l10n/l10n.dart';

/// SPEC §3.8.2 (F-PRO-11): a pure-node source borrows a subscription's rules
/// and group skeleton; the subscription's own nodes never take part.
enum BorrowMode {
  /// Only built-in members / sub-groups: kept as they are.
  asIs('as_is'),

  /// All of the borrower's nodes + the original built-ins and sub-groups.
  allNodes('all_nodes'),

  /// [main group, original built-ins and sub-groups]: follows the main group.
  followMain('follow_main'),

  /// Only the nodes the user picked + the original built-ins and sub-groups.
  pick('pick');

  const BorrowMode(this.id);
  final String id;
  static BorrowMode parse(String s) => values.firstWhere((m) => m.id == s, orElse: () => followMain);
}

/// One row of `borrow_group_map`.
class BorrowEntry {
  const BorrowEntry(this.mode, {this.nodeIds = const [], this.userSet = false});
  final BorrowMode mode;
  final List<int> nodeIds;
  final bool userSet;
}

/// What is borrowed from the lender, already in generator form. Lender group
/// members still point at the lender's nodes ([NodeRef]); they are replaced here.
class LenderSkeleton {
  const LenderSkeleton({
    required this.groups,
    required this.rules,
    this.ruleProviders = const {},
    this.extra = const {},
  });
  final List<GenGroup> groups;

  /// prepend + base + append rules of the lender, in final order.
  final List<String> rules;
  final Map<String, Map<String, Object?>> ruleProviders;

  /// Top-level keys rules depend on (`sub-rules`).
  final Map<String, Object?> extra;
}

class BorrowOutput {
  const BorrowOutput(this.groups, this.rules, this.ruleProviders, this.extra, this.warnings, this.effective);
  final List<GenGroup> groups;
  final List<String> rules;
  final Map<String, Map<String, Object?>> ruleProviders;
  final Map<String, Object?> extra;
  final List<GenIssue> warnings;

  /// Mode actually used per group (a follow_main that would loop becomes all_nodes).
  final Map<String, BorrowMode> effective;
}

/// Keys that select airport nodes; meaningless once the nodes are gone.
const _nodeSelectors = {'use', 'filter', 'exclude-filter', 'exclude-type', 'include-all', 'include-all-proxies', 'include-all-providers'};

/// Keys only automatic groups understand, dropped when a group becomes a select.
const _autoKeys = {'url', 'interval', 'tolerance', 'lazy', 'timeout', 'max-failed-times', 'strategy', 'expected-status'};

/// Static airport nodes, or members pulled in from providers / all proxies.
bool _hasAirportNodes(GenGroup g) =>
    g.members.any((m) => m is NodeRef) ||
    const ['use', 'include-all', 'include-all-proxies', 'include-all-providers'].any((k) => _truthy(g.spec[k]));

bool _truthy(Object? v) => v == true || (v is List && v.isNotEmpty);

bool _isAuto(GenGroup g) => const {'url-test', 'fallback', 'load-balance'}.contains(g.spec['type']);

/// Groups whose node selectors are dropped when borrowing (shown on the map page).
List<String> groupsWithNodeSelectors(List<GenGroup> groups) =>
    [for (final g in groups) if (_nodeSelectors.any((k) => g.spec[k] != null)) g.name];

/// The lender's main group: the MATCH target, followed down through groups
/// that hold no nodes themselves to the first one that does.
String? mainGroupOf(LenderSkeleton l) {
  final byName = {for (final g in l.groups) g.name: g};
  String? target;
  for (final r in l.rules) {
    if (r.trim().toUpperCase().startsWith('MATCH,')) {
      target = ruleTarget(r);
      break;
    }
  }
  if (target != null && byName.containsKey(target)) {
    final seen = <String>{};
    final queue = [target];
    while (queue.isNotEmpty) {
      final n = queue.removeAt(0);
      if (!seen.add(n)) continue;
      final g = byName[n];
      if (g == null) continue;
      if (_hasAirportNodes(g)) return n;
      queue.addAll(g.members.whereType<GroupRef>().map((r) => r.name));
    }
    return target;
  }
  for (final g in l.groups) {
    if (_hasAirportNodes(g)) return g.name;
  }
  return l.groups.isEmpty ? null : l.groups.first.name;
}

Set<String> _reachable(LenderSkeleton l, String from) {
  final byName = {for (final g in l.groups) g.name: g};
  final seen = <String>{};
  final stack = [from];
  while (stack.isNotEmpty) {
    final n = stack.removeLast();
    if (!seen.add(n)) continue;
    stack.addAll(byName[n]?.members.whereType<GroupRef>().map((r) => r.name) ?? const <String>[]);
  }
  return seen;
}

/// Automatic mode per group (table in SPEC §3.8.2). A group reachable from the
/// main group cannot follow it (that would be a loop), so it gets all nodes.
Map<String, BorrowMode> inferModes(LenderSkeleton l) {
  final main = mainGroupOf(l);
  final underMain = main == null ? const <String>{} : _reachable(l, main);
  return {
    for (final g in l.groups)
      g.name: !_hasAirportNodes(g)
          ? BorrowMode.asIs
          : (g.name == main || underMain.contains(g.name) ? BorrowMode.allNodes : BorrowMode.followMain),
  };
}

class MapSync {
  const MapSync(this.map, this.added, this.removed);
  final Map<String, BorrowEntry> map;
  final List<String> added;
  final List<String> removed;
}

/// Brings a stored map in line with the lender's current groups: new groups
/// are inferred, user-set entries are kept, vanished groups are dropped.
MapSync syncMap(LenderSkeleton l, Map<String, BorrowEntry> stored) {
  final inferred = inferModes(l);
  final out = <String, BorrowEntry>{};
  final added = <String>[];
  for (final g in l.groups) {
    final old = stored[g.name];
    if (old != null && old.userSet) {
      out[g.name] = old;
    } else {
      if (old == null) added.add(g.name);
      out[g.name] = BorrowEntry(inferred[g.name]!);
    }
  }
  final removed = [for (final k in stored.keys) if (!out.containsKey(k)) k];
  return MapSync(out, stored.isEmpty ? const [] : added, removed);
}

/// Builds the borrower's groups and rules (SPEC §3.8.2).
BorrowOutput borrow(LenderSkeleton l, List<GenNode> myNodes, Map<String, BorrowEntry> map) {
  final warnings = <GenIssue>[];
  final main = mainGroupOf(l);
  final underMain = main == null ? const <String>{} : _reachable(l, main);
  final inferred = inferModes(l);
  final mine = {for (final n in myNodes) n.id: n};
  final effective = <String, BorrowMode>{};

  final stripped = groupsWithNodeSelectors(l.groups);
  if (stripped.isNotEmpty) {
    warnings.add(GenIssue(tr('借用'), tr('{0} 原本按名称或 provider 选机场节点，借用时去掉了这些条件', [stripped.join(tr('、'))])));
  }

  final groups = <GenGroup>[];
  for (final g in l.groups) {
    var mode = map[g.name]?.mode ?? inferred[g.name]!;
    if (mode == BorrowMode.followMain && (main == null || g.name == main || underMain.contains(g.name))) {
      mode = BorrowMode.allNodes;
    }
    effective[g.name] = mode;

    final auto = _isAuto(g);
    final nodes = switch (mode) {
      BorrowMode.allNodes => [for (final n in myNodes) if (!auto || !n.stale) NodeRef(n.id)],
      BorrowMode.pick => [
          for (final id in map[g.name]?.nodeIds ?? const <int>[])
            if (mine.containsKey(id) && (!auto || !mine[id]!.stale)) NodeRef(id),
        ],
      _ => const <NodeRef>[],
    };

    var spec = {for (final e in g.spec.entries) if (!_nodeSelectors.contains(e.key)) e.key: e.value};
    final kept = [for (final m in g.members) if (m is! NodeRef) m];
    List<MemberRef> members;
    switch (mode) {
      case BorrowMode.asIs:
        members = kept;
      case BorrowMode.followMain:
        // Following is a choice the user may want to change, so it is a select.
        if (auto) {
          spec = {for (final e in spec.entries) if (!_autoKeys.contains(e.key)) e.key: e.value, 'type': 'select'};
        }
        // The main group comes first, so the group follows the user's
        // choice — unless the lender made a built-in outbound (DIRECT,
        // REJECT) the default on purpose, as for 国内网站: that stays the
        // default and the main group is the next choice. (Before 0.6.8 the
        // main group always came first, which sent domestic traffic such as
        // WeChat abroad.)
        final first = g.members.isEmpty ? null : g.members.first;
        members = first is BuiltinRef
            ? [first, GroupRef(main!), for (final m in kept) if (m != first && m != GroupRef(main)) m]
            : [GroupRef(main!), for (final m in kept) if (m != GroupRef(main)) m];
      case BorrowMode.allNodes:
      case BorrowMode.pick:
        // Nodes go where the airport's nodes were (after sub-groups like 自动选择).
        final at = g.members.indexWhere((m) => m is NodeRef);
        final before = at < 0 ? kept.length : g.members.take(at).where((m) => m is! NodeRef).length;
        members = [...kept.take(before), ...nodes, ...kept.skip(before)];
    }
    groups.add(GenGroup(name: g.name, spec: spec, members: members));
  }

  // Rules that name an airport node directly now go to the main group.
  final groupNames = {for (final g in l.groups) g.name};
  final rules = <String>[];
  var redirected = 0;
  for (final r in l.rules) {
    final t = ruleTarget(r);
    if (t != null && main != null && !groupNames.contains(t) && !builtinOutbounds.contains(t)) {
      rules.add(_replaceRuleTarget(r, main));
      redirected++;
    } else {
      rules.add(r);
    }
  }
  if (redirected > 0) warnings.add(GenIssue(tr('借用'), tr('{0} 条规则直接指向机场节点，已改为「{1}」', [redirected, main])));

  return BorrowOutput(groups, rules, l.ruleProviders, l.extra, warnings, effective);
}

String _replaceRuleTarget(String rule, String nextTarget) {
  final s = rule.trim();
  final upper = s.toUpperCase();
  if (upper.startsWith('AND,') || upper.startsWith('OR,') || upper.startsWith('NOT,')) {
    final close = s.lastIndexOf(')');
    if (close >= 0) {
      final tail = s.substring(close + 1).split(',');
      final idx = tail.indexWhere((e) => e.trim().isNotEmpty);
      if (idx >= 0) {
        tail[idx] = nextTarget;
        return '${s.substring(0, close + 1)}${tail.join(',')}';
      }
    }
  }
  final parts = s.split(',');
  final targetIdx = upper.startsWith('MATCH,') ? 1 : 2;
  if (parts.length > targetIdx) {
    parts[targetIdx] = nextTarget;
    return parts.join(',');
  }
  return rule;
}
