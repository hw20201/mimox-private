import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/providers.dart';
import '../app/settings.dart';
import '../core_bridge/core_controller.dart';
import '../app/updater.dart' show Release;
import 'common.dart';
import 'update_ui.dart';
import 'connections_page.dart';
import 'dashboard_page.dart';
import 'earth/earth_page.dart';
import 'logs_page.dart';
import 'profiles_page.dart';
import 'proxies_page.dart';
import 'rules_page.dart';
import 'settings_page.dart';
import 'theme.dart';
import 'tools_page.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';

/// Wide windows (desktop, tablets in landscape) get the sidebar layout.
bool isWideLayout(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= 900;

/// A phone on its side: too short for a bottom tab bar and stacked panels.
/// The shell uses a slim rail and the earth page puts its panel beside the
/// globe.
bool isLandscapePhone(BuildContext context) {
  final sz = MediaQuery.sizeOf(context);
  return !isWideLayout(context) && sz.width > sz.height;
}

class _Dest {
  const _Dest(
    this.id,
    this.label,
    this.icon,
    this.selected,
    this.build, {
    this.header = true,
  });
  final String id, label;
  final IconData icon, selected;
  final Widget Function() build;

  /// False for pages that bring their own app bar or header.
  final bool header;
}

/// SPEC §7. Phones: large-title pages over a floating tab bar (Loon / Stash
/// feel). Desktop: a sidebar with the brand, navigation and a live status
/// card (FlClash-like layout), content on the right.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});
  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  String _tab = 'home';

  /// F-PRX-12: tells the user when MimoX switched a node's core.
  StreamSubscription<String>? _notices;

  /// A newer release found after connecting.
  StreamSubscription<Release>? _updates;

  @override
  void initState() {
    super.initState();
    final s = ref.read(appStateProvider);
    _notices = s.notices.listen((m) {
      if (mounted) snack(context, m);
    });
    _updates = s.updates.prompts.listen((r) {
      if (mounted) showUpdateDialog(context, s, r);
    });
  }

  @override
  void dispose() {
    _notices?.cancel();
    _updates?.cancel();
    super.dispose();
  }

  /// +1 when the new tab is right of the old one, -1 when left: pages slide
  /// in from the side the user moved towards.
  int _dir = 1;

  List<_Dest> _dests(UiMode mode, bool wide) {
    final earth = mode == UiMode.earth;
    return [
      if (earth)
        _Dest(
          'home',
          tr('地球'),
          Icons.public_outlined,
          Icons.public,
          () => const EarthPage(),
          header: false,
        )
      else
        _Dest(
          'home',
          wide ? tr('仪表盘') : tr('首页'),
          Icons.space_dashboard_outlined,
          Icons.space_dashboard,
          () => const DashboardPage(),
          header: false,
        ),
      _Dest(
        'proxies',
        tr('代理'),
        Icons.hub_outlined,
        Icons.hub,
        () => const ProxiesPage(),
      ),
      _Dest(
        'profiles',
        tr('配置'),
        Icons.layers_outlined,
        Icons.layers,
        () => const ProfilesPage(),
      ),
      if (wide && !earth) ...[
        _Dest(
          'conns',
          tr('连接'),
          Icons.swap_vert_outlined,
          Icons.swap_vert,
          () => const ConnectionsPage(),
          header: false,
        ),
        _Dest(
          'rules',
          tr('规则'),
          Icons.rule_outlined,
          Icons.rule,
          () => const RulesPage(),
          header: false,
        ),
        _Dest(
          'logs',
          tr('日志'),
          Icons.article_outlined,
          Icons.article,
          () => const LogsPage(),
          header: false,
        ),
      ],
      if (!earth)
        _Dest(
          'tools',
          tr('工具'),
          Icons.widgets_outlined,
          Icons.widgets,
          () => const ToolsPage(),
        ),
      _Dest(
        'settings',
        tr('设置'),
        Icons.settings_outlined,
        Icons.settings,
        () => const SettingsPage(),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final mode = ref.watch(settingsProvider).uiMode;
    final wide = isWideLayout(context);
    final rail = isLandscapePhone(context);
    final dests = _dests(mode, wide);
    var index = dests.indexWhere((d) => d.id == _tab);
    if (index < 0) index = 0;
    final d = dests[index];
    void go(int i) {
      if (i == index) return;
      setState(() {
        _dir = i > index ? 1 : -1;
        _tab = dests[i].id;
      });
    }

    // The globe runs edge to edge under the status bar, with dark chrome.
    final earth = mode == UiMode.earth;
    final immersive = d.id == 'home' && earth;

    // Each page carries its own safe area and theme, so a page that is
    // fading out keeps its look and layout instead of jumping.
    Widget pageFor(_Dest x) {
      Widget p = x.build();
      if (x.header) {
        p = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageHeader(
              x.label,
              padding: EdgeInsets.fromLTRB(
                wide ? 28 : 20,
                wide ? 22 : 12,
                16,
                4,
              ),
            ),
            Expanded(child: p),
          ],
        );
      }
      final imm = x.id == 'home' && earth;
      p = wide || rail
          ? SafeArea(left: false, top: !(imm && rail), child: p)
          : SafeArea(top: !imm, bottom: false, child: p);
      return imm ? Theme(data: buildMimoTheme(Brightness.dark), child: p) : p;
    }

    final body = Stack(
      children: [
        Positioned.fill(
          child: _TabStack(
            current: d.id,
            dir: _dir,
            // Rail or tab bar shows the same pages: no new generation, so the
            // earth page (and its globe) lives through a rotation.
            generation: '$mode/$wide',
            order: [for (final x in dests) x.id],
            build: (id) => pageFor(dests.firstWhere((x) => x.id == id)),
          ),
        ),
        if (s.busy)
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(minHeight: 2),
          ),
      ],
    );

    // Animated, so entering or leaving Earth fades the chrome instead of snapping.
    Widget themed(Widget w) => AnimatedTheme(
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      data: immersive ? buildMimoTheme(Brightness.dark) : Theme.of(context),
      child: w,
    );

    // One scaffold for every layout, the pages always in the same keyed slot:
    // turning the phone swaps the navigation around them without rebuilding
    // them (the globe keeps its state and can glide to its new place).
    return themed(
      Scaffold(
        body: Row(
          children: [
            if (wide)
              _Sidebar(
                key: const ValueKey('nav-sidebar'),
                s: s,
                dests: dests,
                index: index,
                onSelect: go,
              ),
            if (rail)
              _Rail(
                key: const ValueKey('nav-rail'),
                dests: dests,
                index: index,
                onSelect: go,
              ),
            Expanded(key: const ValueKey('pages'), child: body),
          ],
        ),
        bottomNavigationBar: wide || rail
            ? null
            : _TabBar(dests: dests, index: index, onSelect: go),
      ),
    );
  }
}

// ---------------------------------------------------------------- tab switching

/// The tab pages. A page stays alive once visited (scroll position, the
/// loaded globe), hidden ones are offstage with tickers paused. Switching
/// is a fade-through along the x axis: the old page drifts away and fades
/// out quickly, then the new one glides in from the side you moved to — the
/// two never show at full strength together, so nothing ghosts.
class _TabStack extends StatefulWidget {
  const _TabStack({
    required this.current,
    required this.dir,
    required this.generation,
    required this.order,
    required this.build,
  });
  final String current;
  final int dir;

  /// Changes when the set of pages changes (UI mode, wide/narrow): the kept
  /// pages are dropped then.
  final String generation;
  final List<String> order;
  final Widget Function(String id) build;

  @override
  State<_TabStack> createState() => _TabStackState();
}

class _TabStackState extends State<_TabStack>
    with SingleTickerProviderStateMixin {
  late final _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: 1,
  );
  late final _visited = <String>{widget.current};
  String? _prev;

  @override
  void didUpdateWidget(_TabStack old) {
    super.didUpdateWidget(old);
    if (old.generation != widget.generation) {
      _visited
        ..clear()
        ..add(widget.current);
      _prev = null;
      _ctl.value = 1;
    } else if (old.current != widget.current) {
      _visited.add(widget.current);
      _prev = old.current;
      _ctl.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  static const _shift = 28.0;

  @override
  Widget build(BuildContext context) {
    final pages = {
      for (final id in widget.order)
        if (_visited.contains(id)) id: widget.build(id),
    };
    return AnimatedBuilder(
      animation: _ctl,
      builder: (context, _) {
        final t = _ctl.value;
        final animating = _ctl.isAnimating && _prev != null;
        // Old page: gone in the first third, drifting away. New page: only
        // then, over the rest, decelerating into place — never both at once.
        final outT = Curves.easeInCubic.transform((t / 0.33).clamp(0.0, 1.0));
        final inT = Curves.easeOutCubic.transform(
          ((t - 0.33) / 0.67).clamp(0.0, 1.0),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            for (final e in pages.entries)
              KeyedSubtree(
                key: ValueKey(e.key),
                child: _layer(
                  e.value,
                  current: e.key == widget.current,
                  leaving: animating && e.key == _prev,
                  opacity: e.key == widget.current
                      ? (animating ? inT : 1)
                      : 1 - outT,
                  dx: e.key == widget.current
                      ? (animating ? (1 - inT) * _shift * widget.dir : 0)
                      : -outT * _shift * 0.6 * widget.dir,
                  scale: e.key == widget.current && animating
                      ? 0.97 + 0.03 * inT
                      : 1,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _layer(
    Widget page, {
    required bool current,
    required bool leaving,
    required double opacity,
    required double dx,
    double scale = 1,
  }) {
    final shown = current || leaving;
    return Offstage(
      offstage: !shown,
      child: TickerMode(
        enabled: shown,
        child: IgnorePointer(
          ignoring: !current,
          child: Opacity(
            opacity: shown ? opacity.clamp(0.0, 1.0) : 0,
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.translationValues(dx, 0, 0)
                ..scaleByDouble(scale, scale, 1, 1),
              child: RepaintBoundary(child: page),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- desktop

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    super.key,
    required this.s,
    required this.dests,
    required this.index,
    required this.onSelect,
  });
  final AppState s;
  final List<_Dest> dests;
  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Container(
      width: 236,
      decoration: BoxDecoration(
        color: m.panel,
        border: Border(right: BorderSide(color: m.border)),
      ),
      child: SafeArea(
        right: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 16, 22),
              child: Row(
                children: [
                  const LogoMark(size: 34),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const GradientText(
                        'MimoX',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.4,
                        ),
                      ),
                      Text(
                        tr('mihomo 内核'),
                        style: TextStyle(fontSize: 11, color: m.muted),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (var i = 0; i < dests.length; i++)
                    _NavItem(
                      d: dests[i],
                      selected: i == index,
                      onTap: () => onSelect(i),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: _StatusCard(s: s),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.d,
    required this.selected,
    required this.onTap,
  });
  final _Dest d;
  final bool selected;
  final VoidCallback onTap;
  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final cs = Theme.of(context).colorScheme;
    final sel = widget.selected;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            curve: Curves.easeOutCubic,
            duration: const Duration(milliseconds: 160),
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              gradient: sel ? m.accentSoft : null,
              color: sel ? null : (_hover ? m.panelHigh : Colors.transparent),
              borderRadius: BorderRadius.circular(kRadiusSmall),
            ),
            child: Row(
              children: [
                AnimatedContainer(
                  curve: Curves.easeOutCubic,
                  duration: const Duration(milliseconds: 160),
                  width: 3,
                  height: sel ? 18 : 0,
                  margin: const EdgeInsets.only(right: 10),
                  decoration: BoxDecoration(
                    gradient: m.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Icon(
                  sel ? widget.d.selected : widget.d.icon,
                  size: 20,
                  color: sel ? cs.primary : m.muted,
                ),
                const SizedBox(width: 12),
                Text(
                  widget.d.label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                    color: sel ? cs.onSurface : m.muted,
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

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final on = s.running;
    final busy =
        s.busy ||
        s.status.state == CoreState.starting ||
        s.status.state == CoreState.stopping;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: on ? m.accentSoft : null,
        color: on ? null : m.panelHigh,
        borderRadius: BorderRadius.circular(kRadius),
        border: Border.all(color: m.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              StatusDot(on: on),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  on ? tr('已连接') : tr('未连接'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              SizedBox(
                height: 28,
                child: Switch(
                  value: on,
                  onChanged: busy
                      ? null
                      : (_) => on ? s.disconnect() : s.connect(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(Icons.arrow_upward_rounded, size: 14, color: Mimo.cyan),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  fmtRate(s.traffic.up),
                  style: const TextStyle(
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Icon(Icons.arrow_downward_rounded, size: 14, color: Mimo.violet),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  fmtRate(s.traffic.down),
                  style: const TextStyle(
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- phone

/// Floating, blurred tab bar; the selected tab grows a gradient capsule
/// with its label.
class _TabBar extends StatelessWidget {
  const _TabBar({
    required this.dests,
    required this.index,
    required this.onSelect,
  });
  final List<_Dest> dests;
  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(26),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              height: 64,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: m.panel.withValues(alpha: 0.86),
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: m.border),
              ),
              // The selected tab takes two shares of the width; the widths
              // animate, so the capsule glides to the new tab.
              child: LayoutBuilder(
                builder: (context, c) {
                  final unit = c.maxWidth / (dests.length + 1);
                  return Row(
                    children: [
                      for (var i = 0; i < dests.length; i++)
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 320),
                          curve: Curves.easeOutCubic,
                          width: i == index ? unit * 2 : unit,
                          child: _TabItem(
                            d: dests[i],
                            selected: i == index,
                            onTap: () => onSelect(i),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Landscape phone: the tab bar stood on its side, icons only, so the pages
/// keep their full height.
class _Rail extends StatelessWidget {
  const _Rail({
    super.key,
    required this.dests,
    required this.index,
    required this.onSelect,
  });
  final List<_Dest> dests;
  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return SafeArea(
      right: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 10, 4, 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              width: 60,
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: m.panel.withValues(alpha: 0.86),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: m.border),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < dests.length; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Tooltip(
                        message: dests[i].label,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => onSelect(i),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              gradient: i == index ? m.accent : null,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Icon(
                              i == index ? dests[i].selected : dests[i].icon,
                              size: 22,
                              color: i == index ? Colors.white : m.muted,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabItem extends StatelessWidget {
  const _TabItem({
    required this.d,
    required this.selected,
    required this.onTap,
  });
  final _Dest d;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Center(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          height: 44,
          padding: EdgeInsets.symmetric(horizontal: selected ? 14 : 0),
          decoration: BoxDecoration(
            gradient: selected ? m.accent : null,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSwitcher(
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                duration: const Duration(milliseconds: 220),
                transitionBuilder: (c, a) => ScaleTransition(
                  scale: Tween(begin: 0.7, end: 1.0).animate(a),
                  child: FadeTransition(opacity: a, child: c),
                ),
                child: Icon(
                  selected ? d.selected : d.icon,
                  key: ValueKey(selected),
                  size: 22,
                  color: selected ? Colors.white : m.muted,
                ),
              ),
              // The label unfolds from the icon.
              Flexible(
                child: ClipRect(
                  child: AnimatedAlign(
                    duration: const Duration(milliseconds: 320),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.centerLeft,
                    widthFactor: selected ? 1 : 0,
                    child: AnimatedOpacity(
                      curve: Curves.easeOutCubic,
                      duration: const Duration(milliseconds: 220),
                      opacity: selected ? 1 : 0,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Text(
                          d.label,
                          maxLines: 1,
                          overflow: TextOverflow.fade,
                          softWrap: false,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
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
      ),
    );
  }
}
