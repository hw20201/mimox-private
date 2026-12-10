import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../core_bridge/mihomo_api.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'connections_page.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'widgets.dart';

/// The advanced home (设置 → 界面 → 高级), in the spirit of Surge / Loon:
/// running time, connections, core memory, traffic and peaks, rules, the
/// cores, a large live rate chart, every policy group's choice, and the
/// connections moving the most data. It reads the core directly while it is
/// on screen (memory stream, connections every 2 s).
class ProDashboard extends ConsumerStatefulWidget {
  const ProDashboard({super.key, required this.s, this.columns = 2});
  final AppState s;

  /// Metric tiles per row.
  final int columns;

  @override
  ConsumerState<ProDashboard> createState() => _ProDashboardState();
}

class _ProDashboardState extends ConsumerState<ProDashboard> {
  MihomoApi? _api;
  StreamSubscription<int>? _mem;
  Timer? _poll, _tick;
  int? _memory, _peakMemory, _rules, _ruleSets;
  String? _version;
  List<Connection> _conns = const [];

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(ProDashboard old) {
    super.didUpdateWidget(old);
    _bind();
  }

  @override
  void dispose() {
    _unbind();
    super.dispose();
  }

  /// Follows the live core: subscribes when connected and visible, drops on
  /// disconnect or while the app sleeps in the background (zero background ticks).
  void _bind() {
    final a = widget.s.uiBackground ? null : widget.s.api;
    if (identical(a, _api)) return;
    _unbind();
    _api = a;
    if (a == null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.s.running && !widget.s.uiBackground) setState(() {});
    });
    _mem = a.memory().listen((v) {
      if (!mounted) return;
      setState(() {
        _memory = v;
        _peakMemory = math.max(_peakMemory ?? 0, v);
      });
    }, onError: (_) {});
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refresh(a));
    _refresh(a);
    a.version().then((v) => mounted ? setState(() => _version = v) : null).catchError((_) => null);
    a.rules().then((r) => mounted ? setState(() => _rules = r.length) : null).catchError((_) => null);
    a.ruleProviders().then((r) => mounted ? setState(() => _ruleSets = r.length) : null).catchError((_) => null);
  }

  void _unbind() {
    _mem?.cancel();
    _poll?.cancel();
    _tick?.cancel();
    _mem = null;
    _poll = null;
    _tick = null;
    _api = null;
    _memory = _peakMemory = _rules = _ruleSets = null;
    _version = null;
    _conns = const [];
  }

  Future<void> _refresh(MihomoApi a) async {
    try {
      final c = await a.connections();
      if (mounted && identical(a, _api)) setState(() => _conns = c);
    } catch (_) {}
  }

  static String _duration(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(trafficStatsProvider);
    final s = widget.s;
    final m = Mimo.of(context);
    if (!s.running) {
      return Panel(
        child: Row(children: [
          IconBadge(Icons.space_dashboard_outlined, color: m.muted),
          const SizedBox(width: 12),
          Expanded(
            child: Text(tr('连接后这里显示仪表盘：运行时长、内存、连接、规则、策略组和流量最多的连接'),
                style: TextStyle(color: m.muted, fontSize: 13)),
          ),
        ]),
      );
    }

    final since = s.connectedSince;
    final hist = s.trafficHistory;
    final peakUp = hist.isEmpty ? 0 : hist.map((t) => t.up).reduce(math.max);
    final peakDown = hist.isEmpty ? 0 : hist.map((t) => t.down).reduce(math.max);
    final tcp = _conns.where((c) => c.network.toLowerCase() == 'tcp').length;
    final udp = _conns.length - tcp;
    final xray = s.gen?.xrayNodeIds.length ?? 0;
    final modeLabel = switch (s.settings.runMode) {
      'global' => tr('全局'),
      'direct' => tr('直连'),
      _ => tr('规则'),
    };

    final tiles = <Widget>[
      _Stat(Icons.timer_outlined, tr('运行时长'), since == null ? '—' : _duration(DateTime.now().difference(since)),
          since == null ? null : tr('自 {0}', ['${since.hour.toString().padLeft(2, '0')}:${since.minute.toString().padLeft(2, '0')}'])),
      _Stat(Icons.swap_vert_rounded, tr('活跃连接'), '${s.stats.connections}', tr('TCP {0} · UDP {1}', [tcp, udp])),
      _Stat(Icons.memory_rounded, tr('内核内存'), _memory == null ? '—' : fmtBytes(_memory),
          _peakMemory == null ? null : tr('峰值 {0}', [fmtBytes(_peakMemory)])),
      _Stat(Icons.data_usage_rounded, tr('本次流量'), fmtBytes(s.stats.upTotal + s.stats.downTotal),
          '↑ ${fmtBytes(s.stats.upTotal)}  ↓ ${fmtBytes(s.stats.downTotal)}'),
      _Stat(Icons.speed_rounded, tr('峰值速率'), fmtRate(peakDown), tr('上行峰值 {0}', [fmtRate(peakUp)])),
      _Stat(Icons.rule_rounded, tr('规则'), _rules == null ? '—' : tr('{0} 条', [_rules]),
          _ruleSets == null ? null : tr('{0} 个规则集', [_ruleSets])),
      _Stat(Icons.alt_route_rounded, tr('出站模式'), modeLabel, s.systemProxyActive ? tr('系统代理已开启') : null),
      _Stat(Icons.developer_board_rounded, tr('内核'), _version == null ? 'mihomo' : 'mihomo $_version',
          xray > 0 ? tr('Xray 插件 · {0} 个节点', [xray]) : tr('Xray 插件未使用')),
    ];

    final groups = [for (final g in s.groups) if (g.isSelect || g.isAuto) g].take(10).toList();
    final top = ([..._conns]..sort((a, b) => (b.upload + b.download).compareTo(a.upload + a.download))).take(6).toList();

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Header(tr('仪表盘')),
      LayoutBuilder(builder: (context, c) {
        final n = widget.columns;
        final w = (c.maxWidth - 10 * (n - 1)) / n;
        return Wrap(spacing: 10, runSpacing: 10, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
      }),
      const SizedBox(height: 14),
      _Header(tr('实时速率')),
      Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            _Legend(color: Mimo.cyan, label: tr('上传'), value: fmtRate(s.traffic.up)),
            const SizedBox(width: 20),
            _Legend(color: Mimo.violet, label: tr('下载'), value: fmtRate(s.traffic.down)),
          ]),
          const SizedBox(height: 10),
          RateChart(hist, height: 150),
        ]),
      ),
      if (groups.isNotEmpty) ...[
        const SizedBox(height: 14),
        _Header(tr('策略组')),
        Panel(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(children: [
            for (final g in groups)
              Builder(builder: (context) {
                final chain = s.chainOf(g.name);
                final leaf = chain.isEmpty ? null : chain.last;
                return PrismTile(
                  title: Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(chain.isEmpty ? '—' : chain.join(' → '),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: m.muted, fontSize: 12)),
                  trailing: leaf == null ? null : DelayPill(s.delays[leaf], testing: s.testing.contains(leaf), onTap: () => s.testOne(leaf)),
                );
              }),
          ]),
        ),
      ],
      const SizedBox(height: 14),
      _Header(tr('流量最多的连接'),
          action: prism.TextButton(onPressed: () => push(context, const ConnectionsPage()), child: Text(tr('全部连接')))),
      Panel(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: top.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(14),
                child: Text(tr('还没有连接'), style: TextStyle(color: m.muted)),
              )
            : Column(children: [
                for (final c in top)
                  PrismTile(
                    leading: Icon(c.network.toLowerCase() == 'udp' ? Icons.graphic_eq_rounded : Icons.http_rounded, size: 20, color: m.muted),
                    title: Text(c.host, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [if (c.chains.isNotEmpty) c.chains.first, if (c.rule.isNotEmpty) c.rule].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: m.muted, fontSize: 12),
                    ),
                    trailing: Text(fmtBytes(c.upload + c.download),
                        style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
                  ),
              ]),
      ),
    ]);
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text, {this.action});
  final String text;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 0, 8),
        child: Row(children: [
          Expanded(
            child: Text(text.toUpperCase(),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.6, color: Mimo.of(context).muted)),
          ),
          ?action,
        ]),
      );
}

/// One metric tile: label, big value, small detail line.
class _Stat extends StatelessWidget {
  const _Stat(this.icon, this.label, this.value, this.detail);
  final IconData icon;
  final String label, value;
  final String? detail;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Panel(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 15, color: Mimo.violet),
          const SizedBox(width: 6),
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: m.muted, fontSize: 12))),
        ]),
        const SizedBox(height: 6),
        // Numbers change every second: switch them smoothly, not by jumps.
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 260),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          layoutBuilder: (cur, prev) => Stack(alignment: Alignment.centerLeft, children: [...prev, ?cur]),
          child: Text(
            value,
            key: ValueKey(value),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ),
        const SizedBox(height: 2),
        Text(detail ?? ' ', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: m.muted, fontSize: 11.5)),
      ]),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label, required this.value});
  final Color color;
  final String label, value;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: Mimo.of(context).muted, fontSize: 12)),
        const SizedBox(width: 6),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
      ]);
}
