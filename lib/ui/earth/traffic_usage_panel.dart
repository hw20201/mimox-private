import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../app/providers.dart';
import '../../app/traffic_usage.dart';
import '../../l10n/l10n.dart';
import '../capsule/popup.dart' as capsule;
import '../common.dart';
import '../glass.dart';
import '../glass_style.dart';
import '../jelly_motion.dart';
import '../prism_bridge.dart';
import '../theme.dart';

/// Use the same local calendar for the tile and the open history, even when
/// disconnected across midnight. Nothing polls the network from this view.
final _todayProvider = StreamProvider.autoDispose<DateTime>((ref) {
  final controller = StreamController<DateTime>();
  Timer? midnight;
  void update() {
    final now = DateTime.now();
    controller.add(DateTime(now.year, now.month, now.day));
    final next = DateTime(now.year, now.month, now.day + 1);
    midnight = Timer(next.difference(now), update);
  }

  update();
  ref.onDispose(() {
    midnight?.cancel();
    unawaited(controller.close());
  });
  return controller.stream;
});

class TrafficUsageButton extends ConsumerWidget {
  const TrafficUsageButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = prismSchemeOf(context);
    final radius = BorderRadius.circular(16);
    final history = ref.watch(appStateProvider.notifier).trafficUsage;
    return PrismBridge(
      child: JellyMotion(
        maxOffset: 4,
        maxStretch: 0.025,
        hitTestBehavior: HitTestBehavior.opaque,
        child: capsule.PopupAnchor(
          key: const ValueKey('traffic-usage-anchor'),
          openOnTap: true,
          targetBuilder: (open) => prism.TextButton(
            onPressed: open,
            style: prism.ButtonStyle.from(
              shape: prism.AppShape.of(radius),
              pressLook: prism.PressLook.none,
              foregroundColor: scheme.onSurface,
              backgroundColor: Colors.transparent,
              backgroundBuilder: (context, states, child) => prism.LiquidGlass(
                style: glassControl(scheme),
                pressed: states.contains(WidgetState.pressed),
                borderRadius: radius,
                child: child,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: const Size(0, 48),
            ),
            child: Consumer(
              builder: (context, ref, _) {
                ref.watch(_todayProvider);
                final total = ref.watch(
                  trafficStatsProvider.select((_) => history.todayTotal),
                );
                final value = fmtBytes(total);
                final ink = scheme.onSurface.withValues(alpha: .8);
                return Semantics(
                  label: '${tr('打开流量记录')}，${tr('今日用量')} $value',
                  excludeSemantics: true,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(
                        child: FittedBox(
                          alignment: AlignmentDirectional.centerStart,
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.data_usage_rounded,
                                size: 12,
                                color: ink,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                tr('今日用量'),
                                maxLines: 1,
                                style: TextStyle(fontSize: 11, color: ink),
                              ),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 14,
                                color: ink,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Flexible(
                        child: FittedBox(
                          alignment: AlignmentDirectional.centerStart,
                          fit: BoxFit.scaleDown,
                          child: Text(
                            value,
                            maxLines: 1,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          popupBuilder: (_) =>
              PrismBridge(child: _TrafficUsagePanel(history: history)),
        ),
      ),
    );
  }
}

String _shortDate(DateTime date) => '${date.month}/${date.day}';
String _range(TrafficUsageReport report) {
  final first = report.start;
  final last = report.end;
  return switch (report.period) {
    TrafficUsagePeriod.day => '${first.year}/${_shortDate(first)}',
    TrafficUsagePeriod.week =>
      '${first.year}/${_shortDate(first)} – ${first.year == last.year ? '' : '${last.year}/'}${_shortDate(last)}',
    TrafficUsagePeriod.month => '${first.year}/${first.month}',
  };
}

class _TrafficUsagePanel extends ConsumerStatefulWidget {
  const _TrafficUsagePanel({required this.history});
  final TrafficUsageHistory history;

  @override
  ConsumerState<_TrafficUsagePanel> createState() => _TrafficUsagePanelState();
}

class _TrafficUsagePanelState extends ConsumerState<_TrafficUsagePanel> {
  TrafficUsagePeriod _period = TrafficUsagePeriod.day;
  int _offset = 0;
  int? _selected;

  void _show(TrafficUsagePeriod period, int offset) => setState(() {
    _period = period;
    _offset = offset;
    _selected = null;
  });

  String _title() => switch ((_period, _offset)) {
    (TrafficUsagePeriod.day, 0) => tr('今天'),
    (TrafficUsagePeriod.week, 0) => tr('本周'),
    (TrafficUsagePeriod.month, 0) => tr('本月'),
    (TrafficUsagePeriod.day, 1) => tr('昨天'),
    (TrafficUsagePeriod.week, 1) => tr('上周'),
    (TrafficUsagePeriod.month, 1) => tr('上月'),
    _ => tr('历史用量'),
  };

  @override
  Widget build(BuildContext context) {
    final history = widget.history;
    ref.watch(trafficStatsProvider.select((_) => history.revision));
    ref.watch(_todayProvider);
    final scheme = prismSchemeOf(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final now = DateTime.now();
    final report = history.report(period: _period, offset: _offset, now: now);
    final selected = _selected;
    final bucket = selected == null || selected >= report.buckets.length
        ? null
        : report.buckets[selected];
    final small = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
    final canGoBack = report.start.isAfter(TrafficUsageHistory.oldestDay(now));
    final narrow = MediaQuery.sizeOf(context).width < 340;
    return capsule.PopupPanelSurface(
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!
            .copyWith(color: scheme.onSurface),
        child: LayoutBuilder(
          builder: (context, bounds) => SizedBox(
            width: math.min(388.0, bounds.maxWidth),
            height: math.min(
              bounds.maxHeight,
              530 + 132 * (scale - 1).clamp(0.0, 1.0),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 8, 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          tr('流量记录'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      prism.IconButton(
                        tooltip: tr('关闭'),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      narrow ? 12 : 18,
                      4,
                      narrow ? 12 : 18,
                      16,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        GlassSegments<TrafficUsagePeriod>(
                          height: 44,
                          segments: [
                            GlassSegment(TrafficUsagePeriod.day, tr('日')),
                            GlassSegment(TrafficUsagePeriod.week, tr('周')),
                            GlassSegment(TrafficUsagePeriod.month, tr('月')),
                          ],
                          selected: _period,
                          onChanged: (period) => _show(period, 0),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            SizedBox.square(
                              key: const ValueKey('usage-previous'),
                              dimension: 48,
                              child: prism.IconButton(
                                key: ValueKey(canGoBack),
                                tooltip: tr('上一周期'),
                                onPressed: canGoBack
                                    ? () => _show(_period, _offset + 1)
                                    : null,
                                icon: const Icon(Icons.chevron_left_rounded),
                              ),
                            ),
                            Expanded(
                              child: Column(
                                children: [
                                  Text(
                                    _title(),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    _range(report),
                                    style: small,
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                            SizedBox.square(
                              key: const ValueKey('usage-next'),
                              dimension: 48,
                              child: prism.IconButton(
                                key: ValueKey(_offset > 0),
                                tooltip: tr('下一周期'),
                                onPressed: _offset == 0
                                    ? null
                                    : () => _show(_period, _offset - 1),
                                icon: const Icon(Icons.chevron_right_rounded),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          bucket == null
                              ? tr('总流量')
                              : _bucketLabel(report, selected!),
                          style: small,
                        ),
                        FittedBox(
                          alignment: AlignmentDirectional.centerStart,
                          fit: BoxFit.scaleDown,
                          child: Text(
                            fmtBytes(bucket?.total ?? report.total),
                            key: const ValueKey('usage-total'),
                            style: const TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: _Figure(
                                label: tr('上传'),
                                bytes: bucket?.upload ?? report.upload,
                                color: Mimo.cyan,
                                icon: Icons.arrow_upward_rounded,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _Figure(
                                label: tr('下载'),
                                bytes: bucket?.download ?? report.download,
                                color: Mimo.violet,
                                icon: Icons.arrow_downward_rounded,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        if (report.total == 0)
                          SizedBox(
                            height: 112,
                            child: Center(
                              child: Text(
                                tr('这个时段还没有流量记录'),
                                style: small,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        else
                          _UsageChart(
                            report: report,
                            selected: selected,
                            onSelect: (i) => setState(
                              () => _selected = i == selected ? null : i,
                            ),
                          ),
                        const SizedBox(height: 12),
                        if (bucket != null)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: prism.TextButton(
                              onPressed: () => setState(() => _selected = null),
                              child: Text(tr('查看周期总量')),
                            ),
                          )
                        else if (report.total > 0)
                          Text(
                            _period == TrafficUsagePeriod.day
                                ? tr('点按柱形查看每小时用量')
                                : tr('点按柱形查看每天用量'),
                            style: small,
                          ),
                        const SizedBox(height: 6),
                        Text(
                          history.hasError
                              ? tr('流量记录暂未更新，请稍后查看')
                              : tr('仅统计经 Acra 传输的流量，按设备本地时间记录。'),
                          style: history.hasError
                              ? small.copyWith(color: scheme.error)
                              : small,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _bucketLabel(TrafficUsageReport report, int index) {
  if (report.period != TrafficUsagePeriod.day) {
    return _shortDate(report.buckets[index].at);
  }
  String hour(int i) => '${i.toString().padLeft(2, '0')}:00';
  return '${hour(index)} – ${hour(index + 1)}';
}

class _Figure extends StatelessWidget {
  const _Figure({
    required this.label,
    required this.bytes,
    required this.color,
    required this.icon,
  });
  final String label;
  final int bytes;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Mimo.of(context).panel,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: color),
                const SizedBox(width: 4),
                Text(label, style: const TextStyle(fontSize: 13)),
              ],
            ),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              fmtBytes(bytes),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    ),
  );
}

class _UsageChart extends StatelessWidget {
  const _UsageChart({
    required this.report,
    required this.selected,
    required this.onSelect,
  });
  final TrafficUsageReport report;
  final int? selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final bars = report.buckets;
    final peak = bars.fold(1, (v, b) => math.max(v, b.total));
    final ticks = switch (report.period) {
      TrafficUsagePeriod.day => [0, 6, 12, 18, 23],
      TrafficUsagePeriod.week => [0, 1, 2, 3, 4, 5, 6],
      TrafficUsagePeriod.month => [0, 7, 14, 21, bars.length - 1],
    };
    final tickStyle = TextStyle(
      color: prismSchemeOf(context).onSurfaceVariant,
      fontSize: 11,
    );
    return Semantics(
      label: tr('流量记录图表'),
      container: true,
      child: Column(
        children: [
          SizedBox(
            height: 96,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, bar) in bars.indexed)
                  Expanded(
                    child: Semantics(
                      selected: i == selected,
                      button: true,
                      label:
                          '${_bucketLabel(report, i)} ${fmtBytes(bar.total)}',
                      child: GestureDetector(
                        key: ValueKey('usage-bar-$i'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onSelect(i),
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            widthFactor: .68,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: ColoredBox(
                                color: i == selected
                                    ? Theme.of(context).colorScheme.primary
                                    : Mimo.of(context).border,
                                child: SizedBox(
                                  height: bar.total == 0
                                      ? 3
                                      : math.max(4, 96 * bar.total / peak),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (bar.upload > 0)
                                        Expanded(
                                          flex: bar.upload,
                                          child: ColoredBox(
                                            color: Mimo.cyan.withValues(
                                              alpha:
                                                  selected == null ||
                                                      selected == i
                                                  ? 1
                                                  : .35,
                                            ),
                                          ),
                                        ),
                                      if (bar.download > 0)
                                        Expanded(
                                          flex: bar.download,
                                          child: ColoredBox(
                                            color: Mimo.violet.withValues(
                                              alpha:
                                                  selected == null ||
                                                      selected == i
                                                  ? 1
                                                  : .35,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          LayoutBuilder(
            builder: (_, bounds) {
              final cell = bounds.maxWidth / bars.length;
              final width = math.min(32.0, bounds.maxWidth / ticks.length);
              return SizedBox(
                height: 24,
                child: Stack(
                  children: [
                    for (final i in ticks)
                      Positioned(
                        left: ((i + .5) * cell - width / 2).clamp(
                          0,
                          bounds.maxWidth - width,
                        ),
                        width: width,
                        top: 0,
                        bottom: 0,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            report.period == TrafficUsagePeriod.day
                                ? i.toString().padLeft(2, '0')
                                : '${bars[i].at.day}',
                            style: tickStyle,
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
