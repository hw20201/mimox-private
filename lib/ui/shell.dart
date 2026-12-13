import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/icons/icons.dart' as prism_icons;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/deep_links.dart';
import '../app/demo.dart';
import '../app/dns_guard.dart';
import '../app/providers.dart';
import '../app/settings.dart';
import '../core_bridge/core_controller.dart';
import '../domain/deep_link.dart';
import '../app/updater.dart' show Release;
import 'common.dart';
import 'compact_home.dart';
import 'dock/navigation_dock.dart' as dock;
import 'prism_bridge.dart';
import 'prism_glyphs.dart';
import 'desktop_frame.dart';
import 'dns_page.dart';
import 'import_page.dart';
import 'node_form.dart';
import 'takeover.dart';
import '../core_bridge/tun_service.dart';
import 'update_ui.dart';
import 'connections_page.dart';
import 'dashboard_page.dart';
import 'earth/earth_page.dart';
import 'logs_page.dart';
import 'profiles_page.dart';
import 'page_chrome.dart';
import 'rules_page.dart';
import 'settings_page.dart';
import 'theme.dart';
import 'tools_page.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';

/// Wide windows (desktop, tablets in landscape) get the sidebar layout.
bool isWideLayout(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= 900;

/// A phone on its side, or a mid-sized window: too short or too wide for a
/// bottom tab bar. The shell uses a slim rail instead.
bool isLandscapePhone(BuildContext context) {
  final sz = MediaQuery.sizeOf(context);
  return !isWideLayout(context) && (sz.width > sz.height || sz.width >= 560);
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

  /// The takeover needs the service or the driver: offer it now.
  StreamSubscription<String>? _needs;
  bool _offering = false;

  /// Smart DNS advisor when a failing node needs user action (e.g. chained proxy).
  StreamSubscription<DnsAdvisory>? _dnsAdvisories;
  bool _showingDnsAdvisory = false;

  /// F-IMP-7: `clash://` and `mimox://` deep links open the import preview only.
  StreamSubscription<DeepLinkImport>? _deepLinks;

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
    demoTab.addListener(_demoTab);
    _needs = s.takeoverNeeds.listen((need) async {
      if (!mounted || _offering) return;
      _offering = true;
      try {
        final ok = need == 'ndis'
            ? await ensureNdis(context, s)
            : await ensureService(context, s);
        if (ok) await s.reapply();
      } finally {
        _offering = false;
      }
    });
    _deepLinks = DeepLinks.instance.stream.listen(_openDeepLink);
    _dnsAdvisories = s.dnsAdvisories.listen(_showDnsAdvisory);
    final pending = DeepLinks.instance.takePending();
    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _openDeepLink(pending),
      );
    }
  }

  void _openDeepLink(DeepLinkImport link) {
    if (!mounted) return;
    expandCompactRequest.value++;
    final nav = demoNavigator.currentState;
    final route = MaterialPageRoute<void>(
      builder: (_) => ImportPage(
        initialText: link.text,
        initialName: link.name,
        start: ImportStart.deepLink,
      ),
    );
    if (nav != null) {
      unawaited(nav.push(route));
    } else {
      unawaited(Navigator.of(context).push(route));
    }
  }

  Future<void> _showDnsAdvisory(DnsAdvisory adv) async {
    if (!mounted || _showingDnsAdvisory) return;
    _showingDnsAdvisory = true;
    try {
      final isChain = adv.kind == DnsAdvisoryKind.needsChainedProxy;
      final title = isChain
          ? tr('「{0}」可能受 DNS 污染或直连限制', [adv.nodeName])
          : tr('当前自定义 DNS 可能返回了异常地址');
      final body = isChain
          ? (adv.hasFrontCandidates
                ? tr(
                    '当前网络无法直连海外 DNS，裸连域名 {0} 时解析结果可能被污染或握手被拦截。\n\n建议为该节点设置一个前置链式代理（设置后 MimoX 会自动经前置代理走海外 DoH 解析该域名），或在节点编辑中将地址改为已验证的真实 IP。',
                    [adv.host],
                  )
                : tr(
                    '当前网络无法直连海外 DNS，裸连域名 {0} 时解析结果可能被污染或握手被拦截。\n\n建议先导入一个可用节点作为它的前置链式代理，或在节点编辑中将地址改为已验证的真实 IP。',
                    [adv.host],
                  ))
          : tr(
              '检测到当前网络可直连海外 DoH，但与你自定义 DNS 对 {0} 的解析结果不一致。\n\n建议在「DNS 与 TUN」中切回「跟随系统 / 路由器（默认）」或「海外 DoH」。',
              [adv.host],
            );
      final action = await prism.showFloatingDialog<bool>(
        context: context,
        child: Builder(
          builder: (c) => prism.AlertDialog(
            title: title,
            actions: [
              prism.TextButton(
                onPressed: () => Navigator.of(c).pop(false),
                child: Text(tr('暂不处理')),
              ),
              prism.FilledButton(
                onPressed: () => Navigator.of(c).pop(true),
                child: Text(isChain ? tr('配置链式代理') : tr('打开 DNS 设置')),
              ),
            ],
            child: Text(body),
          ),
        ),
      );
      if (action == true && mounted) {
        if (isChain) {
          await push(context, NodeFormPage(nodeId: adv.nodeId));
        } else {
          await push(context, const DnsTunPage());
        }
      }
    } finally {
      _showingDnsAdvisory = false;
    }
  }

  @override
  void dispose() {
    _notices?.cancel();
    _updates?.cancel();
    _needs?.cancel();
    _dnsAdvisories?.cancel();
    _deepLinks?.cancel();
    demoTab.removeListener(_demoTab);
    super.dispose();
  }

  void _demoTab() {
    final id = demoTab.value;
    if (id != null && mounted) setState(() => _tab = id);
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
      // 代理页暂时不出现在底栏：地球页已经能选主出口组的节点，代理页保留
      // 作为代码与路由（proxies_page.dart），要恢复只需把这条 _Dest 加回来。
      _Dest(
        'profiles',
        tr('配置'),
        Icons.layers_outlined,
        Icons.layers,
        () => const ProfilesPage(),
        header: false,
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
    final mode = ref.watch(settingsProvider).uiMode;
    final wide = isWideLayout(context);
    final rail = isLandscapePhone(context);
    // Only the side navigation displays live status.
    final s = wide || rail
        ? ref.watch(appStateProvider)
        : ref.read(appStateProvider);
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
    // Windows: the title bar buttons over the globe are drawn light (only
    // while no other page is pushed on top).
    final overDark = immersive && (ModalRoute.of(context)?.isCurrent ?? true);
    if (DesktopFrame.enabled && captionOverDark.value != overDark) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => captionOverDark.value = overDark,
      );
    }

    // Each page carries its own safe area and theme, so a page that is
    // fading out keeps its look and layout instead of jumping.
    Widget pageFor(_Dest x) {
      Widget p = x.build();
      if (x.header) {
        p = MimoPageChrome(
          header: PageHeader(
            x.label,
            padding: EdgeInsets.fromLTRB(wide ? 28 : 20, wide ? 22 : 12, 16, 4),
          ),
          child: p,
        );
      }
      final imm = x.id == 'home' && earth;
      final safeTop = !imm && !x.header && x.id != 'profiles';
      p = wide || rail
          // The globe and floating headers own their top clearance.
          ? SafeArea(left: false, top: safeTop, child: p)
          : SafeArea(top: safeTop, bottom: false, child: p);
      return imm ? Theme(data: earthPageTheme, child: p) : p;
    }

    final body = _TabStack(
      current: d.id,
      dir: _dir,
      vertical: wide || rail,
      generation: earth ? mode.name : '$mode/$wide',
      order: [for (final x in dests) x.id],
      build: (id) => pageFor(dests.firstWhere((x) => x.id == id)),
    );

    final base = Theme.of(context);
    // Earth mode already uses the space theme. Animate the chrome only when
    // a dynamic accent actually differs, keeping retained pages out of it.
    Widget themed(Widget w) {
      return AnimatedTheme(
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        data:
            immersive &&
                base.colorScheme.primary != earthPageTheme.colorScheme.primary
            ? ThemeData.localize(
                earthPageTheme,
                base.typography.geometryThemeFor(
                  MaterialLocalizations.of(context).scriptCategory,
                ),
              )
            : base,
        child: w,
      );
    }

    // One scaffold for every layout, the pages always in the same keyed slot:
    // turning the phone swaps the navigation around them without rebuilding
    // them (the globe keeps its state and can glide to its new place).
    //
    // The dock floats: the pages run behind it instead of ending at a strip
    // of scaffold colour, so there is no seam at its top edge (and the pill's
    // blur has something to blur). Scaffold adds the dock's height to the
    // body's bottom MediaQuery padding, and pages pad their content by it.
    return themed(
      Scaffold(
        extendBody: true,
        body: Row(
          children: [
            // Sidebar, rail or nothing: the slot's width glides between them
            // while one fades into the other, so the pages beside resize
            // smoothly instead of jumping.
            _NavSlot(
              key: const ValueKey('nav'),
              mode: wide ? 2 : (rail ? 1 : 0),
              sidebar: () => _Sidebar(
                key: const ValueKey('nav-sidebar'),
                s: s,
                dests: dests,
                index: index,
                onSelect: go,
              ),
              rail: () => _Rail(
                key: const ValueKey('nav-rail'),
                s: s,
                dests: dests,
                index: index,
                onSelect: go,
              ),
            ),
            Expanded(
              key: const ValueKey('pages'),
              child: Theme(data: base, child: body),
            ),
          ],
        ),
        bottomNavigationBar: AnimatedSwitcher(
          duration: const Duration(milliseconds: 380),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (c, a) => SizeTransition(
            sizeFactor: a,
            alignment: Alignment.topCenter,
            child: FadeTransition(opacity: a, child: c),
          ),
          child: wide || rail
              ? const SizedBox(key: ValueKey('no-tabs'), width: double.infinity)
              : _TabBar(
                  key: const ValueKey('tabs'),
                  dests: dests,
                  index: index,
                  onSelect: go,
                  earth: earth,
                ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- tab switching

/// The tab pages stay alive once visited; hidden pages pause their tickers.
/// Crossfade without an empty frame, preserving the current pose if another
/// tab is selected before the previous transition finishes.
typedef _TabPose = ({double opacity, Offset offset});

class _TabStack extends StatefulWidget {
  const _TabStack({
    required this.current,
    required this.dir,
    this.vertical = false,
    required this.generation,
    required this.order,
    required this.build,
  });
  final String current;
  final int dir;

  /// Moves along y (beside a vertical navigation) instead of x.
  final bool vertical;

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
  static const _visible = (opacity: 1.0, offset: Offset.zero);
  late var _from = <String, _TabPose>{widget.current: _visible};
  late var _to = <String, _TabPose>{widget.current: _visible};

  _TabPose _pose(String id) {
    final from = _from[id]!;
    final to = _to[id]!;
    final t = Curves.easeOutCubic.transform(_ctl.value);
    return (
      opacity: from.opacity + (to.opacity - from.opacity) * t,
      offset: Offset.lerp(from.offset, to.offset, t)!,
    );
  }

  @override
  void didUpdateWidget(_TabStack old) {
    super.didUpdateWidget(old);
    if (old.generation != widget.generation) {
      _visited
        ..clear()
        ..add(widget.current);
      _from = {widget.current: _visible};
      _to = {widget.current: _visible};
      _ctl.value = 1;
    } else if (old.current != widget.current) {
      final poses = {for (final id in _visited) id: _pose(id)};
      final shift = widget.vertical
          ? Offset(0, _shiftY * widget.dir)
          : Offset(_shift * widget.dir, 0);
      _visited.add(widget.current);
      _from = {
        for (final id in _visited)
          id: (poses[id]?.opacity ?? 0) > 0
              ? poses[id]!
              : (opacity: 0.0, offset: shift),
      };
      _to = {
        for (final id in _visited)
          id: id == widget.current
              ? _visible
              : (opacity: 0.0, offset: -shift * 0.6),
      };
      _ctl.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  static const _shift = 28.0;
  static const _shiftY = 36.0;

  @override
  Widget build(BuildContext context) {
    final pages = {
      for (final id in widget.order)
        if (_visited.contains(id)) id: widget.build(id),
    };
    return AnimatedBuilder(
      animation: _ctl,
      builder: (context, _) => Stack(
        fit: StackFit.expand,
        children: [
          for (final e in pages.entries)
            KeyedSubtree(
              key: ValueKey(e.key),
              child: _layer(
                e.value,
                current: e.key == widget.current,
                pose: _pose(e.key),
              ),
            ),
        ],
      ),
    );
  }

  Widget _layer(Widget page, {required bool current, required _TabPose pose}) {
    final shown = current || pose.opacity > 0;
    final scale = 0.97 + 0.03 * pose.opacity;
    return Offstage(
      offstage: !shown,
      child: TickerMode(
        // The controller above still moves both layers. Reuse the outgoing
        // page's last paint instead of ticking the globe under the new page.
        enabled: current,
        child: IgnorePointer(
          ignoring: !current,
          child: Opacity(
            opacity: shown ? pose.opacity.clamp(0.0, 1.0) : 0,
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.translationValues(
                pose.offset.dx,
                pose.offset.dy,
                0,
              )..scaleByDouble(scale, scale, 1, 1),
              child: RepaintBoundary(child: page),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- desktop

/// The navigation beside the pages: 0 none (tab bar below), 1 rail, 2
/// sidebar. Its width animates between them; the old navigation fades out
/// at its own width (clipped) while the new one fades in.
class _NavSlot extends StatefulWidget {
  const _NavSlot({
    super.key,
    required this.mode,
    required this.sidebar,
    required this.rail,
  });
  final int mode;
  final Widget Function() sidebar, rail;
  @override
  State<_NavSlot> createState() => _NavSlotState();
}

class _NavSlotState extends State<_NavSlot> {
  static const _d = Duration(milliseconds: 420);
  static const _widths = [0.0, 72.0, 236.0];
  late var _shown = {widget.mode};
  Timer? _prune;

  @override
  void didUpdateWidget(_NavSlot old) {
    super.didUpdateWidget(old);
    if (old.mode != widget.mode) {
      _shown.add(widget.mode);
      _prune?.cancel();
      _prune = Timer(_d, () {
        if (mounted) setState(() => _shown = {widget.mode});
      });
    }
  }

  @override
  void dispose() {
    _prune?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget layer(int mode, Widget Function() build) {
      final on = widget.mode == mode;
      return Positioned(
        left: 0,
        top: 0,
        bottom: 0,
        width: _widths[mode],
        child: IgnorePointer(
          ignoring: !on,
          child: AnimatedOpacity(
            duration: on ? _d : _d * 0.6,
            curve: on
                ? const Interval(0.3, 1, curve: Curves.easeOut)
                : Curves.easeIn,
            opacity: on ? 1 : 0,
            child: build(),
          ),
        ),
      );
    }

    return AnimatedContainer(
      duration: _d,
      curve: Curves.easeInOutCubic,
      width: _widths[widget.mode],
      child: ClipRect(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (_shown.contains(2)) layer(2, widget.sidebar),
            if (_shown.contains(1)) layer(1, widget.rail),
          ],
        ),
      ),
    );
  }
}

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
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Stack(
                  children: [
                    // One highlight that glides to the selected entry.
                    AnimatedPositioned(
                      duration: const Duration(milliseconds: 380),
                      curve: Curves.easeInOutCubic,
                      top: index * _NavItem.step + 2,
                      left: 0,
                      right: 0,
                      height: _NavItem.height,
                      child: IgnorePointer(
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: m.accentSoft,
                            borderRadius: BorderRadius.circular(kRadiusSmall),
                          ),
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.only(left: 12),
                          child: Container(
                            width: 3,
                            height: 18,
                            decoration: BoxDecoration(
                              gradient: m.accent,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Column(
                      children: [
                        for (var i = 0; i < dests.length; i++)
                          _NavItem(
                            d: dests[i],
                            selected: i == index,
                            onTap: () => onSelect(i),
                          ),
                      ],
                    ),
                  ],
                ),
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

  static const height = 44.0;
  static const step = height + 4;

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
            height: _NavItem.height,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            // The selected look is the sliding highlight behind; only hover here.
            decoration: BoxDecoration(
              color: !sel && _hover ? m.panelHigh : Colors.transparent,
              borderRadius: BorderRadius.circular(kRadiusSmall),
            ),
            child: Row(
              children: [
                const SizedBox(width: 13),
                Icon(
                  sel ? widget.d.selected : widget.d.icon,
                  size: 20,
                  color: sel ? cs.primary : m.muted,
                ),
                const SizedBox(width: 12),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 200),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                    color: sel ? cs.onSurface : m.muted,
                  ),
                  child: Text(widget.d.label),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A small round connect / disconnect button (sidebar card and rail).
class _MiniPower extends StatelessWidget {
  const _MiniPower({required this.s, this.size = 34});
  final AppState s;
  final double size;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final on = s.running;
    final busy =
        s.busy ||
        s.status.state == CoreState.starting ||
        s.status.state == CoreState.stopping;
    return Tooltip(
      message: on ? tr('断开') : tr('连接'),
      child: GestureDetector(
        onTap: busy ? null : (on ? s.disconnect : s.connect),
        child: MouseRegion(
          cursor: busy ? SystemMouseCursors.basic : SystemMouseCursors.click,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: on ? m.accent : null,
              color: on ? null : m.panelHigh,
              border: Border.all(color: on ? Colors.transparent : m.border),
              boxShadow: on
                  ? [
                      BoxShadow(
                        color: m.glow.withValues(alpha: 0.45),
                        blurRadius: 12,
                      ),
                    ]
                  : null,
            ),
            child: busy
                ? Padding(
                    padding: EdgeInsets.all(size * 0.28),
                    child: prism.ActivityIndicator(
                      size: size * 0.44,
                      color: on ? Colors.white : m.muted,
                    ),
                  )
                : Icon(
                    Icons.power_settings_new_rounded,
                    size: size * 0.5,
                    color: on ? Colors.white : m.muted,
                  ),
          ),
        ),
      ),
    );
  }
}

/// The sidebar's live card: state and a connect button, the exit in use,
/// what is taken over (desktop), the speeds and their last minute.
class _StatusCard extends ConsumerWidget {
  const _StatusCard({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(trafficStatsProvider);
    final m = Mimo.of(context);
    final on = s.running;
    final g = s.primaryGroup;
    final chain = g == null ? const <String>[] : s.chainOf(g.name);
    final exit = chain.isEmpty ? null : chain.last;
    final st = s.settings;
    final capture = takeoverCapture(s);
    final modes = [
      if (TunService.supported) ...[
        ('sys', tr('系统代理'), st.systemProxy, s.systemProxyActive),
        (
          'proc',
          tr('进程'),
          capture == 'proc',
          s.tunStatus.proxify || (s.tunStatus.running && s.tunStatus.only),
        ),
        (
          'tun',
          'TUN',
          capture == 'tun',
          s.tunStatus.running && !s.tunStatus.only,
        ),
      ],
    ];
    TextStyle num = const TextStyle(
      fontSize: 12,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      on ? tr('已连接') : tr('未连接'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      exit ?? s.activeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: m.muted),
                    ),
                  ],
                ),
              ),
              _MiniPower(s: s),
            ],
          ),
          if (modes.isNotEmpty) ...[
            const SizedBox(height: 10),
            // What is taken over; tap one to switch it (same as on the home
            // page). 系统代理 stands apart; 进程 and TUN share one track, only
            // one of them lit.
            Builder(
              builder: (context) {
                final cs = Theme.of(context).colorScheme;
                Widget pill(
                  (String, String, bool, bool) x, {
                  BorderRadius? radius,
                  bool framed = true,
                }) {
                  final (id, label, want, active) = x;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: s.busy ? null : () => toggleTakeover(context, s, id),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      height: framed ? 24 : 22,
                      alignment: Alignment.center,
                      // Running: filled. Chosen, not running yet: outlined.
                      decoration: BoxDecoration(
                        gradient: want && active ? m.accent : null,
                        color: want && active
                            ? null
                            : (want
                                  ? cs.primary.withValues(alpha: 0.08)
                                  : Colors.transparent),
                        borderRadius: radius ?? BorderRadius.circular(8),
                        border: want && !active
                            ? Border.all(color: cs.primary, width: 1.2)
                            : framed
                            ? Border.all(
                                color: want ? Colors.transparent : m.border,
                              )
                            : null,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.fade,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: want
                                    ? (active ? Colors.white : cs.primary)
                                    : m.muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return Row(
                  children: [
                    Expanded(child: pill(modes[0])),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: Container(
                        height: 24,
                        padding: const EdgeInsets.all(1),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: m.border),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: pill(
                                modes[1],
                                framed: false,
                                radius: BorderRadius.circular(7),
                              ),
                            ),
                            Expanded(
                              child: pill(
                                modes[2],
                                framed: false,
                                radius: BorderRadius.circular(7),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
          const SizedBox(height: 10),
          RateChart(s.trafficHistory, height: 34, showGrid: false),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(Icons.arrow_upward_rounded, size: 14, color: Mimo.cyan),
              const SizedBox(width: 4),
              Expanded(child: Text(fmtRate(s.traffic.up), style: num)),
              Icon(Icons.arrow_downward_rounded, size: 14, color: Mimo.violet),
              const SizedBox(width: 4),
              Expanded(child: Text(fmtRate(s.traffic.down), style: num)),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- phone

/// The bottom navigation, prism_ui's floating glass dock: a translucent
/// capsule with the selected entry's lens inside it. The tiny window keeps
/// the plain bar: the dock needs room for a label under every icon.
class _TabBar extends StatelessWidget {
  const _TabBar({
    super.key,
    required this.dests,
    required this.index,
    required this.onSelect,
    required this.earth,
  });
  final List<_Dest> dests;
  final int index;
  final ValueChanged<int> onSelect;
  final bool earth;

  prism_icons.Glyph _glyphOf(String id) => switch (id) {
    'home' => earth ? DockGlyphs.globe : DockGlyphs.home,
    'profiles' => DockGlyphs.profiles,
    'tools' => DockGlyphs.tools,
    'settings' => DockGlyphs.settings,
    _ => DockGlyphs.home,
  };

  @override
  Widget build(BuildContext context) {
    final sz = MediaQuery.sizeOf(context);
    final tiny = sz.width < 300 || sz.height < 480;
    if (tiny) return _miniBar(context);
    return PrismBridge(
      child: dock.NavigationDock(
        destinations: [
          for (final d in dests)
            dock.NavigationDockDestination(
              glyph: _glyphOf(d.id),
              label: d.label,
            ),
        ],
        selectedIndex: index,
        onSelected: onSelect,
      ),
    );
  }

  Widget _miniBar(BuildContext context) {
    final m = Mimo.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: m.panel.withValues(alpha: 0.94),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              for (var i = 0; i < dests.length; i++)
                Expanded(
                  child: _TabItem(
                    d: dests[i],
                    selected: i == index,
                    compact: true,
                    onTap: () => onSelect(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Landscape phone and narrow desktop windows: the tab bar stood on its
/// side, icons only, so the pages keep their full height. One highlight
/// glides between the entries; the connect button stays at the bottom, so
/// it is reachable on every page however small the window.
class _Rail extends StatelessWidget {
  const _Rail({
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

  static const _item = 46.0;
  static const _step = _item + 8;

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
                children: [
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        child: SizedBox(
                          height: dests.length * _step,
                          width: _item,
                          child: Stack(
                            children: [
                              AnimatedPositioned(
                                duration: const Duration(milliseconds: 380),
                                curve: Curves.easeInOutCubic,
                                top: index * _step + 4,
                                left: 0,
                                width: _item,
                                height: _item,
                                child: IgnorePointer(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                ),
                              ),
                              Column(
                                children: [
                                  for (var i = 0; i < dests.length; i++)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 4,
                                      ),
                                      child: Tooltip(
                                        message: dests[i].label,
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () => onSelect(i),
                                          child: SizedBox(
                                            width: _item,
                                            height: _item,
                                            child:
                                                TweenAnimationBuilder<double>(
                                                  tween: Tween(
                                                    end: i == index ? 1 : 0,
                                                  ),
                                                  duration: const Duration(
                                                    milliseconds: 300,
                                                  ),
                                                  curve: Curves.easeOutCubic,
                                                  builder: (context, t, _) =>
                                                      Icon(
                                                        i == index
                                                            ? dests[i].selected
                                                            : dests[i].icon,
                                                        size: 22,
                                                        color: Color.lerp(
                                                          m.muted,
                                                          Theme.of(context)
                                                              .colorScheme
                                                              .primary,
                                                          t,
                                                        ),
                                                      ),
                                                ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  _MiniPower(s: s, size: 42),
                  const SizedBox(height: 4),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabItem extends StatefulWidget {
  const _TabItem({
    required this.d,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });
  final _Dest d;
  final bool selected;

  /// Icon only (tiny windows).
  final bool compact;
  final VoidCallback onTap;

  @override
  State<_TabItem> createState() => _TabItemState();
}

class _TabItemState extends State<_TabItem> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final color = widget.selected ? accent : m.muted;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapCancel: () => _set(false),
      onTapUp: (_) => _set(false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.94 : 1,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // The pill behind the icon, like a Material navigation bar's
            // indicator: it grows in under the selected entry only.
            AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              width: widget.compact ? 32 : 52,
              height: widget.compact ? 26 : 30,
              decoration: BoxDecoration(
                color: widget.selected
                    ? accent.withValues(alpha: 0.15)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(15),
              ),
              child: Icon(
                widget.selected ? widget.d.selected : widget.d.icon,
                size: 21,
                color: color,
              ),
            ),
            if (!widget.compact) ...[
              const SizedBox(height: 2),
              Text(
                widget.d.label,
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1,
                  fontWeight: widget.selected
                      ? FontWeight.w600
                      : FontWeight.w500,
                  color: color,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
