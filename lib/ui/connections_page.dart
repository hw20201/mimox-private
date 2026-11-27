import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart';
import '../core_bridge/mihomo_api.dart';
import 'common.dart';
import 'rules_page.dart';
import '../l10n/l10n.dart';

/// F-MON-2 (basic): live connections with the rule that matched and the
/// outbound chain, so you can see which rule (borrowed or not) was used.
class ConnectionsPage extends ConsumerStatefulWidget {
  const ConnectionsPage({super.key});
  @override
  ConsumerState<ConnectionsPage> createState() => _ConnectionsPageState();
}

class _ConnectionsPageState extends ConsumerState<ConnectionsPage> {
  List<Connection> _conns = const [];
  Timer? _timer;
  String _q = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  Future<void> _poll() async {
    final api = ref.read(appStateProvider).api;
    if (api == null) return;
    try {
      final c = await api.connections();
      c.sort(
        (a, b) => (b.start ?? DateTime(0)).compareTo(a.start ?? DateTime(0)),
      );
      if (mounted) {
        setState(() {
          _conns = c;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final q = _q.toLowerCase();
    final shown = [
      for (final c in _conns)
        if (q.isEmpty ||
            '${c.host} ${c.rule} ${c.rulePayload} ${c.chains.join(' ')} ${c.process}'
                .toLowerCase()
                .contains(q))
          c,
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('连接（{0}）', [_conns.length])),
        actions: [
          IconButton(
            tooltip: tr('全部关闭'),
            icon: const Icon(Icons.clear_all),
            onPressed: s.api == null
                ? null
                : () async {
                    if (await confirm(
                      context,
                      tr('关闭全部连接？'),
                      tr('正在进行的下载和通话会中断。'),
                      ok: tr('关闭'),
                    )) {
                      await s.api?.closeAllConnections();
                      await _poll();
                    }
                  },
          ),
        ],
      ),
      body: s.api == null
          ? Empty(Icons.link_off, tr('未连接'))
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: TextField(
                    decoration: InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: tr('域名、规则、节点、应用'),
                      isDense: true,
                    ),
                    onChanged: (v) => setState(() => _q = v.trim()),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(_error!),
                  ),
                Expanded(
                  child: shown.isEmpty
                      ? Empty(Icons.swap_vert, tr('暂时没有连接'))
                      : ListView.separated(
                          itemCount: shown.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, i) => _ConnTile(
                            shown[i],
                            onClose: () async {
                              await s.api?.closeConnection(shown[i].id);
                              await _poll();
                            },
                            // F-RUL-4: one tap from a connection to a rule.
                            onRule: () => showRuleDialog(
                              context,
                              s,
                              type: !shown[i].isIpHost
                                  ? 'DOMAIN-SUFFIX'
                                  : (shown[i].hostOnly.contains(':')
                                        ? 'IP-CIDR6'
                                        : 'IP-CIDR'),
                              payload: !shown[i].isIpHost
                                  ? shown[i].hostOnly
                                  : '${shown[i].hostOnly}/${shown[i].hostOnly.contains(':') ? 128 : 32}',
                            ),
                          ),
                        ),
                ),
              ],
            ),
    );
  }
}

class _ConnTile extends StatelessWidget {
  const _ConnTile(this.c, {required this.onClose, required this.onRule});
  final Connection c;
  final VoidCallback onClose;
  final VoidCallback onRule;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final rule = c.rulePayload.isEmpty
        ? c.rule
        : tr('{0}（{1}）', [c.rule, c.rulePayload]);
    return ListTile(
      title: Text(c.host, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('规则：{0}', [rule]), style: t.textTheme.bodySmall),
          // mihomo lists the chain from the node outwards; show it group → node.
          Text(
            tr('出口：{0}', [c.chains.reversed.join(' → ')]),
            style: t.textTheme.bodySmall?.copyWith(
              color: t.colorScheme.primary,
            ),
          ),
          Text(
            [
              c.network.toUpperCase(),
              if (c.process.isNotEmpty) c.process,
              '↑${fmtBytes(c.upload)} ↓${fmtBytes(c.download)}',
            ].join(' · '),
            style: t.textTheme.bodySmall,
          ),
        ],
      ),
      isThreeLine: true,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.add_road),
            tooltip: tr('为它添加规则'),
            onPressed: onRule,
          ),
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: tr('关闭'),
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}
