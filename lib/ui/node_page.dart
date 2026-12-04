import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app/app_state.dart';
import '../app/config_applier.dart' show XrayPluginStatus;
import '../app/providers.dart';
import '../data/db.dart';
import '../data/profile_repo.dart' show xrayOf, isAutoEngine, engineRun;
import '../domain/engine_capability.dart' show EngineIssueCode;
import '../domain/engine_issue_presenter.dart';
import '../domain/engine_policy.dart' show engineAuto, engineAutoXray, EngineRun, OnMihomo, OnXray, EngineBlocked;
import '../domain/share_link.dart';
import '../domain/xray.dart';
import '../domain/yaml_writer.dart';
import 'common.dart';
import 'node_form.dart';
import 'theme.dart' show Mimo;
import 'widgets.dart' show EngineTag;
import '../l10n/l10n.dart';
import 'adaptive.dart';

/// One node: remark, favourite, export (link / QR / YAML, F-PRX-8), edit.
class NodePage extends ConsumerStatefulWidget {
  const NodePage({super.key, required this.nodeId});
  final int nodeId;
  @override
  ConsumerState<NodePage> createState() => _NodePageState();
}

class _NodePageState extends ConsumerState<NodePage> {
  Node? _n;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool _loaded = false;

  Future<void> _load() async {
    final n = await ref.read(appStateProvider).repo.node(widget.nodeId);
    if (mounted) {
      setState(() {
        _n = n;
        _loaded = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final n = _n;
    if (n == null) {
      return Scaffold(
        appBar: AppBar(),
        body: _loaded
            ? Empty(Icons.error_outline, tr('节点已不存在'))
            : const Center(child: CircularProgressIndicator()),
      );
    }
    final spec = s.repo.effectiveSpec(n);
    final xray = xrayOf(n);
    final xrayOnly = n.mihomoSpec == null;
    // Where the node runs as things stand (M2-ENG-01 / M2-5): the user's choice,
    // what each engine can run, and the probed plugin status.
    final pluginStatus = s.applier.xrayPluginStatus;
    final run = engineRun(
      n,
      xrayPlugin: !s.applier.xrayPluginMissing,
      pluginIssue: pluginStatus == XrayPluginStatus.incompatible
          ? EngineIssueCode.pluginIncompatible
          : EngineIssueCode.pluginMissing,
      pluginVersion: s.applier.xrayPluginVersion,
    );
    final xrayLink = xrayOnly && xray != null
        ? xrayToLink(xray, name: n.remark ?? n.upstreamName)
        : null;
    final export = xrayOnly
        ? ExportResult(xrayLink, const [])
        : exportShareLink(spec);
    final yaml = toYaml({
      'proxies': [spec],
    });
    final t = Theme.of(context);
    final isLib = n.source == 'user';
    final liveName = s.gen?.nameByNodeId[n.id];

    return Scaffold(
      appBar: AppBar(
        title: Text(n.remark ?? n.upstreamName),
        actions: [
          IconButton(
            tooltip: n.hidden ? tr('在代理页显示') : tr('在代理页隐藏'),
            icon: Icon(n.hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded),
            onPressed: () async {
              await s.repo.setHidden(n.id, !n.hidden);
              await _load();
              await s.reloadNodeIndex();
            },
          ),
          IconButton(
            tooltip: n.favorite ? tr('取消收藏') : tr('收藏'),
            icon: Icon(n.favorite ? Icons.star : Icons.star_border),
            onPressed: () async {
              await s.repo.setFavorite(n.id, !n.favorite);
              await _load();
              await s.reloadNodeIndex();
            },
          ),
        ],
      ),
      body: AdaptiveListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text('${spec['type']}  ${spec['server']}:${spec['port']}'),
            subtitle: Text(
              [
                isLib ? tr('节点库') : tr('订阅节点'),
                if (run is OnXray) tr('由 Xray 运行'),
                if (run is EngineBlocked) tr('现在不能运行'),
                if (n.stale) tr('已从订阅移除'),
                if (n.userPatch != null) tr('有你的修改'),
              ].join(' · '),
            ),
            trailing: liveName == null
                ? null
                : TextButton(
                    onPressed: () => s.testOne(liveName),
                    child:
                        s.delays[liveName] == null &&
                            !s.testing.contains(liveName)
                        ? Text(tr('测速'))
                        : DelayText(
                            s.delays[liveName],
                            testing: s.testing.contains(liveName),
                          ),
                  ),
          ),
          ListTile(
            leading: const Icon(Icons.edit_note),
            title: Text(tr('备注')),
            subtitle: Text(n.remark ?? tr('未设置（显示原名「{0}」）', [n.upstreamName])),
            onTap: () async {
              final v = await promptText(
                context,
                tr('备注'),
                initial: n.remark,
                hint: n.upstreamName,
              );
              if (v == null) return;
              await s.editNodes(() => s.repo.setRemark(n.id, v));
              await _load();
            },
          ),
          ..._engine(context, s, n, run, isLib),
          SectionTitle(tr('导出')),
          if (export.link != null) ...[
            ListTile(
              leading: const Icon(Icons.link),
              title: Text(
                export.link!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: t.textTheme.bodySmall,
              ),
              trailing: IconButton(
                icon: const Icon(Icons.copy),
                onPressed: () =>
                    copyText(context, export.link!, what: tr('链接')),
              ),
            ),
            if (export.lostFields.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  tr('链接里放不下这些字段，对方导入后会缺失：{0}。需要完整信息请用 YAML。', [
                    export.lostFields.join(tr('、')),
                  ]),
                  style: TextStyle(color: t.colorScheme.tertiary, fontSize: 12),
                ),
              ),
            ListTile(
              leading: const Icon(Icons.qr_code_2),
              title: Text(tr('二维码')),
              onTap: () => showDialog<void>(
                context: context,
                builder: (c) => AlertDialog(
                  content: SizedBox(
                    width: 280,
                    height: 280,
                    child: QrImageView(
                      data: export.link!,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ] else if (xrayOnly)
            ListTile(
              leading: const Icon(Icons.link_off),
              title: Text(tr('这个 Xray 出站放不进分享链接，可以复制它的 JSON')),
            )
          else
            ListTile(
              leading: const Icon(Icons.link_off),
              title: Text(tr('这种节点没有通用的分享链接格式，可以导出 YAML')),
            ),
          if (!xrayOnly)
            ListTile(
              leading: const Icon(Icons.data_object),
              title: Text(tr('复制为 YAML')),
              onTap: () => copyText(context, yaml, what: 'YAML'),
            ),
          if (xray != null)
            ListTile(
              leading: const Icon(Icons.data_object),
              title: Text(tr('复制 Xray 出站 JSON')),
              onTap: () => copyText(
                context,
                const JsonEncoder.withIndent('  ').convert(xray),
                what: 'JSON',
              ),
            ),
          SectionTitle(tr('编辑')),
          if (!xrayOnly)
            ListTile(
              leading: const Icon(Icons.tune),
              title: Text(tr('编辑参数')),
              subtitle: Text(isLib ? tr('直接修改节点') : tr('修改会单独保存，订阅更新后依然生效')),
              onTap: () async {
                await push(context, NodeFormPage(nodeId: n.id));
                await _load();
              },
            ),
          if (xray != null && isLib)
            ListTile(
              leading: const Icon(Icons.code),
              title: Text(tr('编辑 Xray 出站')),
              subtitle: Text(
                xrayOnly
                    ? tr('这个节点只有 Xray 能运行，按 JSON 编辑')
                    : tr('只改 Xray 运行时用的出站，mihomo 的参数不变'),
              ),
              onTap: () async {
                final o = await push<Map<String, Object?>>(
                  context,
                  XrayOutboundEditor(initial: xray),
                );
                if (o == null) return;
                await s.saveXrayOutbound(n.id, o);
                await _load();
              },
            ),
          if (!isLib && n.userPatch != null)
            ListTile(
              leading: const Icon(Icons.restore),
              title: Text(tr('还原为订阅原始值')),
              onTap: () async {
                await s.editNodes(() => s.repo.clearPatch(n.id));
                await _load();
              },
            ),
          if (isLib || n.stale)
            ListTile(
              leading: Icon(Icons.delete_outline, color: t.colorScheme.error),
              title: Text(
                tr('删除'),
                style: TextStyle(color: t.colorScheme.error),
              ),
              onTap: () async {
                if (!await confirm(
                  context,
                  tr('删除节点？'),
                  tr('它在各个策略组里的引用和选择也会删除。'),
                  ok: tr('删除'),
                  danger: true,
                )) {
                  return;
                }
                await s.editNodes(() => s.repo.deleteNodes([n.id]));
                if (context.mounted) Navigator.pop(context);
              },
            ),
        ],
      ),
    );
  }

  /// F-PRX-12: where the node runs now ([run], the only source of that) and,
  /// apart from it, the engine the user chose. A choice that cannot run
  /// stays shown with its reason and can always be changed; nothing here
  /// changes it by itself. Before the core has said whether the Xray plugin
  /// is there, Xray is where the node is meant to run, not where it runs.
  List<Widget> _engine(
    BuildContext context,
    AppState s,
    Node n,
    EngineRun run,
    bool isLib,
  ) {
    final t = Theme.of(context);
    final muted = TextStyle(
      color: t.colorScheme.onSurfaceVariant,
      fontSize: 12,
    );
    final auto = isAutoEngine(n);
    if (n.xrayOutbound == null && run is OnMihomo) {
      // Only mihomo can run it. A node from a Clash config may still fit an
      // Xray outbound.
      final generated = isLib
          ? xrayOutboundFromMihomo(s.repo.effectiveSpec(n))
          : null;
      if (generated == null) return const [];
      return [
        SectionTitle(tr('运行引擎')),
        ListTile(
          leading: const Icon(Icons.extension_outlined),
          title: Text(tr('也让 Xray 能运行它')),
          subtitle: Text(tr('按节点参数生成一份 Xray 出站，之后可以切换引擎')),
          onTap: () async {
            await s.saveXrayOutbound(n.id, generated);
            await _load();
          },
        ),
      ];
    }
    final status = switch (run) {
      OnMihomo() => ListTile(
        leading: const Icon(Icons.memory_rounded),
        title: Text(tr('当前由 {0} 运行', ['mihomo'])),
        trailing: const EngineTag(xray: false),
      ),
      OnXray() when s.applier.xrayPluginFound == null => ListTile(
        leading: const Icon(Icons.memory_rounded),
        title: Text(tr('计划由 {0} 运行', ['Xray'])),
        subtitle: Text(tr('还没有确认本机有 Xray 插件：连接或应用配置时会检查')),
        trailing: const EngineTag(xray: true),
      ),
      OnXray() when s.applier.xrayPluginStatus == XrayPluginStatus.unknown => ListTile(
        leading: const Icon(Icons.memory_rounded),
        title: Text(tr('当前由 {0} 运行', ['Xray'])),
        subtitle: Text(tr('无法识别 Xray 插件版本，已按兼容模式运行；如遇节点异常请更新 Xray 插件')),
        trailing: const EngineTag(xray: true),
      ),
      OnXray() => ListTile(
        leading: const Icon(Icons.memory_rounded),
        title: Text(tr('当前由 {0} 运行', ['Xray'])),
        trailing: const EngineTag(xray: true),
      ),
      EngineBlocked(:final issue) => ListTile(
        leading: Icon(Icons.block_rounded, color: Mimo.of(context).bad),
        title: Text(tr('现在不能运行')),
        subtitle: Text(issue.explain(n.remark ?? n.upstreamName)),
      ),
    };
    // Why it runs where it does: by [run] first, so it never says another
    // engine than the status (blocked: the status says why).
    final why = switch (run) {
      EngineBlocked() => null,
      OnXray() when n.mihomoSpec == null => tr('mihomo 不能运行这个节点，只能由 Xray 插件运行'),
      OnXray() when !auto => tr('你选了 Xray：mihomo 把这个节点的流量交给本机的 Xray 进程。'),
      OnXray() when n.engine == engineAutoXray => tr('自动：mihomo 连不上这个节点，Xray 可以，所以改由 Xray 运行。'),
      OnXray() => tr('自动：这个节点用 xhttp 传输，由 Xray 运行更可靠。'),
      OnMihomo() when !auto => tr('你选了 mihomo：不会自动换成 Xray。'),
      OnMihomo() when n.engine == engineAutoXray =>
        tr('自动：之前因为 mihomo 连不上改由 Xray 运行；本机现在没有 Xray 插件，暂时由 mihomo 运行。'),
      OnMihomo() when s.applier.xrayPluginStatus == XrayPluginStatus.incompatible =>
        tr('自动：Xray 插件版本（{0}）不兼容，由 mihomo 运行，不会自动试 Xray。', [s.applier.xrayPluginVersion ?? '?']),
      OnMihomo() when s.applier.xrayPluginMissing => tr('自动：本机没有 Xray 插件，由 mihomo 运行，不会自动试 Xray。'),
      OnMihomo() => tr('自动：由 mihomo 运行（更省电）。测速或连接时 mihomo 连不上，会自动试 Xray。'),
    };
    // The choice: offered when there is one to make, or one to take back.
    // An engine without the node's parameters is offered only to leave it.
    final choose = !auto || (n.mihomoSpec != null && n.xrayOutbound != null);
    return [
      SectionTitle(tr('运行引擎')),
      status,
      if (choose)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: SegmentedButton<String>(
            segments: [
              ButtonSegment(
                value: engineAuto,
                label: Text(tr('自动')),
                icon: const Icon(Icons.auto_mode_rounded),
              ),
              ButtonSegment(
                value: 'mihomo',
                label: const Text('mihomo'),
                icon: const Icon(Icons.bolt_outlined),
                enabled: n.mihomoSpec != null || n.engine == 'mihomo',
              ),
              ButtonSegment(
                value: 'xray',
                label: const Text('Xray'),
                icon: const Icon(Icons.extension_outlined),
                enabled: n.xrayOutbound != null || n.engine == 'xray',
              ),
            ],
            selected: {auto ? engineAuto : n.engine},
            onSelectionChanged: (v) async {
              await s.setNodeEngine(n.id, v.first);
              await _load();
            },
          ),
        ),
      if (why != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(why, style: muted),
        ),
    ];
  }
}

/// JSON editor for one Xray outbound (SPEC §3.10). Returns the parsed map.
class XrayOutboundEditor extends StatefulWidget {
  const XrayOutboundEditor({super.key, required this.initial});
  final Map<String, Object?> initial;
  @override
  State<XrayOutboundEditor> createState() => _XrayOutboundEditorState();
}

class _XrayOutboundEditorState extends State<XrayOutboundEditor> {
  late final _ctl = TextEditingController(
    text: const JsonEncoder.withIndent('  ').convert(widget.initial),
  );
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _save() {
    Object? j;
    try {
      j = jsonDecode(_ctl.text);
    } on FormatException catch (e) {
      setState(() => _error = tr('不是有效的 JSON：{0}', [e.message]));
      return;
    }
    if (j is! Map || !xrayProxyProtocols.contains(j['protocol'])) {
      setState(
        () => _error = tr('需要一个代理出站：protocol 为 {0} 之一', [
          xrayProxyProtocols.join(' / '),
        ]),
      );
      return;
    }
    Navigator.pop(context, Map<String, Object?>.from(j));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Xray 出站')),
        actions: [TextButton(onPressed: _save, child: Text(tr('保存')))],
      ),
      body: Column(
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                _error!,
                style: TextStyle(color: t.colorScheme.error),
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: TextField(
                controller: _ctl,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
