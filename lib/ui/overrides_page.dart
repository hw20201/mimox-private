import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'mimo_dropdown.dart';
import '../app/providers.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import '../domain/overrides.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'tools_page.dart' show maskSecrets;
import '../l10n/l10n.dart';
import 'adaptive.dart';

String overrideKindLabel(OverrideKind k) => switch (k) {
  OverrideKind.visual => tr('可视化'),
  OverrideKind.merge => tr('YAML 合并'),
  OverrideKind.script => tr('JS 脚本'),
};

/// SPEC §2.6 F-OVR-1…4: list, enable, order, scope.
class OverridesPage extends ConsumerStatefulWidget {
  const OverridesPage({super.key});
  @override
  ConsumerState<OverridesPage> createState() => _OverridesPageState();
}

class _OverridesPageState extends ConsumerState<OverridesPage> {
  List<Override>? _items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final items = await ref.read(appStateProvider).repo.allOverrides();
    if (mounted) setState(() => _items = items);
  }

  Future<void> _change(Future<void> Function() body) async {
    await ref.read(appStateProvider).change(body);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final items = _items;
    final names = {for (final p in s.profiles) p.id: p.name};
    return Scaffold(
      appBar: mimoBar(context, tr('覆写')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          await push(context, const OverrideEditPage());
          await _load();
        },
        icon: const Icon(Icons.add),
        label: Text(tr('新建覆写')),
      ),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
          ? Empty(
              Icons.layers_outlined,
              tr(
                '覆写会在每次生效时叠加到配置上，订阅更新后也不会丢。\n支持 Clash Verge Rev 的 Merge（YAML）和 Script（JS）写法。',
              ),
            )
          : Column(
              children: [
                if (s.lastError != null && s.lastError!.startsWith(tr('覆写')))
                  MaterialBanner(
                    content: Text(s.lastError!),
                    actions: const [SizedBox.shrink()],
                  ),
                ListTile(
                  dense: true,
                  title: Text(
                    tr(
                      '执行顺序：可视化 → YAML 合并 → JS 脚本；同类按列表顺序（可拖动）。端口、控制端点、TUN 开关等由 App 管理，覆写改不了。',
                    ),
                  ),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    padding: const EdgeInsets.only(bottom: 88),
                    itemCount: items.length,
                    onReorderItem: (from, to) {
                      final list = [...items];
                      final it = list.removeAt(from);
                      list.insert(to, it);
                      setState(() => _items = list);
                      _change(
                        () => s.repo.reorderOverrides([
                          for (final o in list) o.id,
                        ]),
                      );
                    },
                    itemBuilder: (context, i) {
                      final o = items[i];
                      return ListTile(
                        key: ValueKey(o.id),
                        leading: Icon(switch (OverrideKind.byId(o.kind)) {
                          OverrideKind.visual => Icons.tune,
                          OverrideKind.merge => Icons.merge_type,
                          OverrideKind.script => Icons.code,
                        }),
                        title: Text(o.name),
                        subtitle: Text(
                          '${overrideKindLabel(OverrideKind.byId(o.kind))} · ${o.profileId == null ? tr('全部配置') : tr('仅「{0}」', [names[o.profileId] ?? '?'])}',
                        ),
                        trailing: Switch(
                          value: o.enabled,
                          onChanged: (v) =>
                              _change(() => s.repo.setOverrideEnabled(o.id, v)),
                        ),
                        onTap: () async {
                          await push(context, OverrideEditPage(existing: o));
                          await _load();
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}

String get _mergeExample => L10n.english ? _mergeExampleEn : _mergeExampleZh;
String get _scriptExample => L10n.english ? _scriptExampleEn : _scriptExampleZh;
String get _visualExample => L10n.english ? _visualExampleEn : _visualExampleZh;

const _mergeExampleEn =
    '''# Clash Verge Rev Merge: mappings merge deeply, lists are replaced
# List inserts: prepend-rules / append-rules (goes before MATCH)
#               prepend-proxies / append-proxies / prepend-proxy-groups / append-proxy-groups
# Also: +rules (prepend), rules+ (append), dns! (replace as a whole)
prepend-rules:
  - DOMAIN-SUFFIX,openai.com,DIRECT
''';

const _scriptExampleEn = '''// Same signature as Clash Verge Rev; no files, network or timers; at most 1 second
function main(config, profileName) {
  console.log("profile:", profileName, "nodes:", (config.proxies || []).length);
  config.rules = ["DOMAIN-SUFFIX,openai.com,DIRECT", ...(config.rules || [])];
  return config;
}
''';

const _visualExampleEn = '''# Visual override (as YAML). Keys:
# prependRules / appendRules / deleteRules
# prependProxies / appendProxies / deleteProxies
# addGroups / patchGroups (fields by group name) / deleteGroups
# dns / sniffer / hosts / tun (parameters such as stack and mtu only)
appendRules:
  - DOMAIN-SUFFIX,example.com,DIRECT
''';

const _mergeExampleZh = '''# Clash Verge Rev 的 Merge 写法：映射深度合并，列表整体替换
# 列表插入：prepend-rules / append-rules（插在 MATCH 之前）
#          prepend-proxies / append-proxies / prepend-proxy-groups / append-proxy-groups
# 也支持 +rules（前插）、rules+（后插）、dns!（整体替换）
prepend-rules:
  - DOMAIN-SUFFIX,openai.com,DIRECT
''';

const _scriptExampleZh = '''// 与 Clash Verge Rev 相同的签名；没有文件、网络和定时器，最多运行 1 秒
function main(config, profileName) {
  console.log("配置：", profileName, "节点数：", (config.proxies || []).length);
  config.rules = ["DOMAIN-SUFFIX,openai.com,DIRECT", ...(config.rules || [])];
  return config;
}
''';

const _visualExampleZh = '''# 可视化覆写（YAML 形式）。可用的键：
# prependRules / appendRules / deleteRules
# prependProxies / appendProxies / deleteProxies
# addGroups / patchGroups（按组名修改字段）/ deleteGroups
# dns / sniffer / hosts / tun（只能改 stack、mtu 等参数）
appendRules:
  - DOMAIN-SUFFIX,example.com,DIRECT
''';

/// Editor with a dry-run preview of the final config (SPEC §3.11).
class OverrideEditPage extends ConsumerStatefulWidget {
  const OverrideEditPage({super.key, this.existing});
  final Override? existing;
  @override
  ConsumerState<OverrideEditPage> createState() => _OverrideEditPageState();
}

class _OverrideEditPageState extends ConsumerState<OverrideEditPage> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _content = TextEditingController(
    text: widget.existing?.content ?? _mergeExample,
  );
  late OverrideKind _kind = widget.existing == null
      ? OverrideKind.merge
      : OverrideKind.byId(widget.existing!.kind);
  late int? _profileId = widget.existing?.profileId;
  bool _busy = false;
  String? _result;
  String? _error;
  List<String> _logs = const [];

  bool get _isExample => const [
    _mergeExampleZh,
    _scriptExampleZh,
    _visualExampleZh,
    _mergeExampleEn,
    _scriptExampleEn,
    _visualExampleEn,
  ].contains(_content.text);

  void _setKind(OverrideKind k) {
    setState(() {
      if (_content.text.trim().isEmpty || _isExample) {
        _content.text = switch (k) {
          OverrideKind.merge => _mergeExample,
          OverrideKind.script => _scriptExample,
          OverrideKind.visual => _visualExample,
        };
      }
      _kind = k;
    });
  }

  OverrideItem get _draft => OverrideItem(
    id: widget.existing?.id ?? -1,
    name: _name.text.trim().isEmpty ? tr('未命名') : _name.text.trim(),
    kind: _kind,
    content: _content.text,
    priority: widget.existing?.priority ?? 1 << 30,
  );

  /// Runs the stored overrides with this one replaced by the draft.
  Future<void> _preview() async {
    final s = ref.read(appStateProvider);
    final target = _profileId ?? s.active?.id;
    if (target == null) return;
    setState(() => _busy = true);
    final others = [
      for (final o in await s.repo.overridesFor(target))
        if (o.id != widget.existing?.id) o,
    ];
    final out = await s.preview(
      overrides: [...others, _draft],
      profileId: target,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _logs = out?.scriptLogs[_draft.id] ?? const [];
      _error = out == null || out.ok
          ? null
          : tr('{0}：{1}', [out.layer, out.error]);
      _result = out?.gen?.yaml;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final s = ref.read(appStateProvider);
    final name = _name.text.trim();
    if (name.isEmpty) {
      snack(context, tr('请填写名称'));
      return;
    }
    setState(() => _busy = true);
    try {
      await s.change(() async {
        await s.repo.saveOverride(
          id: widget.existing?.id,
          name: name,
          kind: _kind,
          content: _content.text,
          profileId: _profileId,
          enabled: widget.existing?.enabled ?? true,
        );
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (s.lastError != null) {
      snack(context, tr('已保存，但生效失败：{0}', [s.lastError]));
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> _delete() async {
    final s = ref.read(appStateProvider);
    if (!await confirm(
      context,
      tr('删除覆写？'),
      tr('「{0}」会被删除。', [widget.existing!.name]),
      ok: tr('删除'),
      danger: true,
    )) {
      return;
    }
    await s.change(() => s.repo.deleteOverride(widget.existing!.id));
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final profiles = [for (final p in s.profiles) p];
    return Scaffold(
      appBar: mimoBar(context, widget.existing == null ? tr('新建覆写') : tr('编辑覆写'),
        actions: [
          if (widget.existing != null)
            IconButton(
              tooltip: tr('删除'),
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline),
            ),
          TextButton(onPressed: _busy ? null : _preview, child: Text(tr('预览'))),
          TextButton(onPressed: _busy ? null : _save, child: Text(tr('保存'))),
        ],
      ),
      body: AdaptiveListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _name,
            decoration: InputDecoration(labelText: tr('名称')),
          ),
          const SizedBox(height: 12),
          SegmentedButton<OverrideKind>(
            segments: [
              for (final k in OverrideKind.values)
                ButtonSegment(value: k, label: Text(overrideKindLabel(k))),
            ],
            selected: {_kind},
            onSelectionChanged: (v) => _setKind(v.single),
          ),
          const SizedBox(height: 12),
          MimoDropdownField<int?>(
            initialValue: _profileId,
            decoration: InputDecoration(labelText: tr('作用范围')),
            items: [
              DropdownMenuItem(value: null, child: Text(tr('全部配置'))),
              for (final p in profiles)
                DropdownMenuItem(
                  value: p.id,
                  child: Text(tr('仅「{0}」', [p.name])),
                ),
            ],
            onChanged: (v) => setState(() => _profileId = v),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _content,
            maxLines: null,
            minLines: 12,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: InputDecoration(
              labelText: _kind == OverrideKind.script ? 'JavaScript' : 'YAML',
              alignLabelWithHint: true,
              border: const OutlineInputBorder(),
            ),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_error != null)
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(_error!),
              ),
            ),
          if (_logs.isNotEmpty) ...[
            const SectionTitle('console.log'),
            SelectableText(
              _logs.join('\n'),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ],
          if (_result != null && _error == null) ...[
            SectionTitle(
              tr('预览：最终配置'),
              trailing: IconButton(
                icon: const Icon(Icons.copy),
                onPressed: () =>
                    copyText(context, maskSecrets(_result!), what: tr('配置文本')),
              ),
            ),
            SelectableText(
              maskSecrets(_result!),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }
}
