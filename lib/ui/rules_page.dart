import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'mimo_dropdown.dart';
import '../app/app_state.dart';
import '../app/geodata.dart';
import '../app/providers.dart';
import '../core_bridge/mihomo_api.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import '../domain/clash_profile.dart';
import '../domain/member_ref.dart';
import 'common.dart';
import 'borrow_page.dart';
import 'earth/earth_page.dart' show reloadGeoIpFromFile;
import '../l10n/l10n.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_tiles.dart';

/// SPEC §2.5: effective rules (F-RUL-1), user rules (F-RUL-3), unreachable
/// rules (F-RUL-5), rule providers (F-RUL-6).
class RulesPage extends ConsumerStatefulWidget {
  const RulesPage({super.key});
  @override
  ConsumerState<RulesPage> createState() => _RulesPageState();
}

class _RulesPageState extends ConsumerState<RulesPage> {
  List<Rule>? _mine;
  List<String>? _effective;
  List<RuleProviderInfo>? _providers;
  List<GeodataFileStatus>? _geodata;
  String _q = '';
  String? _error;
  final _updating = <String>{};
  bool _updatingGeodata = false;
  String? _geoProgress;
  (int?, int, bool)? _loadedKey;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = ref.read(appStateProvider);
    final geodata = await s.geodataInfo();
    final p = s.active;
    if (p == null) {
      if (mounted) setState(() => _geodata = geodata);
      return;
    }
    final mine = await s.repo.userRules(p.id);
    List<String>? eff;
    String? err;
    // The generated config is the source of truth for order; the core only
    // reports parsed rules (and hides sub-rules), so prefer the config.
    final out = await s.preview();
    if (out?.gen?.yaml != null) {
      eff = [
        for (final r
            in (tryLoadYamlMap(out!.gen!.yaml!)?['rules'] as List? ?? const []))
          '$r',
      ];
    }
    if (out != null && !out.ok) err = tr('{0}：{1}', [out.layer, out.error]);
    List<RuleProviderInfo>? providers;
    try {
      providers = await s.api?.ruleProviders();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _mine = mine;
        _effective = eff;
        _providers = providers;
        _geodata = geodata;
        _error = err;
      });
    }
  }

  Future<void> _updateGeodata(AppState s) async {
    if (_updatingGeodata) return;
    setState(() {
      _updatingGeodata = true;
      _geoProgress = tr('正在连接 MetaCubeX...');
    });
    var lastUi = 0;
    try {
      final updated = await s.refreshGeodata(
        onProgress: (name, received, total) {
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastUi < 120 && received != total) return;
          lastUi = now;
          if (!mounted) return;
          final detail = total > 0
              ? '${(received * 100 / total).clamp(0, 100).round()}%'
              : fmtBytes(received);
          setState(() => _geoProgress = tr('正在下载 {0} ({1})', [name, detail]));
        },
      );
      unawaited(reloadGeoIpFromFile(s.geodataFile('geoip.metadb')));
      if (mounted) {
        setState(() => _geodata = updated);
        snack(context, s.running ? tr('GeoData 已更新并重新加载') : tr('GeoData 已更新'));
      }
    } catch (e) {
      if (mounted) snack(context, tr('GeoData 更新失败：{0}', [e]));
    } finally {
      if (mounted) {
        setState(() {
          _updatingGeodata = false;
          _geoProgress = null;
        });
      }
    }
  }

  Future<void> _change(Future<void> Function() body) async {
    await ref.read(appStateProvider).change(body);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final key = (s.active?.id, s.dataRevision, s.running);
    if (_loadedKey != key) {
      _loadedKey = key;
      Future.microtask(() {
        if (mounted) _load();
      });
    }
    return DefaultTabController(
      length: 3,
      child: MimoPageScaffold(
        appBar: mimoBar(
          context,
          tr('规则'),
          actions: [
            if (s.libraryId != null)
              prism.TextButton(
                onPressed: s.busy
                    ? null
                    : () async {
                        await push(
                          context,
                          BorrowPage(profileId: s.libraryId!),
                        );
                        if (mounted) await _load();
                      },
                child: Text(tr('节点库分流')),
              ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(text: tr('我的规则')),
              Tab(text: tr('生效规则')),
              Tab(text: tr('规则集')),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton(
          tooltip: tr('添加规则'),
          onPressed: s.active == null
              ? null
              : () async {
                  if (await showRuleDialog(context, s) != null) await _load();
                },
          child: const Icon(Icons.add),
        ),
        body: TabBarView(
          children: [
            Builder(builder: (context) => _mineTab(context, s)),
            Builder(builder: (context) => _effectiveTab(context)),
            Builder(builder: (context) => _providersTab(context, s)),
          ],
        ),
      ),
    );
  }

  Widget _mineTab(BuildContext context, AppState s) {
    if (s.active == null) {
      return Padding(
        padding: MimoPageInsets.padding(context),
        child: Empty(Icons.rule, tr('请先在配置页选择一个配置')),
      );
    }
    final mine = _mine;
    if (mine == null) {
      return Padding(
        padding: MimoPageInsets.padding(context),
        child: const Center(child: prism.ActivityIndicator()),
      );
    }
    if (mine.isEmpty) {
      return Padding(
        padding: MimoPageInsets.padding(context),
        child: Empty(
          Icons.rule,
          tr('还没有自己的规则。\n自己的规则叠加在当前配置上，订阅更新后也保留；\n默认插在最后一条 MATCH 之前。'),
        ),
      );
    }
    return ReorderableListView.builder(
      padding: MimoPageInsets.padding(
        context,
        const EdgeInsets.only(bottom: 88),
      ),
      itemCount: mine.length,
      onReorderItem: (from, to) {
        final list = [...mine];
        final it = list.removeAt(from);
        list.insert(to, it);
        setState(() => _mine = list);
        _change(() => s.repo.reorderUserRules([for (final r in list) r.id]));
      },
      itemBuilder: (context, i) {
        final r = mine[i];
        return PrismTile(
          key: ValueKey(r.id),
          title: Text(
            r.raw,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          ),
          subtitle: Text(
            [
              r.position == 'prepend' ? tr('放在配置规则之前') : tr('放在 MATCH 之前'),
              r.profileId == null ? tr('全部配置') : tr('仅当前配置'),
            ].join(' · '),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              MimoSwitch(
                value: r.enabled,
                onChanged: (v) =>
                    _change(() => s.repo.updateUserRule(r.id, enabled: v)),
              ),
              prism.IconButton(
                tooltip: tr('删除'),
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _change(() => s.repo.deleteUserRule(r.id)),
              ),
            ],
          ),
          onTap: () async {
            if (await showRuleDialog(context, s, existing: r) != null) {
              await _load();
            }
          },
        );
      },
    );
  }

  Widget _effectiveTab(BuildContext context) {
    final eff = _effective;
    if (eff == null) {
      return Padding(
        padding: MimoPageInsets.padding(context),
        child: Empty(Icons.rule, _error ?? tr('没有可用的配置')),
      );
    }
    final terminal = eff.indexWhere(
      (r) => r.toUpperCase().startsWith('MATCH,'),
    );
    final q = _q.toLowerCase();
    final cs = Theme.of(context).colorScheme;
    final shown = [
      for (final (i, r) in eff.indexed)
        if (q.isEmpty || r.toLowerCase().contains(q)) (i, r),
    ];
    return Padding(
      padding: MimoPageInsets.padding(context),
      child: Column(
        children: [
          if (_error != null)
            // Kept Material: prism has no inline page banner (its Banner is a
            // transient overlay host).
            MaterialBanner(
              content: Text(_error!),
              actions: const [SizedBox.shrink()],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: prism.SearchField(
              hintText: tr('搜索 {0} 条规则', [eff.length]),
              onChanged: (v) => setState(() => _q = v.trim()),
            ),
          ),
          if (terminal >= 0 && terminal < eff.length - 1)
            PrismTile(
              leading: Icon(Icons.warning_amber, color: cs.tertiary),
              title: Text(
                tr('MATCH 之后还有 {0} 条规则，它们永远不会命中', [eff.length - terminal - 1]),
              ),
            ),
          Expanded(
            child: MimoScrollEdges(
              bottom: false,
              child: ListView.builder(
                padding: const EdgeInsets.only(bottom: 88),
                itemCount: shown.length,
                itemBuilder: (context, k) {
                  final (i, r) = shown[k];
                  final dead = terminal >= 0 && i > terminal;
                  return Container(
                    color: dead
                        ? cs.tertiaryContainer.withValues(alpha: 0.5)
                        : null,
                    child: PrismTile(
                      leading: Text(
                        '${i + 1}',
                        style: TextStyle(color: cs.outline, fontSize: 11),
                      ),
                      title: Text(
                        r,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                      subtitle: dead ? Text(tr('不可达')) : null,
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _providersTab(BuildContext context, AppState s) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final geo = _geodata ?? const <GeodataFileStatus>[];
    final list = _providers ?? const <RuleProviderInfo>[];
    return ListView(
      padding: MimoPageInsets.padding(
        context,
        const EdgeInsets.only(bottom: 88),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('离线地理库（GeoData）'), style: tt.titleSmall),
                    Text(
                      _geoProgress ??
                          tr('来自 MetaCubeX/meta-rules-dat，更新前自动校验 SHA-256'),
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              prism.FilledButton.icon(
                onPressed: _updatingGeodata ? null : () => _updateGeodata(s),
                icon: _updatingGeodata
                    ? const prism.ActivityIndicator(size: 16)
                    : const Icon(Icons.download_outlined, size: 18),
                label: Text(_updatingGeodata ? tr('更新中') : tr('一键更新')),
              ),
            ],
          ),
        ),
        if (_updatingGeodata)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: prism.LinearProgressIndicator(),
          ),
        for (final g in geo)
          PrismTile(
            leading: const Icon(Icons.public_outlined),
            title: Text(g.name),
            subtitle: Text(
              g.exists
                  ? tr('{0} · 更新于 {1}', [
                      fmtBytes(g.size),
                      fmtTime(g.modifiedAt?.millisecondsSinceEpoch),
                    ])
                  : tr('尚未安装'),
            ),
          ),
        const prism.Divider(height: 24),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Text(tr('在线规则集'), style: tt.titleSmall),
        ),
        if (s.api == null)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(
                tr('连接后显示规则集和更新时间'),
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          )
        else if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(
                tr('当前配置没有规则集'),
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          )
        else
          for (final p in list)
            PrismTile(
              title: Text(p.name),
              subtitle: Text(
                tr('{0} · {1} · {2} 条 · {3}', [
                  p.behavior,
                  p.vehicle,
                  p.count,
                  p.updatedAt == null
                      ? tr('未更新')
                      : fmtTime(p.updatedAt!.millisecondsSinceEpoch),
                ]),
              ),
              trailing: _updating.contains(p.name)
                  ? const prism.ActivityIndicator(size: 20)
                  : prism.IconButton(
                      tooltip: tr('更新'),
                      icon: const Icon(Icons.refresh),
                      onPressed: p.vehicle.toLowerCase() == 'inline'
                          ? null
                          : () async {
                              setState(() => _updating.add(p.name));
                              try {
                                await s.api?.updateRuleProvider(p.name);
                              } catch (e) {
                                if (context.mounted) {
                                  snack(context, tr('更新失败：{0}', [e]));
                                }
                              }
                              _updating.remove(p.name);
                              await _load();
                            },
                    ),
            ),
      ],
    );
  }
}

const ruleTypes = [
  'DOMAIN-SUFFIX',
  'DOMAIN',
  'DOMAIN-KEYWORD',
  'DOMAIN-REGEX',
  'GEOSITE',
  'IP-CIDR',
  'IP-CIDR6',
  'GEOIP',
  'IP-ASN',
  'SRC-IP-CIDR',
  'DST-PORT',
  'SRC-PORT',
  'PROCESS-NAME',
  'PROCESS-PATH',
  'PACKAGE-NAME',
  'NETWORK',
  'RULE-SET',
];
const _ipTypes = {'IP-CIDR', 'IP-CIDR6', 'GEOIP', 'IP-ASN', 'RULE-SET'};

/// Add or edit a user rule (F-RUL-3); [type] / [payload] prefill it (F-RUL-4).
/// Returns the saved rule text, or null when cancelled.
Future<String?> showRuleDialog(
  BuildContext context,
  AppState s, {
  Rule? existing,
  String? type,
  String? payload,
}) async {
  final groups = [
    for (final g
        in (await s.preview())?.gen?.config['proxy-groups'] as List? ??
            const [])
      '${(g as Map)['name']}',
  ];
  final targets = [...groups, ...builtinOutbounds];
  var t = type ?? 'DOMAIN-SUFFIX';
  var p = payload ?? '';
  var target = targets.firstOrNull ?? 'DIRECT';
  var noResolve = false;
  var position = 'append';
  var global = false;
  if (existing != null) {
    final parts = existing.raw.split(',').map((e) => e.trim()).toList();
    if (parts.length >= 3) {
      t = parts[0];
      p = parts[1];
      target = parts[2];
      noResolve = parts.skip(3).contains('no-resolve');
    }
    position = existing.position;
    global = existing.profileId == null;
  }
  if (!targets.contains(target)) targets.insert(0, target);
  if (!context.mounted) return null;
  final payloadCtl = TextEditingController(text: p);
  final result = await prism.showFloatingDialog<String>(
    context: context,
    child: StatefulBuilder(
      builder: (c, set) => prism.AlertDialog(
        title: existing == null ? tr('添加规则') : tr('编辑规则'),
        hasFields: true,
        actions: [
          prism.TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(tr('取消')),
          ),
          prism.FilledButton(
            onPressed: () {
              final v = payloadCtl.text.trim();
              if (v.isEmpty || v.contains(',')) return;
              Navigator.pop(
                c,
                [
                  t,
                  v,
                  target,
                  if (noResolve && _ipTypes.contains(t)) 'no-resolve',
                ].join(','),
              );
            },
            child: Text(tr('保存')),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MimoDropdownField<String>(
              initialValue: ruleTypes.contains(t) ? t : null,
              decoration: InputDecoration(labelText: tr('类型')),
              items: [
                for (final x in ruleTypes)
                  DropdownMenuItem(value: x, child: Text(x)),
              ],
              onChanged: (v) => set(() => t = v!),
            ),
            // prism's InputDecoration has no floating label: the label sits
            // above the field, the example stays as its hint.
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(tr('内容'), style: prism.AppTextStyle.footnote.of(c)),
              ),
            ),
            prism.TextField(
              controller: payloadCtl,
              decoration: prism.InputDecoration(hintText: tr('例如 example.com')),
            ),
            const SizedBox(height: 12),
            MimoDropdownField<String>(
              initialValue: target,
              decoration: InputDecoration(labelText: tr('走哪个策略组')),
              items: [
                for (final x in targets)
                  DropdownMenuItem(
                    value: x,
                    child: Text(x, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) => set(() => target = v!),
            ),
            if (_ipTypes.contains(t))
              PrismTile(
                leading: prism.Checkbox(
                  value: noResolve,
                  onChanged: (v) => set(() => noResolve = v!),
                ),
                title: Text(tr('no-resolve（不为匹配而解析域名）')),
                onTap: () => set(() => noResolve = !noResolve),
              ),
            MimoDropdownField<String>(
              initialValue: position,
              decoration: InputDecoration(labelText: tr('位置')),
              items: [
                DropdownMenuItem(
                  value: 'append',
                  child: Text(tr('最后一条 MATCH 之前')),
                ),
                DropdownMenuItem(value: 'prepend', child: Text(tr('所有配置规则之前'))),
              ],
              onChanged: (v) => set(() => position = v!),
            ),
            PrismSwitchTile(
              title: Text(tr('用于全部配置')),
              value: global,
              onChanged: (v) => set(() => global = v),
            ),
          ],
        ),
      ),
    ),
  );
  if (result == null) return null;
  final profileId = global ? null : s.active?.id;
  await s.change(() async {
    if (existing == null) {
      await s.repo.addUserRule(profileId, result, position: position);
    } else {
      await s.repo.updateUserRule(existing.id, raw: result, position: position);
      if ((existing.profileId == null) != global) {
        await s.repo.deleteUserRule(existing.id);
        await s.repo.addUserRule(profileId, result, position: position);
      }
    }
  });
  if (context.mounted && s.lastError != null) {
    snack(context, tr('已保存，但生效失败：{0}', [s.lastError]));
  }
  return result;
}
