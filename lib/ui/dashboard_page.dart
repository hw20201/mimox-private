import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/providers.dart';
import '../app/settings.dart';
import '../core_bridge/core_controller.dart';
import 'common.dart';
import 'connections_page.dart';
import 'pro_dashboard.dart';
import 'profiles_page.dart';
import 'shell.dart';
import 'theme.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';

/// Home: a phone layout with a hero card and stacked tiles, and a desktop
/// dashboard of panels (connection, live rate, mode, system proxy, exit,
/// quota).
class DashboardPage extends ConsumerWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    return isWideLayout(context) ? _Desktop(s: s) : _Phone(s: s);
  }
}

bool _busy(AppState s) =>
    s.busy ||
    s.status.state == CoreState.starting ||
    s.status.state == CoreState.stopping;

String _profileName(AppState s) => s.activeLabel;

IconData _profileIcon(AppState s) => switch (s.active?.kind) {
  'library' => Icons.inventory_2_outlined,
  'local_yaml' => Icons.description_outlined,
  _ => Icons.cloud_outlined,
};

// ---------------------------------------------------------------- phone

class _Phone extends StatelessWidget {
  const _Phone({required this.s});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final p = s.active;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 0, 16),
          child: Row(
            children: [
              const LogoMark(size: 32),
              const SizedBox(width: 10),
              const GradientText(
                'MimoX',
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.6,
                ),
              ),
              const Spacer(),
              _ProfileChip(s: s),
            ],
          ),
        ),
        if (s.lastError != null) ...[
          _ErrorBanner(s.lastError!),
          const SizedBox(height: 12),
        ],
        _HeroCard(s: s),
        const SizedBox(height: 14),
        _ModeSwitch(s: s),
        const SizedBox(height: 14),
        _ExitTile(s: s),
        if (p != null && p.kind == 'subscription') ...[
          const SizedBox(height: 12),
          _QuotaTile(s: s),
        ],
        if (s.lastWarnings.isNotEmpty) ...[
          const SizedBox(height: 12),
          _WarningsTile(s: s),
        ],
        if (s.settings.uiMode == UiMode.advanced) ...[
          const SizedBox(height: 18),
          ProDashboard(s: s),
        ],
        const SizedBox(height: 8),
        if (!s.running)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              tr('点击右上角切换配置，点击开关连接'),
              textAlign: TextAlign.center,
              style: TextStyle(color: m.muted, fontSize: 12),
            ),
          ),
      ],
    );
  }
}

/// Gradient card with the connect orb, live rates and a sparkline.
class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.s});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final on = s.running;
    final busy = _busy(s);
    final fg = on ? Colors.white : Theme.of(context).colorScheme.onSurface;
    final sub = on ? Colors.white.withValues(alpha: 0.78) : m.muted;
    return AnimatedContainer(
      curve: Curves.easeOutCubic,
      duration: const Duration(milliseconds: 400),
      decoration: BoxDecoration(
        gradient: on ? m.accent : null,
        color: on ? null : m.panel,
        borderRadius: BorderRadius.circular(28),
        border: on ? null : Border.all(color: m.border),
        boxShadow: on
            ? [
                BoxShadow(
                  color: Mimo.violet.withValues(alpha: 0.35),
                  blurRadius: 30,
                  offset: const Offset(0, 12),
                ),
              ]
            : null,
      ),
      padding: const EdgeInsets.fromLTRB(20, 20, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      on ? tr('已连接') : (busy ? tr('正在处理…') : tr('未连接')),
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: fg,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      on ? tr('流量正在经过 MimoX') : tr('轻点右侧按钮开始'),
                      style: TextStyle(color: sub, fontSize: 13),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        _Rate(
                          Icons.arrow_upward_rounded,
                          fmtRate(s.traffic.up),
                          tr('上传'),
                          on,
                        ),
                        const SizedBox(width: 22),
                        _Rate(
                          Icons.arrow_downward_rounded,
                          fmtRate(s.traffic.down),
                          tr('下载'),
                          on,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              _WhiteOrb(
                on: on,
                busy: busy,
                onTap: busy ? null : (on ? s.disconnect : s.connect),
              ),
            ],
          ),
          if (on) ...[
            const SizedBox(height: 12),
            RateChart(
              s.trafficHistory,
              height: 56,
              showGrid: false,
              onAccent: true,
            ),
          ],
        ],
      ),
    );
  }
}

class _Rate extends StatelessWidget {
  const _Rate(this.icon, this.value, this.label, this.on);
  final IconData icon;
  final String value, label;
  final bool on;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final fg = on ? Colors.white : Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 14, color: on ? Colors.white70 : m.muted),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: on ? Colors.white70 : m.muted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: fg,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

/// The orb on the gradient card: frosted white when on.
class _WhiteOrb extends StatelessWidget {
  const _WhiteOrb({required this.on, required this.busy, required this.onTap});
  final bool on, busy;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    if (!on) return PowerOrb(on: false, busy: busy, onTap: onTap, size: 96);
    return SizedBox.square(
      dimension: 96,
      child: Center(
        child: Material(
          color: Colors.white.withValues(alpha: 0.22),
          shape: CircleBorder(
            side: BorderSide(
              color: Colors.white.withValues(alpha: 0.5),
              width: 1.5,
            ),
          ),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox.square(
              dimension: 72,
              child: busy
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(
                      Icons.power_settings_new_rounded,
                      color: Colors.white,
                      size: 32,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileChip extends StatelessWidget {
  const _ProfileChip({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Material(
      color: m.panel,
      shape: StadiumBorder(side: BorderSide(color: m.border)),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => push(context, const ProfilesPageRoute()),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _profileIcon(s),
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 150),
                child: Text(
                  _profileName(s),
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
              Icon(Icons.expand_more_rounded, size: 18, color: m.muted),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- shared tiles

/// Rule / global / direct as one segmented capsule (F-RUN-2).
class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({required this.s});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final cur = s.settings.runMode;
    final items = [
      ('rule', tr('规则'), Icons.alt_route_rounded),
      ('global', tr('全局'), Icons.public_rounded),
      ('direct', tr('直连'), Icons.east_rounded),
    ];
    return Container(
      height: 52,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: m.panel,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: m.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (id, label, icon) in items)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: s.busy || id == cur ? null : () => s.setRunMode(id),
                child: AnimatedContainer(
                  curve: Curves.easeOutCubic,
                  duration: const Duration(milliseconds: 200),
                  decoration: BoxDecoration(
                    gradient: id == cur ? m.accent : null,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        icon,
                        size: 18,
                        color: id == cur ? Colors.white : m.muted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: id == cur ? Colors.white : m.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ExitTile extends StatelessWidget {
  const _ExitTile({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final g = s.primaryGroup;
    final chain = g == null ? const <String>[] : s.chainOf(g.name);
    final leaf = chain.isEmpty ? null : chain.last;
    return Panel(
      onTap: s.running ? () => push(context, const ConnectionsPage()) : null,
      child: Row(
        children: [
          const IconBadge(Icons.route_rounded, filled: true, size: 42),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('当前出口'),
                  style: TextStyle(color: m.muted, fontSize: 12),
                ),
                const SizedBox(height: 2),
                Text(
                  leaf ?? (s.running ? '-' : tr('连接后显示')),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (g != null)
                  Text(
                    [g.name, ...chain.take(chain.length - 1)].join(' → '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: m.muted, fontSize: 12),
                  ),
              ],
            ),
          ),
          if (leaf != null)
            DelayPill(
              s.delays[leaf],
              testing: s.testing.contains(leaf),
              onTap: () => s.testOne(leaf),
            ),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded, color: m.muted),
        ],
      ),
    );
  }
}

class _QuotaTile extends StatelessWidget {
  const _QuotaTile({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final p = s.active!;
    final used = p.infoUpload == null && p.infoDownload == null
        ? null
        : (p.infoUpload ?? 0) + (p.infoDownload ?? 0);
    final total = p.infoTotal;
    final ratio = used != null && total != null && total > 0
        ? (used / total).clamp(0.0, 1.0)
        : null;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconBadge(Icons.data_usage_rounded, color: Mimo.cyan, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('流量'),
                      style: TextStyle(color: m.muted, fontSize: 12),
                    ),
                    Text(
                      '${fmtBytes(used)} / ${fmtBytes(total)}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    tr('到期'),
                    style: TextStyle(color: m.muted, fontSize: 12),
                  ),
                  Text(
                    fmtExpire(p.infoExpire),
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (ratio != null) ...[
            const SizedBox(height: 12),
            _GradientBar(ratio),
          ],
        ],
      ),
    );
  }
}

class _GradientBar extends StatelessWidget {
  const _GradientBar(this.value);
  final double value;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Container(
      height: 8,
      decoration: BoxDecoration(
        color: m.panelHigh,
        borderRadius: BorderRadius.circular(4),
      ),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: value,
        child: Container(
          decoration: BoxDecoration(
            gradient: m.accent,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: m.bad.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(kRadiusSmall),
        border: Border.all(color: m.bad.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, color: m.bad, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              text,
              style: TextStyle(color: m.bad, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _WarningsTile extends StatelessWidget {
  const _WarningsTile({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) => Panel(
    padding: EdgeInsets.zero,
    child: ExpansionTile(
      leading: Icon(Icons.info_outline_rounded, color: Mimo.of(context).fair),
      title: Text(tr('{0} 条提示', [s.lastWarnings.length])),
      children: [
        for (final w in s.lastWarnings) ListTile(dense: true, title: Text(w)),
      ],
    ),
  );
}

/// Desktop: system proxy switch (F-RUN-3). The OS setting follows
/// "connected and on", and is restored on disconnect and exit.
class _SysProxyTile extends StatelessWidget {
  const _SysProxyTile({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final want = s.settings.systemProxy;
    return Panel(
      child: Row(
        children: [
          IconBadge(
            Icons.settings_ethernet_rounded,
            color: s.systemProxyActive ? m.good : m.muted,
            size: 40,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('系统代理'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  s.systemProxyActive
                      ? tr('已指向 127.0.0.1:{0}', [s.settings.mixedPort])
                      : (want
                            ? tr('连接后自动开启')
                            : tr('关闭：只开放本地端口 {0}', [s.settings.mixedPort])),
                  style: TextStyle(color: m.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          Switch(value: want, onChanged: s.busy ? null : s.setSystemProxy),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- desktop

class _Desktop extends StatelessWidget {
  const _Desktop({required this.s});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final p = s.active;
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 28),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr('仪表盘'),
                    style: Theme.of(context).textTheme.headlineMedium
                        ?.copyWith(fontSize: 28),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s.running
                        ? tr('运行中 · {0} 个策略组', [s.groups.length])
                        : tr('未连接'),
                    style: TextStyle(color: m.muted, fontSize: 13),
                  ),
                ],
              ),
            ),
            _ProfileChip(s: s),
          ],
        ),
        const SizedBox(height: 20),
        if (s.lastError != null) ...[
          _ErrorBanner(s.lastError!),
          const SizedBox(height: 16),
        ],
        LayoutBuilder(
          builder: (context, c) {
            final narrow = c.maxWidth < 980;
            final hero = _DesktopHero(s: s);
            final rate = _RatePanel(s: s);
            if (narrow) {
              return Column(children: [hero, const SizedBox(height: 16), rate]);
            }
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 340, child: hero),
                  const SizedBox(width: 16),
                  Expanded(child: rate),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, c) {
            final cols = c.maxWidth >= 1100 ? 3 : 2;
            final w = (c.maxWidth - 16 * (cols - 1)) / cols;
            return Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                SizedBox(
                  width: w,
                  child: _Titled(tr('出站模式'), _ModeSwitch(s: s)),
                ),
                if (s.supportsSystemProxy)
                  SizedBox(
                    width: w,
                    child: _Titled(tr('系统代理'), _SysProxyTile(s: s)),
                  ),
                SizedBox(
                  width: w,
                  child: _Titled(tr('出口'), _ExitTile(s: s)),
                ),
                if (p != null && p.kind == 'subscription')
                  SizedBox(
                    width: w,
                    child: _Titled(tr('订阅'), _QuotaTile(s: s)),
                  ),
                if (s.lastWarnings.isNotEmpty)
                  SizedBox(
                    width: w,
                    child: _Titled(tr('提示'), _WarningsTile(s: s)),
                  ),
              ],
            );
          },
        ),
        if (s.settings.uiMode == UiMode.advanced) ...[
          const SizedBox(height: 24),
          LayoutBuilder(
            builder: (context, c) => ProDashboard(s: s, columns: c.maxWidth >= 1100 ? 4 : 3),
          ),
        ],
      ],
    );
  }
}

class _Titled extends StatelessWidget {
  const _Titled(this.title, this.child);
  final String title;
  final Widget child;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: Mimo.of(context).muted,
            letterSpacing: 0.4,
          ),
        ),
      ),
      child,
    ],
  );
}

class _DesktopHero extends StatelessWidget {
  const _DesktopHero({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final on = s.running;
    final busy = _busy(s);
    return Panel(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          PowerOrb(
            on: on,
            busy: busy,
            onTap: busy ? null : (on ? s.disconnect : s.connect),
            size: 150,
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              StatusDot(on: on, size: 9),
              const SizedBox(width: 8),
              Text(
                on ? tr('已连接') : (busy ? tr('正在处理…') : tr('未连接')),
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(_profileIcon(s), size: 15, color: m.muted),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  _profileName(s),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: m.muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            tr('本地端口 {0}', [s.settings.mixedPort]),
            style: TextStyle(color: m.muted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _RatePanel extends StatelessWidget {
  const _RatePanel({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    Widget big(String label, String v, Color c, IconData icon) => Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: c,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(color: m.muted, fontSize: 12)),
            Text(
              v,
              style: const TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ],
    );
    return Panel(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                tr('实时速率'),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              const Spacer(),
              Text(
                tr('最近 60 秒'),
                style: TextStyle(color: m.muted, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              big(
                tr('上传'),
                fmtRate(s.traffic.up),
                Mimo.cyan,
                Icons.arrow_upward,
              ),
              const SizedBox(width: 40),
              big(
                tr('下载'),
                fmtRate(s.traffic.down),
                Mimo.violet,
                Icons.arrow_downward,
              ),
            ],
          ),
          const SizedBox(height: 16),
          RateChart(s.trafficHistory, height: 150),
        ],
      ),
    );
  }
}

String fmtExpire(int? expire) {
  if (expire == null) return tr('未提供');
  if (expire == 0) return tr('长期有效');
  final d = DateTime.fromMillisecondsSinceEpoch(expire * 1000).toLocal();
  final days = d.difference(DateTime.now()).inDays;
  final date =
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  return days < 0 ? tr('{0}（已过期）', [date]) : tr('{0}（剩 {1} 天）', [date, days]);
}
