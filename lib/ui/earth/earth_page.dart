import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../app/host_resolver.dart';
import '../../app/providers.dart';
import '../../core_bridge/core_controller.dart';
import '../../domain/geo_region.dart';
import '../../domain/mmdb.dart';
import '../../l10n/l10n.dart';
import '../common.dart';
import '../shell.dart';
import '../theme.dart';
import '../takeover.dart';
import '../../core_bridge/tun_service.dart';
import '../widgets.dart';
import 'flip.dart';
import '../segments.dart';
import '../profile_picker.dart';
import 'globe.dart';

/// Earth mode home (replaces the old simple mode): the nodes of the default
/// exit group sit on a globe as landmarks, one per region. Tap a landmark
/// (or a region chip) to pick a node there.
class EarthPage extends ConsumerStatefulWidget {
  const EarthPage({super.key});
  @override
  ConsumerState<EarthPage> createState() => _EarthPageState();
}

/// Nodes grouped by the region their name points at.
class RegionNodes {
  RegionNodes(this.region, this.nodes);
  final Region? region;
  final List<String> nodes;
  String get id => region?.code ?? '?';
  String get name =>
      region == null ? tr('未识别地区') : (L10n.english ? region!.en : region!.zh);
}

/// mihomo's GeoIP database, loaded once for nodes whose names carry no
/// location (docs/M3.3.md R3).
MmdbReader? _geo;
Future<void>? _geoLoad;

Future<void> loadGeoIp() => _geoLoad ??= () async {
  try {
    final data = await rootBundle.load('assets/geo/geoip.metadb');
    _geo = MmdbReader(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } catch (_) {}
}();

/// Reloads the in-memory GeoIP reader from a freshly updated `geoip.metadb`.
Future<void> reloadGeoIpFromFile(File file) async {
  try {
    if (!await file.exists() || await file.length() == 0) return;
    final bytes = await file.readAsBytes();
    _geo = MmdbReader(bytes);
    _geoLoad = Future.value();
  } catch (_) {}
}

final _serverCache = <int, String?>{};
var _serverCacheRev = -1;

/// Region of a proxy by name, else by its server's GeoIP country.
Region? nodeRegion(AppState s, String name) {
  if (_serverCacheRev != s.dataRevision) {
    _serverCache.clear();
    _serverCacheRev = s.dataRevision;
  }
  final node = s.nodeByName[name];
  String? server;
  if (node != null) {
    server = _serverCache.putIfAbsent(node.id, () {
      try {
        return nodeSpecOf(node)?['server'] as String?;
      } catch (_) {
        return null;
      }
    });
  }
  final direct = regionFor(name, server: server, geoip: _geo?.country);
  if (direct != null || server == null || _geo == null) return direct;
  final ip = HostResolver.instance.resolve(server)?.primaryIp;
  return ip == null ? null : regionFor(name, server: ip, geoip: _geo?.country);
}

List<RegionNodes> groupByRegion(
  List<String> nodes,
  Region? Function(String) regionOf,
) {
  final by = <String, RegionNodes>{};
  for (final n in nodes) {
    final r = regionOf(n);
    by.putIfAbsent(r?.code ?? '?', () => RegionNodes(r, [])).nodes.add(n);
  }
  final list = by.values.toList()
    ..sort((a, b) {
      if (a.region == null) return 1;
      if (b.region == null) return -1;
      return b.nodes.length.compareTo(a.nodes.length);
    });
  return list;
}

class _EarthPageState extends ConsumerState<EarthPage> {
  ({double lat, double lon})? _focus;
  String? _lastLeaf;
  final _globeKey = GlobalKey();
  final _pageKey = GlobalKey();
  String? _lastWide;
  int _layoutSwitches = 0;

  /// The stacked bottom panel, measured after each frame: deciding whether
  /// the globe gets more room side by side needs its real height.
  final _panelKey = GlobalKey();
  double _panelH = 300;

  /// Side by side because the window is too short for the stacked globe
  /// (kept with some slack, so it does not flap at the boundary).
  bool _roomWide = false;

  /// Stacked and short: the stats strip folds away so the globe keeps a
  /// usable size (with slack, so it does not flap).
  bool _tight = false;

  /// How much the home shows (stacked): [_Density.full], a [_Density.compact]
  /// panel once the full one would squeeze the globe, and [_Density.mini] -
  /// only the switch, the node and the speed - when even that does not fit.
  _Density _density = _Density.full;

  /// Panel heights last measured in each density (the decisions need the
  /// height of the one not shown).
  /// First guesses until measured: the desktop panel has the takeover row.
  double _fullPanelH = TunService.supported ? 400 : 280;
  double _compactPanelH = TunService.supported ? 230 : 190;

  void _measurePanel() {
    final h = _panelKey.currentContext?.size?.height;
    if (h == null || h <= 0) return;
    if (_density == _Density.full) _fullPanelH = h;
    if (_density == _Density.compact) _compactPanelH = h;
    if ((h - _panelH).abs() > 4) setState(() => _panelH = h);
  }

  /// With slack both ways, so a window resized slowly does not flap.
  _Density _pickDensity(Size page, Size screen) {
    if (page.isEmpty) return _density;
    final landscape = screen.width > screen.height;
    // Mini: a sliver of a window. A landscape phone keeps the side panel.
    final tinyIn = page.width < 250 || (!landscape && page.height < 400);
    final tinyOut = page.width > 280 && (landscape || page.height > 440);
    // What the globe gets above each panel (stats strip folded).
    final want = math.min(page.width - 48, 260.0) * 0.75;
    final fullRoom = page.height - 72 - _fullPanelH;
    final compactRoom = page.height - 72 - _compactPanelH;
    final miniFromCompact = !landscape && compactRoom < 110;
    final compactBack = landscape || compactRoom > 150;
    switch (_density) {
      case _Density.mini:
        if (!tinyOut || !compactBack) return _Density.mini;
        return fullRoom > want + 40 ? _Density.full : _Density.compact;
      case _Density.compact:
        if (tinyIn || miniFromCompact) return _Density.mini;
        return fullRoom > want + 40 ? _Density.full : _Density.compact;
      case _Density.full:
        if (tinyIn || miniFromCompact) return _Density.mini;
        return fullRoom < want ? _Density.compact : _Density.full;
    }
  }

  void _onHostResolved() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    HostResolver.instance.addListener(_onHostResolved);
    if (_geo == null) {
      loadGeoIp().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    HostResolver.instance.removeListener(_onHostResolved);
    super.dispose();
  }

  ({double lat, double lon}) get _home {
    final loc = WidgetsBinding.instance.platformDispatcher.locale;
    final cc = loc.countryCode ?? (loc.languageCode == 'zh' ? 'CN' : null);
    return homeGuess(cc, DateTime.now().timeZoneOffset);
  }

  int? _best(AppState s, List<String> nodes) {
    int? best;
    for (final n in nodes) {
      final d = s.delays[n];
      if (d == null || d < 0) continue;
      if (best == null || d < best) best = d;
    }
    return best;
  }

  void _openRegion(AppState s, RegionNodes r) {
    if (r.region != null) {
      setState(() => _focus = (lat: r.region!.lat, lon: r.region!.lon));
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      // A light scrim: the globe turning to the region stays visible.
      barrierColor: Colors.black.withValues(alpha: 0.15),
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => _RegionSheet(regionId: r.id),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) => _build(context, c.biggest));

  Widget _build(BuildContext context, Size page) {
    final s = ref.watch(appStateProvider);
    final g = s.primaryGroup;
    final leaves = g == null ? const <String>[] : s.leavesOf(g.name);
    final regions = groupByRegion(leaves, (n) => nodeRegion(s, n));
    final chain = g == null ? const <String>[] : s.chainOf(g.name);
    final leaf = chain.isEmpty ? null : chain.last;
    final selRegion = leaf == null ? null : nodeRegion(s, leaf);
    // Turn to the current exit whenever it changes.
    if (leaf != _lastLeaf) {
      _lastLeaf = leaf;
      if (selRegion != null) _focus = (lat: selRegion.lat, lon: selRegion.lon);
    }
    final m = Mimo.of(context);
    final pins = [
      for (final r in regions)
        if (r.region != null)
          GlobePin(
            id: r.id,
            lat: r.region!.lat,
            lon: r.region!.lon,
            label: '${r.name} ${r.nodes.length}',
            color: _best(s, r.nodes) == null
                ? null
                : m.delay(_best(s, r.nodes)),
            selected: selRegion?.code == r.id,
          ),
    ];
    // Globe on the left, controls on the right: desktop, tablets, and any
    // phone on its side (stacked, the globe would get no height at all).
    final size = MediaQuery.sizeOf(context);
    final short = size.height < 560;
    final panelWidth = size.width >= 1000
        ? 360.0
        : (size.width * 0.42).clamp(280.0, 360.0);
    // A near-square window: stacked, the panel would leave the globe a
    // sliver; side by side it gets the whole height. Whichever gives the
    // bigger globe wins (with slack either way, so it does not flap).
    final stackedRoomy = size.width >= 520;
    final stackedStats = !stackedRoomy || size.height >= 760;
    final topH = 72.0 + (stackedStats ? 96 : 0);
    final stackedD = math.min(page.width - 32, page.height - topH - _fullPanelH);
    final sideD = math.min(page.width - panelWidth, page.height);
    if (!page.isEmpty && page.width - panelWidth >= 200) {
      _roomWide = _roomWide ? sideD > stackedD * 0.9 : sideD > stackedD * 1.15;
    } else {
      _roomWide = false;
    }
    var wide = isWideLayout(context) || size.width > size.height || _roomWide;
    // Narrow enough for the stacked layout to need it (or a sliver of a
    // window either way): a lighter panel, or just the essentials.
    _density = _pickDensity(page, size);
    if (_density == _Density.mini) wide = false;
    if (wide && _density == _Density.compact) _density = _Density.full;
    final dense = _density == _Density.compact;
    // A portrait window or tablet: stacked, but the panel floats at a
    // readable width instead of stretching, and the globe gets the height.
    final roomy = !wide && stackedRoomy;
    // Stacked: what the globe would get with the strip. Too little, and the
    // strip folds away; still too little, and the globe reaches in behind
    // the panel's top (below) instead of shrinking to a dot.
    final globeMin = math.min(page.width - 48, 220.0);
    final withStrip = page.height - 72 - 96 - _panelH;
    _tight = _tight ? withStrip < globeMin + 24 : withStrip < globeMin;
    final stats = (!roomy || size.height >= 760) && !_tight;
    if (!wide && _density != _Density.mini) {
      SchedulerBinding.instance.addPostFrameCallback((_) => mounted ? _measurePanel() : null);
    }
    // Same globe in both layouts (GlobalKey): turning the phone keeps it and
    // glides it to its new place.
    final globe = FlipOnLayout(
      key: _globeKey,
      layout: wide,
      anchor: _pageKey,
      builder: (context, overlay) => Globe(
        pins: pins,
        home: _home,
        focus: _focus,
        showArc: s.running,
        overlayOpacity: overlay,
        onPinTap: (id) => _openRegion(s, regions.firstWhere((r) => r.id == id)),
      ),
    );
    // Panels re-enter on any arrangement change (side by side, stacked,
    // floating card).
    final arrangement = '$wide/$roomy/${_density.name}';
    if (_lastWide != null && _lastWide != arrangement) _layoutSwitches++;
    _lastWide = arrangement;
    // Panels of the new layout fade and slide in while the globe moves.
    Widget panel(Widget w, {Offset from = const Offset(0, 24)}) => _FadeIn(
      key: ValueKey('$arrangement/$_layoutSwitches'),
      animate: _layoutSwitches > 0,
      from: from,
      child: w,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      key: _pageKey,
      // Light status bar icons over space.
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
      ),
      child: Theme(
        // Space is always dark, whatever the app theme.
        data: buildMimoTheme(Brightness.dark, space: true),
        child: Builder(
          builder: (context) {
            final bg = Container(
              decoration: const BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(0, -0.1),
                  radius: 1.1,
                  colors: [Color(0xFF0B0E18), Color(0xFF000000)],
                ),
              ),
              child: const StarField(),
            );
            if (_density == _Density.mini) {
              return Stack(
                children: [
                  Positioned.fill(child: bg),
                  Positioned.fill(
                    child: panel(
                      _MiniHome(
                        s: s,
                        leaf: leaf,
                        region: selRegion,
                        onNode: regions.isEmpty
                            ? null
                            : () => _openRegion(
                                s,
                                regions.firstWhere((r) => selRegion != null && r.id == selRegion.code, orElse: () => regions.first),
                              ),
                      ),
                      from: const Offset(0, 16),
                    ),
                  ),
                ],
              );
            }
            if (wide) {
              return Row(
                children: [
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(child: bg),
                        Positioned.fill(child: globe),
                        Positioned(
                          left: short ? 16 : 28,
                          top:
                              (short ? 10 : 22) +
                              MediaQuery.paddingOf(context).top,
                          right: short ? 16 : 28,
                          child: panel(
                            _TopBar(s: s, leaf: leaf, region: selRegion),
                            from: const Offset(0, -16),
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: panelWidth,
                    child: panel(
                      from: const Offset(40, 0),
                      _SidePanel(
                        s: s,
                        regions: regions,
                        leaf: leaf,
                        best: (n) => _best(s, n),
                        onRegion: (r) => _openRegion(s, r),
                        compact: short,
                      ),
                    ),
                  ),
                ],
              );
            }
            return Stack(
              children: [
                Positioned.fill(child: bg),
                Column(
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        MediaQuery.paddingOf(context).top + 12,
                        16,
                        0,
                      ),
                      child: panel(
                        _TopBar(s: s, leaf: leaf, region: selRegion),
                        from: const Offset(0, -16),
                      ),
                    ),
                    // Folds away (and back) when the window gets too short,
                    // the globe gliding into the room it leaves.
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 380),
                      switchInCurve: Curves.easeInOutCubic,
                      switchOutCurve: Curves.easeInOutCubic,
                      transitionBuilder: (c, a) => SizeTransition(
                        sizeFactor: a,
                        alignment: Alignment.topCenter,
                        child: FadeTransition(opacity: a, child: c),
                      ),
                      child: stats
                            ? Padding(
                                key: const ValueKey('stats'),
                                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                                child: Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(maxWidth: 640),
                                    child: panel(
                                      _StatsStrip(s: s),
                                      from: const Offset(0, -16),
                                    ),
                                  ),
                                ),
                              )
                            : const SizedBox(key: ValueKey('no-stats'), width: double.infinity),
                    ),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, k) {
                          final h = k.maxHeight;
                          final min = math.min(k.maxWidth - 48, 220.0);
                          // At least 55 % of the globe stays above the panel.
                          final d = h >= min ? h : math.min(min, h / 0.55);
                          return OverflowBox(
                            alignment: Alignment.topCenter,
                            minHeight: d,
                            maxHeight: d,
                            child: globe,
                          );
                        },
                      ),
                    ),
                    panel(
                      KeyedSubtree(
                        key: _panelKey,
                        child: roomy
                          ? Padding(
                              padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.paddingOf(context).bottom),
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 580),
                                  child: _BottomPanel(
                                    s: s,
                                    regions: regions,
                                    leaf: leaf,
                                    best: (n) => _best(s, n),
                                    onRegion: (r) => _openRegion(s, r),
                                    floating: true,
                                    dense: dense,
                                  ),
                                ),
                              ),
                            )
                          : _BottomPanel(
                              s: s,
                              regions: regions,
                              leaf: leaf,
                              best: (n) => _best(s, n),
                              onRegion: (r) => _openRegion(s, r),
                              dense: dense,
                            ),
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Fades and slides a panel in after a layout switch; still on first show.
class _FadeIn extends StatelessWidget {
  const _FadeIn({
    super.key,
    required this.animate,
    required this.from,
    required this.child,
  });
  final bool animate;
  final Offset from;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (!animate) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      // Timed with the globe (FlipOnLayout): the new panels arrive while the
      // small globe glides over, before it grows again.
      duration: const Duration(milliseconds: 1700),
      curve: const Interval(0.34, 0.80, curve: Curves.easeInOutCubic),
      builder: (context, t, c) => Opacity(
        opacity: t,
        child: Transform.translate(offset: from * (1 - t), child: c),
      ),
      child: child,
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.s, required this.leaf, required this.region});
  final AppState s;
  final String? leaf;
  final Region? region;
  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  StatusDot(on: s.running),
                  const SizedBox(width: 8),
                  Text(
                    s.running ? tr('已连接') : tr('未连接'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                // Fixed line height: different glyphs must not move the
                // strip and globe below by a pixel or two.
                strutStyle: const StrutStyle(
                  fontSize: 13,
                  height: 1.4,
                  forceStrutHeight: true,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                s.busy
                    ? (s.switching ? tr('正在下载新配置的规则集…') : tr('正在应用配置…'))
                    : s.running && region != null
                    ? tr('正在经由 {0}', [L10n.english ? region!.en : region!.zh])
                    : tr('拖动地球，点地标选择节点'),
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.6),
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
        Material(
          color: Colors.white.withValues(alpha: 0.08),
          shape: StadiumBorder(
            side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Builder(builder: (context) => InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => showProfilePicker(context),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.layers_outlined,
                    size: 16,
                    color: Colors.white70,
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 130),
                    child: Text(
                      s.activeLabel,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )),
        ),
      ],
    );
  }
}

/// Phone: frosted panel with the current node, the connect orb and the
/// region chips.
class _BottomPanel extends StatelessWidget {
  const _BottomPanel({
    required this.s,
    required this.regions,
    required this.leaf,
    required this.best,
    required this.onRegion,
    this.floating = false,
    this.dense = false,
  });
  final AppState s;
  final List<RegionNodes> regions;
  final String? leaf;
  final int? Function(List<String>) best;
  final ValueChanged<RegionNodes> onRegion;

  /// Short windows: thinner rows, icons for the takeover, no captions, a
  /// smaller orb - the globe keeps its size instead.
  final bool dense;

  /// A card floating over space (portrait windows, tablets): rounded all
  /// round, the orb beside the controls so the globe keeps the height.
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final radius = floating ? BorderRadius.circular(28) : const BorderRadius.vertical(top: Radius.circular(28));
    final edge = BorderSide(color: Colors.white.withValues(alpha: 0.10));
    final controls = [
      _EarthMode(s: s),
      if (TunService.supported) ...[const SizedBox(height: 10), TakeoverModes(s: s)],
    ];
    if (dense) {
      return ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            decoration: BoxDecoration(
              color: const Color(0xFF0C0E15).withValues(alpha: 0.78),
              borderRadius: radius,
              border: floating ? Border.fromBorderSide(edge) : Border(top: edge),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(child: _CurrentNode(s: s, leaf: leaf, dense: true)),
                    const SizedBox(width: 10),
                    _Orb(s: s, size: 58),
                  ],
                ),
                const SizedBox(height: 8),
                _EarthMode(s: s, dense: true),
                if (TunService.supported) ...[const SizedBox(height: 8), TakeoverModes(s: s, dense: true)],
                const SizedBox(height: 8),
                _RegionChips(s: s, regions: regions, best: best, onRegion: onRegion, height: 32),
              ],
            ),
          ),
        ),
      );
    }
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
          decoration: BoxDecoration(
            color: const Color(0xFF0C0E15).withValues(alpha: 0.78),
            borderRadius: radius,
            border: floating ? Border.fromBorderSide(edge) : Border(top: edge),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (floating)
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _CurrentNode(s: s, leaf: leaf),
                          const SizedBox(height: 12),
                          ...controls,
                        ],
                      ),
                    ),
                    const SizedBox(width: 18),
                    _Orb(s: s, size: 96),
                  ],
                )
              else ...[
                Row(
                  children: [
                    Expanded(
                      child: _CurrentNode(s: s, leaf: leaf),
                    ),
                    const SizedBox(width: 12),
                    _Orb(s: s, size: 84),
                  ],
                ),
                const SizedBox(height: 12),
                ...controls,
              ],
              const SizedBox(height: 12),
              _RegionChips(
                s: s,
                regions: regions,
                best: best,
                onRegion: onRegion,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Orb extends StatelessWidget {
  const _Orb({required this.s, required this.size});
  final AppState s;
  final double size;
  @override
  Widget build(BuildContext context) {
    final busy =
        s.busy ||
        s.status.state == CoreState.starting ||
        s.status.state == CoreState.stopping;
    return PowerOrb(
      on: s.running,
      busy: busy,
      onTap: busy ? null : (s.running ? s.disconnect : s.connect),
      size: size,
    );
  }
}

class _CurrentNode extends StatelessWidget {
  const _CurrentNode({required this.s, required this.leaf, this.dense = false});
  final AppState s;
  final String? leaf;

  /// One line: badge, name, delay (the compact panel).
  final bool dense;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final r = leaf == null ? null : nodeRegion(s, leaf!);
    if (dense) {
      return Row(
        children: [
          _CodeBadge(r?.code ?? '··', size: 34),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              leaf ?? (s.running ? '-' : tr('连接后显示')),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
          if (leaf != null) ...[
            const SizedBox(width: 8),
            DelayPill(s.delays[leaf], testing: s.testing.contains(leaf), onTap: () => s.testOne(leaf!)),
          ],
        ],
      );
    }
    return Row(
      children: [
        _CodeBadge(r?.code ?? '··'),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('当前节点'), style: TextStyle(color: m.muted, fontSize: 12)),
              Text(
                leaf ?? (s.running ? '-' : tr('连接后显示')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              // The delay line keeps its height while disconnected, so the
              // panel (and the globe above it) never changes size.
              SizedBox(
                height: 26,
                child: AnimatedSwitcher(
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  duration: const Duration(milliseconds: 220),
                  layoutBuilder: (cur, prev) => Stack(
                    alignment: Alignment.centerLeft,
                    children: [...prev, ?cur],
                  ),
                  child: leaf == null
                      ? const SizedBox.shrink()
                      : Align(
                          key: ValueKey(leaf),
                          alignment: Alignment.centerLeft,
                          child: DelayPill(
                            s.delays[leaf],
                            testing: s.testing.contains(leaf),
                            onTap: () => s.testOne(leaf!),
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Two-letter region code in a gradient tile (flag emoji do not render on
/// Windows, so codes are used everywhere).
class _CodeBadge extends StatelessWidget {
  const _CodeBadge(this.code, {this.size = 44});
  final String code;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      gradient: Mimo.of(context).accent,
      borderRadius: BorderRadius.circular(size * 0.3),
    ),
    child: Text(
      code,
      style: TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w800,
        fontSize: size * 0.32,
        letterSpacing: 0.5,
      ),
    ),
  );
}

class _RegionChips extends StatelessWidget {
  const _RegionChips({
    required this.s,
    required this.regions,
    required this.best,
    required this.onRegion,
    this.height = 40,
  });
  final AppState s;
  final List<RegionNodes> regions;
  final int? Function(List<String>) best;
  final ValueChanged<RegionNodes> onRegion;
  final double height;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    // Same height with and without chips, so connecting does not resize the
    // panel and shrink the globe.
    return SizedBox(
      height: height,
      child: AnimatedSwitcher(
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        duration: const Duration(milliseconds: 260),
        child: regions.isEmpty
            ? Align(
                key: const ValueKey('empty'),
                alignment: Alignment.centerLeft,
                child: Text(
                  s.running ? tr('默认出口组里没有节点') : tr('连接后，节点会按地区出现在地球上'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: m.muted, fontSize: 13),
                ),
              )
            : _chips(m),
      ),
    );
  }

  Widget _chips(Mimo m) {
    return ListView.separated(
      key: const ValueKey('chips'),
      scrollDirection: Axis.horizontal,
      itemCount: regions.length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (context, i) {
        final r = regions[i];
        final b = best(r.nodes);
        return Material(
          color: Colors.white.withValues(alpha: 0.07),
          shape: StadiumBorder(
            side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
          ),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => onRegion(r),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: b == null ? m.muted : m.delay(b),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    r.name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${r.nodes.length}',
                    style: TextStyle(color: m.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Desktop: connection card and the region list on the right.
class _SidePanel extends StatelessWidget {
  const _SidePanel({
    required this.s,
    required this.regions,
    required this.leaf,
    required this.best,
    required this.onRegion,
    this.compact = false,
  });

  /// A short screen (phone on its side): smaller orb and spacing.
  final bool compact;
  final AppState s;
  final List<RegionNodes> regions;
  final String? leaf;
  final int? Function(List<String>) best;
  final ValueChanged<RegionNodes> onRegion;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF07080D),
        border: Border(left: BorderSide(color: m.border)),
      ),
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          compact ? 12 : 20,
          (compact ? 12 : 20) + MediaQuery.paddingOf(context).top,
          compact ? 12 : 20,
          (compact ? 12 : 20) + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          Panel(
            padding: EdgeInsets.all(compact ? 14 : 20),
            child: compact
                ? Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _CurrentNode(s: s, leaf: leaf),
                          ),
                          const SizedBox(width: 8),
                          _Orb(s: s, size: 72),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _EarthMode(s: s),
                      if (TunService.supported) ...[const SizedBox(height: 10), TakeoverModes(s: s)],
                    ],
                  )
                : Column(
                    children: [
                      _Orb(s: s, size: 120),
                      const SizedBox(height: 16),
                      _CurrentNode(s: s, leaf: leaf),
                      const SizedBox(height: 16),
                      _EarthMode(s: s),
                      if (TunService.supported) ...[const SizedBox(height: 10), TakeoverModes(s: s)],
                    ],
                  ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Text(
                tr('地区'),
                style: TextStyle(
                  color: m.muted,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  letterSpacing: 0.4,
                ),
              ),
              const Spacer(),
              if (regions.isNotEmpty)
                TextButton.icon(
                  onPressed: () =>
                      s.testMany([for (final r in regions) ...r.nodes]),
                  icon: const Icon(Icons.bolt_rounded, size: 16),
                  label: Text(tr('全部测速')),
                ),
            ],
          ),
          const SizedBox(height: 4),
          if (regions.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                s.running ? tr('默认出口组里没有节点') : tr('连接后，节点会按地区出现在地球上'),
                style: TextStyle(color: m.muted),
              ),
            ),
          for (final r in regions)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Panel(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                onTap: () => onRegion(r),
                gradient: leaf != null && r.nodes.contains(leaf)
                    ? m.accentSoft
                    : null,
                child: Row(
                  children: [
                    _CodeBadge(r.region?.code ?? '?', size: 34),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.name,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            tr('{0} 个节点', [r.nodes.length]),
                            style: TextStyle(color: m.muted, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    DelayPill(best(r.nodes)),
                  ],
                ),
              ),
            ),
          // Traffic last: the switch, the mode and the nodes come first.
          const SizedBox(height: 12),
          _StatsCard(s: s),
        ],
      ),
    );
  }
}

/// Nodes of one region; tap to use it as the exit.
class _RegionSheet extends ConsumerWidget {
  const _RegionSheet({required this.regionId});
  final String regionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    final m = Mimo.of(context);
    final g = s.primaryGroup;
    final regions = groupByRegion(
      g == null ? const [] : s.leavesOf(g.name),
      (n) => nodeRegion(s, n),
    );
    final r = regions.where((x) => x.id == regionId).firstOrNull;
    if (r == null) return const SizedBox(height: 120);
    final chain = g == null ? const <String>[] : s.chainOf(g.name);
    final leaf = chain.isEmpty ? null : chain.last;
    final h = MediaQuery.sizeOf(context).height;
    return ConstrainedBox(
      // Leave most of the globe visible so its turn to the region shows.
      constraints: BoxConstraints(maxHeight: h * 0.42),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
            child: Row(
              children: [
                _CodeBadge(r.region?.code ?? '?', size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        r.name,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        tr('{0} 个节点', [r.nodes.length]),
                        style: TextStyle(color: m.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: () => s.testMany(r.nodes),
                  icon: const Icon(Icons.bolt_rounded, size: 18),
                  label: Text(tr('测速')),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
              itemCount: r.nodes.length,
              itemBuilder: (context, i) {
                final n = r.nodes[i];
                final sel = n == leaf;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Panel(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    gradient: sel ? m.accentSoft : null,
                    onTap: () async {
                      await s.selectLeaf(n);
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: Row(
                      children: [
                        Icon(
                          sel
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                          size: 20,
                          color: sel
                              ? Theme.of(context).colorScheme.primary
                              : m.muted,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                n,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: sel
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              if (s.nodeByName[n] case final node?)
                                Row(
                                  children: [
                                    Text(
                                      node.type,
                                      style: TextStyle(
                                        color: m.muted,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    NodeTags(node),
                                  ],
                                ),
                            ],
                          ),
                        ),
                        DelayPill(
                          s.delays[n],
                          testing: s.testing.contains(n),
                          onTap: () => s.testOne(n),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Rule / global / direct, as glass pills (docs/M3.2.md R3).
class _EarthMode extends StatelessWidget {
  const _EarthMode({required this.s, this.dense = false});
  final AppState s;
  final bool dense;
  @override
  Widget build(BuildContext context) {
    final cur = s.settings.runMode;
    return SlidingSegments<String>(
      onDark: true,
      height: dense ? 36 : 40,
      radius: dense ? 12 : 14,
      segments: [
          Segment('rule', tr('规则'), icon: Icons.alt_route_rounded),
          Segment('global', tr('全局'), icon: Icons.public_rounded),
          Segment('direct', tr('直连'), icon: Icons.east_rounded),
        ],
      selected: cur,
      onChanged: s.busy ? null : (id) => id == cur ? null : s.setRunMode(id),
    );
  }
}

/// Phone: four glass chips under the status line.
class _StatsStrip extends StatelessWidget {
  const _StatsStrip({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final st = s.stats;
    Widget chip(IconData icon, Color c, String v, String label) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 12, color: c),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: Colors.white.withValues(alpha: 0.55),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              v,
              maxLines: 1,
              overflow: TextOverflow.fade,
              softWrap: false,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
    return Row(
      children: [
        chip(
          Icons.arrow_upward_rounded,
          Mimo.cyan,
          fmtRate(s.traffic.up),
          tr('上传'),
        ),
        const SizedBox(width: 8),
        chip(
          Icons.arrow_downward_rounded,
          Mimo.violet,
          fmtRate(s.traffic.down),
          tr('下载'),
        ),
        const SizedBox(width: 8),
        chip(
          Icons.data_usage_rounded,
          Mimo.indigo,
          fmtBytes(st.upTotal + st.downTotal),
          tr('本次流量'),
        ),
        const SizedBox(width: 8),
        chip(
          Icons.swap_vert_rounded,
          Mimo.of(context).good,
          '${st.connections}',
          tr('连接'),
        ),
      ],
    );
  }
}

/// Desktop: rate chart and session totals.
class _StatsCard extends StatelessWidget {
  const _StatsCard({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final st = s.stats;
    Widget metric(String label, String v, Color c) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: c,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(color: m.muted, fontSize: 11.5)),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            v,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              metric(tr('上传'), fmtRate(s.traffic.up), Mimo.cyan),
              metric(tr('下载'), fmtRate(s.traffic.down), Mimo.violet),
            ],
          ),
          const SizedBox(height: 10),
          RateChart(s.trafficHistory, height: 64, showGrid: false),
          const SizedBox(height: 10),
          Row(
            children: [
              metric(tr('本次上传'), fmtBytes(st.upTotal), Mimo.cyan),
              metric(tr('本次下载'), fmtBytes(st.downTotal), Mimo.violet),
              metric(tr('连接'), '${st.connections}', m.good),
            ],
          ),
        ],
      ),
    );
  }
}

enum _Density { full, compact, mini }

/// A sliver of a window: just the switch, the current node and the speed,
/// centred over space. Grow the window and the globe comes back.
class _MiniHome extends StatelessWidget {
  const _MiniHome({required this.s, required this.leaf, required this.region, required this.onNode});
  final AppState s;
  final String? leaf;
  final Region? region;
  final VoidCallback? onNode;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final pad = MediaQuery.paddingOf(context);
    return LayoutBuilder(
      builder: (context, c) {
        final orb = math.min(c.maxWidth * 0.5, c.maxHeight * 0.32).clamp(56.0, 120.0);
        Widget rate(IconData i, Color col, int v) => Flexible(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(i, size: 13, color: col),
              const SizedBox(width: 3),
              Flexible(
                child: Text(
                  fmtRate(v),
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                  softWrap: false,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        );
        return Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(12, pad.top + 12, 12, 12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      StatusDot(on: s.running),
                      const SizedBox(width: 6),
                      Text(
                        s.running ? tr('已连接') : tr('未连接'),
                        style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Center(child: _Orb(s: s, size: orb)),
                  const SizedBox(height: 12),
                  // The node: tap to pick another in its region.
                  Material(
                    color: Colors.white.withValues(alpha: 0.07),
                    shape: StadiumBorder(side: BorderSide(color: Colors.white.withValues(alpha: 0.12))),
                    child: InkWell(
                      customBorder: const StadiumBorder(),
                      onTap: onNode,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(5, 5, 10, 5),
                        child: Row(
                          children: [
                            _CodeBadge(region?.code ?? '··', size: 26),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                leaf ?? (s.running ? '-' : tr('连接后显示')),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (onNode != null) Icon(Icons.unfold_more_rounded, size: 16, color: m.muted),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  // Speed, one strip.
                  Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        rate(Icons.arrow_upward_rounded, Mimo.cyan, s.traffic.up),
                        const SizedBox(width: 8),
                        rate(Icons.arrow_downward_rounded, Mimo.violet, s.traffic.down),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
