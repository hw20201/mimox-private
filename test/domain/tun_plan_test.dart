import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/domain/clash_profile.dart';
import 'package:mimox/domain/tun_plan.dart';

import '../data/m3_test.dart' show TestCore, hasCore;

void main() {
  const plan = TunPlan(corePort: 41000, user: 'mxabcdef0123', pass: '0123456789abcdef0123456789abcdef', groupPorts: {'游戏': 41001});

  test('listeners: one main, one per forced group, loopback with the account', () {
    final l = plan.listeners;
    expect(l, hasLength(2));
    expect(l[0]['name'], 'mimox-tun');
    expect(l[0].containsKey('proxy'), isFalse);
    expect(l[1]['proxy'], '游戏');
    for (final x in l) {
      expect(x['listen'], '127.0.0.1');
      expect(x['type'], 'socks');
      expect((x['users'] as List).single, {'username': 'mxabcdef0123', 'password': '0123456789abcdef0123456789abcdef'});
    }
  });

  test('rules: actions map to the service; a missing group rejects, never direct', () {
    final rules = [
      const ProcessRule(id: 1, matchKind: 'exe_name', pattern: 'Game.exe', action: 'force_group', targetProfileId: 7, targetGroup: '游戏'),
      const ProcessRule(id: 2, matchKind: 'path_glob', pattern: r'C:\Tools\*.exe', action: 'direct'),
      const ProcessRule(id: 3, matchKind: 'exe_path', pattern: r'C:\a\b.exe', action: 'follow_rules'),
      const ProcessRule(id: 4, matchKind: 'name_glob', pattern: 'spy*.exe', action: 'reject'),
      const ProcessRule(id: 5, matchKind: 'exe_name', pattern: 'Gone.exe', action: 'force_group', targetProfileId: 7, targetGroup: '已删除'),
      const ProcessRule(id: 6, matchKind: 'exe_name', pattern: 'Other.exe', action: 'force_group', targetProfileId: 8, targetGroup: '游戏'),
      const ProcessRule(id: 7, matchKind: 'exe_name', pattern: 'Off.exe', action: 'direct', enabled: false),
    ];
    expect(forcedGroups(rules, 7), {'游戏', '已删除'});
    final m = svcRules(rules, profileId: 7, groups: {'游戏', '节点选择'}, groupPorts: {'游戏': 41001});
    expect([for (final r in m.rules) '${r.kind} ${r.pattern} ${r.action} ${r.port}'], [
      'name Game.exe listener 41001',
      r'path-wildcard C:\Tools\*.exe direct null',
      r'path C:\a\b.exe core null',
      'name-wildcard spy*.exe reject null',
      'name Gone.exe reject null',
      'name Other.exe reject null',
    ]);
    expect(m.problems.keys, {5, 6});
    expect(m.problems[5], contains('已删除'));
  });

  test('the core config with the TUN listeners passes mihomo', () async {
    const base = 'mixed-port: 0\n'
        'proxies:\n  - {name: n1, type: socks5, server: 127.0.0.1, port: 1}\n'
        'proxy-groups:\n  - {name: 游戏, type: select, proxies: [n1, DIRECT]}\n'
        'rules:\n  - MATCH,游戏\n';
    final yaml = withListeners(base, plan.listeners);
    final m = tryLoadYamlMap(yaml)!;
    expect((m['listeners'] as List), hasLength(2));
    // Unchanged without listeners.
    expect(withListeners(base, const []), base);
    if (hasCore) expect(await TestCore().validate(yaml), isNull);
  });

  test('include-children travels with the rule to the service', () {
    final m = svcRules(
      const [ProcessRule(id: 1, matchKind: 'exe_name', pattern: 'Launcher.exe', action: 'direct', children: true)],
      profileId: 1,
      groups: const {},
      groupPorts: const {},
    );
    expect(m.rules.single.children, isTrue);
  });
}
