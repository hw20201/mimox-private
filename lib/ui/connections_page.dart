import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/providers.dart';
import '../core_bridge/mihomo_api.dart';
import '../core_bridge/tun_service.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'segments.dart';
import 'theme.dart';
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
  bool _polling = false;
  String _q = '';
  String? _error;

  /// Desktop with the TUN service running: 'all' (the core's connections)
  /// or 'programs' (the service's, with the program that made each).
  String _view = 'all';
  List<SvcConn> _svc = const [];

  /// Only this program's connections (programs view).
  String? _proc;

  @override
  void initState() {
    super.initState();
    _syncPolling(ref.read(appStateProvider).uiBackground);
  }

  void _syncPolling(bool background) {
    if (background) {
      _timer?.cancel();
      _timer = null;
    } else if (_timer == null) {
      _poll();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    }
  }

  Future<void> _poll() async {
    if (_polling || !mounted || !TickerMode.valuesOf(context).enabled) return;
    final st = ref.read(appStateProvider);
    if (st.uiBackground) return;
    _polling = true;
    try {
      if (_view == 'programs' && TunService.supported && (st.tunStatus.running || st.tunStatus.proxify)) {
        try {
          final c = await st.tunService.conns();
          if (mounted) {
            setState(() {
              _svc = c;
              _error = null;
            });
          }
        } catch (e) {
          if (mounted) setState(() => _error = '$e');
        }
        return;
      }
      final api = st.api;
      if (api == null) {
        if (_conns.isNotEmpty || _svc.isNotEmpty) {
          setState(() {
            _conns = const [];
            _svc = const [];
            _error = null;
          });
        }
        return;
      }
      try {
        final c = await api.connections();
        c.sort((a, b) => (b.start ?? DateTime(0)).compareTo(a.start ?? DateTime(0)));
        if (mounted) {
          setState(() {
            _conns = c;
            _error = null;
          });
        }
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    } finally {
      _polling = false;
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
    _syncPolling(s.uiBackground);
    final q = _q.toLowerCase();
    final shown = [
      for (final c in _conns)
        if (q.isEmpty || '${c.host} ${c.rule} ${c.rulePayload} ${c.chains.join(' ')} ${c.process}'.toLowerCase().contains(q)) c,
    ];
    final programs = TunService.supported && (s.tunStatus.running || s.tunStatus.proxify);
    if (!programs && _view != 'all') _view = 'all';
    return Scaffold(
      appBar: mimoBar(context, tr('连接（{0}）', [_view == 'all' ? _conns.length : _svc.length]),
        actions: [
          IconButton(
            tooltip: tr('全部关闭'),
            icon: const Icon(Icons.clear_all),
            onPressed: s.api == null
                ? null
                : () async {
                    if (await confirm(context, tr('关闭全部连接？'), tr('正在进行的下载和通话会中断。'), ok: tr('关闭'))) {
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
                if (programs)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: SlidingSegments<String>(
                      segments: [
                        Segment('all', tr('全部连接'), icon: Icons.swap_vert_rounded),
                        Segment('programs', tr('按程序'), icon: Icons.apps_rounded, tooltip: tr('经过 TUN / 进程代理的连接，带发起它的程序')),
                      ],
                      selected: _view,
                      onChanged: (v) {
                        setState(() => _view = v);
                        _poll();
                      },
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: TextField(
                    decoration: InputDecoration(prefixIcon: Icon(Icons.search), hintText: tr('域名、规则、节点、应用'), isDense: true),
                    onChanged: (v) => setState(() => _q = v.trim()),
                  ),
                ),
                if (_error != null) Padding(padding: const EdgeInsets.all(8), child: Text(_error!)),
                if (_view == 'programs')
                  Expanded(child: _programsView(s, q))
                else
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
                                type: !shown[i].isIpHost ? 'DOMAIN-SUFFIX' : (shown[i].hostOnly.contains(':') ? 'IP-CIDR6' : 'IP-CIDR'),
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

  String _target(AppState s, String t) {
    if (t == 'core') return tr('按配置规则');
    if (t == 'DIRECT') return tr('直连');
    if (t == 'REJECT') return tr('拒绝');
    final port = int.tryParse(t.replaceFirst('core-', ''));
    return port == null ? t : (s.tunPortGroups[port] ?? t);
  }

  Widget _programsView(AppState s, String q) {
    final m = Mimo.of(context);
    final counts = <String, int>{};
    for (final c in _svc) {
      final n = c.process.isEmpty ? '?' : c.process;
      counts[n] = (counts[n] ?? 0) + 1;
    }
    final names = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    if (_proc != null && !counts.containsKey(_proc)) _proc = null;
    final shown = [
      for (final c in _svc)
        if ((_proc == null || (c.process.isEmpty ? '?' : c.process) == _proc) &&
            (q.isEmpty || '${c.process} ${c.host} ${c.rule} ${c.payload} ${c.target}'.toLowerCase().contains(q)))
          c,
    ];
    return Column(
      children: [
        if (names.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              children: [
                for (final n in [null, ...names])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(n == null ? tr('全部程序') : '$n ${counts[n]}'),
                      selected: _proc == n,
                      onSelected: (_) => setState(() => _proc = n),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: shown.isEmpty
              ? Empty(Icons.apps_rounded, tr('暂时没有经过 TUN 的连接'))
              : ListView.separated(
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final c = shown[i];
                    final t = Theme.of(context);
                    final rule = c.payload.isEmpty ? c.rule : tr('{0}（{1}）', [c.rule, c.payload]);
                    return ListTile(
                      leading: Icon(Icons.terminal_rounded, color: m.muted),
                      title: Text(c.host, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.path.isEmpty ? (c.process.isEmpty ? tr('未知程序') : c.process) : c.path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          Text(tr('规则：{0}', [rule]), style: t.textTheme.bodySmall),
                          Text(
                            [
                              tr('去向：{0}', [_target(s, c.target)]),
                              c.network.toUpperCase(),
                              '↑${fmtBytes(c.up)} ↓${fmtBytes(c.down)}',
                            ].join(' · '),
                            style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.primary),
                          ),
                        ],
                      ),
                      isThreeLine: true,
                    );
                  },
                ),
        ),
      ],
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
    final rule = c.rulePayload.isEmpty ? c.rule : tr('{0}（{1}）', [c.rule, c.rulePayload]);
    return ListTile(
      title: Text(c.host, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('规则：{0}', [rule]), style: t.textTheme.bodySmall),
          // mihomo lists the chain from the node outwards; show it group → node.
          Text(tr('出口：{0}', [c.chains.reversed.join(' → ')]), style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.primary)),
          Text(
            [c.network.toUpperCase(), if (c.process.isNotEmpty) c.process, '↑${fmtBytes(c.upload)} ↓${fmtBytes(c.download)}'].join(' · '),
            style: t.textTheme.bodySmall,
          ),
        ],
      ),
      isThreeLine: true,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(icon: const Icon(Icons.add_road), tooltip: tr('为它添加规则'), onPressed: onRule),
          IconButton(icon: const Icon(Icons.close), tooltip: tr('关闭'), onPressed: onClose),
        ],
      ),
    );
  }
}
