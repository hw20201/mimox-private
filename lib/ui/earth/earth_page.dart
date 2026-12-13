import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../app/app_state.dart';
import '../../app/host_resolver.dart';
import '../../app/providers.dart';
import '../../core_bridge/core_controller.dart';
import '../../domain/geo_region.dart';
import '../../domain/mmdb.dart';
import '../../l10n/l10n.dart';
import '../common.dart';
import '../glass.dart';
import '../glass_style.dart';
import '../jelly_motion.dart';
import '../shell.dart';
import '../prism_bridge.dart';
import '../theme.dart';
import '../takeover.dart';
import '../../core_bridge/tun_service.dart';
import '../widgets.dart';
import 'earth_top_blur.dart';
import 'flip.dart';
import '../profile_picker.dart';
import '../prism_tiles.dart';
import 'globe.dart';
import 'ip_test_button.dart';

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

  bool _geoRequested = false;

  void _requestGeoIpIfNeeded(AppState s, List<String> leaves) {
    if (_geo != null || _geoRequested) return;
    if (!leaves.any((name) {
      if (nodeRegion(s, name) != null) return false;
      final node = s.nodeByName[name];
      if (node == null) return false;
      try {
        final server = nodeSpecOf(node)?['server'];
        return server is String && server.isNotEmpty;
      } catch (_) {
        return false;
      }
    })) {
      return;
    }
    _geoRequested = true;
    // Don't compete with the first globe frame when names already locate nodes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      loadGeoIp().then((_) {
        if (mounted) setState(() {});
      });
    });
  }

  @override
  void initState() {
    super.initState();
    HostResolver.instance.addListener(_onHostResolved);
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
    prism.showSheet<void>(
      context: context,
      builder: (_) => _RegionSheet(regionId: r.id),
    );
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, c) => _build(context, c.biggest));

  Widget _build(BuildContext context, Size page) {
    final s = ref.watch(appStateProvider);
    final g = s.primaryGroup;
    final leaves = g == null ? const <String>[] : s.leavesOf(g.name);
    _requestGeoIpIfNeeded(s, leaves);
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
    const topH = 64.0;
    final stackedD = math.min(
      page.width - 32,
      page.height - topH - _fullPanelH,
    );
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
    if (!wide && _density != _Density.mini) {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => mounted ? _measurePanel() : null,
      );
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
        popupBuilder: (context, id) => _RegionPopup(regionId: id),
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
        data: earthPageTheme,
        child: Builder(
          builder: (context) {
            final bg = Container(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.1),
                  radius: 0.86,
                  colors: [const Color(0xFF0B0E18), spaceShade.bg],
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
                                regions.firstWhere(
                                  (r) =>
                                      selRegion != null &&
                                      r.id == selRegion.code,
                                  orElse: () => regions.first,
                                ),
                              ),
                      ),
                      from: const Offset(0, 16),
                    ),
                  ),
                ],
              );
            }
            final padding = MediaQuery.paddingOf(context);
            final edge = wide ? (short ? 16.0 : 28.0) : 16.0;
            final top = wide ? (short ? 10.0 : 22.0) : 12.0;
            return Row(
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      bg,
                      CustomMultiChildLayout(
                        delegate: _EarthLayout(wide),
                        children: [
                          LayoutId(id: _Layer.globe, child: globe),
                          LayoutId(
                            id: _Layer.blur,
                            child: const EarthTopBlur(),
                          ),
                          LayoutId(
                            id: _Layer.header,
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                wide ? edge : 20,
                                padding.top + top,
                                edge,
                                0,
                              ),
                              child: panel(
                                _TopBar(s: s),
                                from: const Offset(0, -16),
                              ),
                            ),
                          ),
                          if (!wide)
                            LayoutId(
                              id: _Layer.controls,
                              child: panel(
                                KeyedSubtree(
                                  key: _panelKey,
                                  child: roomy
                                      ? Padding(
                                          padding: EdgeInsets.fromLTRB(
                                            16,
                                            0,
                                            16,
                                            16 + padding.bottom,
                                          ),
                                          child: Center(
                                            heightFactor: 1,
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                maxWidth: 580,
                                              ),
                                              child: _BottomPanel(
                                                s: s,
                                                floating: true,
                                                dense: dense,
                                              ),
                                            ),
                                          ),
                                        )
                                      : _BottomPanel(s: s, dense: dense),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (wide)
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
          },
        ),
      ),
    );
  }
}

enum _Layer { globe, blur, header, controls }

/// Measure chrome first but paint it last: a zoomed globe can draw outside
/// its slot. Keeping the globe in one slot also preserves its pose on rotation.
class _EarthLayout extends MultiChildLayoutDelegate {
  _EarthLayout(this.wide);
  final bool wide;

  @override
  void performLayout(Size size) {
    final width = BoxConstraints.tightFor(width: size.width);
    final header = layoutChild(_Layer.header, width);
    layoutChild(
      _Layer.blur,
      BoxConstraints.tightFor(
        width: size.width,
        height: math.min(size.height, header.height + 12),
      ),
    );
    var top = 0.0;
    var height = size.height;
    if (!wide) {
      final controls = layoutChild(_Layer.controls, width);
      final bottom = size.height - controls.height;
      positionChild(_Layer.controls, Offset(0, bottom));
      top = header.height;
      // Retain at least 55% of the globe above the controls on short phones.
      final room = math.max(0.0, bottom - top);
      final min = math.min(size.width - 48, 220.0);
      height = room >= min ? room : math.min(min, room / 0.55);
    }
    layoutChild(
      _Layer.globe,
      BoxConstraints.tightFor(width: size.width, height: height),
    );
    positionChild(_Layer.globe, Offset(0, top));
  }

  @override
  bool shouldRelayout(_EarthLayout oldDelegate) => wide != oldDelegate.wide;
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
  const _TopBar({required this.s});
  final AppState s;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: ProfilePickerButton(label: s.activeLabel, showManageAction: true),
  );
}

/// The power button and its two small glass readouts sit above the mode bar.
class _BottomPanel extends StatelessWidget {
  const _BottomPanel({
    required this.s,
    this.floating = false,
    this.dense = false,
  });
  final AppState s;

  /// Short windows: thinner rows and a smaller orb.
  final bool dense;

  /// A card floating over space (portrait windows, tablets): rounded all
  /// round.
  final bool floating;

  @override
  Widget build(BuildContext context) {
    // No card: the button and the mode bar stand on the page itself. The
    // floating dock covers the bottom of the page, so the content keeps
    // clear of it; a floating layout is already placed above it.
    final bottom = floating ? 0.0 : MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        dense ? 14 : 18,
        dense ? 12 : 16,
        dense ? 14 : 18,
        (dense ? 18 : 26) + bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _PowerCluster(s: s, orbSize: dense ? 112 : 144),
          SizedBox(height: dense ? 12 : 16),
          _EarthMode(s: s, dense: dense),
        ],
      ),
    );
  }
}

class _PowerCluster extends StatelessWidget {
  const _PowerCluster({required this.s, required this.orbSize});
  final AppState s;
  final double orbSize;

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(13) / 13;
    final tileHeight =
        (orbSize < 120 ? 52.0 : 56.0) + 16 * (textScale - 1).clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = math.min(orbSize, constraints.maxWidth * 0.4);
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Expanded(
              child: SizedBox(
                height: tileHeight * 2 + 8,
                child: _GlassReadout(key: const ValueKey('earth-rates'), s: s),
              ),
            ),
            const SizedBox(width: 6),
            _Orb(s: s, size: size, glass: true),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: tileHeight,
                    child: _GlassReadout(
                      key: const ValueKey('earth-totals'),
                      s: s,
                      total: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(height: tileHeight, child: const IpTestButton()),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _GlassReadout extends StatelessWidget {
  const _GlassReadout({super.key, required this.s, this.total = false});
  final AppState s;
  final bool total;

  @override
  Widget build(BuildContext context) {
    final scheme = prismSchemeOf(context);
    return JellyMotion(
      maxOffset: 6,
      hitTestBehavior: HitTestBehavior.opaque,
      child: Stack(
        fit: StackFit.expand,
        children: [
          prism.LiquidGlass(
            style: glassControl(scheme),
            borderRadius: BorderRadius.circular(total ? 16 : 22),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (total)
                  _Metric(
                    icon: Icons.data_usage_rounded,
                    label: tr('流量'),
                    read: () => s.stats.upTotal + s.stats.downTotal,
                    format: fmtBytes,
                  )
                else ...[
                  _Metric(
                    icon: Icons.arrow_upward_rounded,
                    label: tr('上传'),
                    read: () => s.traffic.up,
                    format: fmtRate,
                  ),
                  const SizedBox(height: 8),
                  _Metric(
                    icon: Icons.arrow_downward_rounded,
                    label: tr('下载'),
                    read: () => s.traffic.down,
                    format: fmtRate,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Subscribe to one number, keeping telemetry out of the glass, orb and IP route.
class _Metric extends ConsumerWidget {
  const _Metric({
    required this.icon,
    required this.label,
    required this.read,
    required this.format,
  });
  final IconData icon;
  final String label;
  final int Function() read;
  final String Function(int) format;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = format(ref.watch(trafficStatsProvider.select((_) => read())));
    final ink = prismSchemeOf(context).onSurface;
    return Expanded(
      child: Semantics(
        label: '$label $value',
        excludeSemantics: true,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 12, color: ink.withValues(alpha: .72)),
                    const SizedBox(width: 4),
                    Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: ink.withValues(alpha: .72),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 2),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Orb extends StatelessWidget {
  const _Orb({required this.s, required this.size, this.glass = false});
  final AppState s;
  final double size;
  final bool glass;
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
      glass: glass,
    );
  }
}

class _CurrentNode extends StatelessWidget {
  const _CurrentNode({required this.s, required this.leaf});
  final AppState s;
  final String? leaf;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final r = leaf == null ? null : nodeRegion(s, leaf!);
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

/// Two-letter region code in a quiet tile (flag emoji do not render on
/// Windows, so codes are used everywhere).
class _CodeBadge extends StatelessWidget {
  const _CodeBadge(this.code, {this.size = 44});
  final String code;
  final double size;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: m.panelHigh,
        border: Border.all(color: m.border),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Text(
        code,
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.82),
          fontWeight: FontWeight.w600,
          fontSize: size * 0.3,
          letterSpacing: 0.2,
        ),
      ),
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
                      if (TunService.supported) ...[
                        const SizedBox(height: 10),
                        TakeoverModes(s: s),
                      ],
                    ],
                  )
                : Column(
                    children: [
                      _Orb(s: s, size: 120),
                      const SizedBox(height: 16),
                      _CurrentNode(s: s, leaf: leaf),
                      const SizedBox(height: 16),
                      _EarthMode(s: s),
                      if (TunService.supported) ...[
                        const SizedBox(height: 10),
                        TakeoverModes(s: s),
                      ],
                    ],
                  ),
          ),
          const SizedBox(height: 12),
          const SizedBox(height: 48, child: IpTestButton()),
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
                prism.TextButton.icon(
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

/// The same native platter/resting-glass handoff used by prism's PopupMenu.
/// The route owns the bending pane during both morph directions.
class _RegionPopup extends StatefulWidget {
  const _RegionPopup({required this.regionId});
  final String regionId;

  @override
  State<_RegionPopup> createState() => _RegionPopupState();
}

class _RegionPopupState extends State<_RegionPopup> {
  // Keep the lazy viewport and its scroll offset while its glass hands back
  // to the native morph platter during dismissal.
  final _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final animation = ModalRoute.of(context)!.animation!;
    return PrismBridge(
      // Popup routes sit above the page's Material text defaults.
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!
            .copyWith(color: Theme.of(context).colorScheme.onSurface),
        child: Builder(
          builder: (context) => AnimatedBuilder(
            animation: animation,
            builder: (context, child) {
              if (!animation.isCompleted) return child!;
              return prism.LiquidGlass(
                style: glassMenu(prismSchemeOf(context)),
                borderRadius: BorderRadius.circular(prism.AppCorner.xl),
                child: child,
              );
            },
            child: KeyedSubtree(
              key: _contentKey,
              child: SizedBox(
                width: 380,
                child: _RegionSheet(regionId: widget.regionId, popup: true),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Nodes of one region; tap to use it as the exit.
class _RegionSheet extends ConsumerWidget {
  const _RegionSheet({required this.regionId, this.popup = false});
  final String regionId;
  final bool popup;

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
    final media = MediaQuery.of(context);
    final h =
        media.size.height - media.padding.vertical - media.viewInsets.bottom;
    return PrismBridge(
      child: LayoutBuilder(
        builder: (context, constraints) => SizedBox(
          height: math.min(constraints.maxHeight, h * (popup ? 0.60 : 0.42)),
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          _CodeBadge(r.region?.code ?? '?', size: 40),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  r.name,
                                  style: prism.AppTextStyle.title3.of(context),
                                ),
                                Text(
                                  tr('{0} 个节点', [r.nodes.length]),
                                  style: prism.AppTextStyle.footnote
                                      .of(context)
                                      .copyWith(color: m.muted),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Wrap(
                        alignment: WrapAlignment.end,
                        children: [
                          prism.TextButton.icon(
                            onPressed: s.busy
                                ? null
                                : () => s.testMany(r.nodes),
                            icon: const Icon(Icons.bolt_rounded, size: 18),
                            label: Text(tr('测速')),
                          ),
                          if (popup)
                            prism.TextButton.icon(
                              onPressed: () => Navigator.pop(context),
                              icon: const Icon(Icons.close_rounded, size: 18),
                              label: Text(
                                MaterialLocalizations.of(context)
                                    .closeButtonLabel,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 20),
                sliver: SliverList.builder(
                  itemCount: r.nodes.length,
                  itemBuilder: (context, i) {
                    final n = r.nodes[i];
                    final sel = n == leaf;
                    final node = s.nodeByName[n];
                    return PrismTile(
                      selected: sel,
                      leading: Icon(
                        sel
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_off_rounded,
                        size: 20,
                        color: sel
                            ? Theme.of(context).colorScheme.primary
                            : m.muted,
                      ),
                      title: Text(
                        n,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: node == null
                          ? null
                          : Wrap(
                              spacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  node.type,
                                  style: TextStyle(
                                    color: m.muted,
                                    fontSize: 11.5,
                                  ),
                                ),
                                NodeTags(node),
                              ],
                            ),
                      trailing: DelayPill(
                        s.delays[n],
                        testing: s.testing.contains(n),
                        onTap: s.busy ? null : () => s.testOne(n),
                      ),
                      onTap: s.busy
                          ? null
                          : () async {
                              if (s.busy) return;
                              await s.selectLeaf(n);
                              if (context.mounted) Navigator.pop(context);
                            },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Rule / global / direct, as a frosted track with a lens that springs to
/// the chosen mode (docs/M3.2.md R3).
class _EarthMode extends StatelessWidget {
  const _EarthMode({required this.s, this.dense = false});
  final AppState s;
  final bool dense;
  @override
  Widget build(BuildContext context) {
    final cur = s.settings.runMode;
    return SizedBox(
      width: dense ? 232 : 260,
      child: GlassSegments<String>(
        height: 44,
        segments: [
          GlassSegment('rule', tr('规则'), icon: Icons.alt_route_rounded),
          GlassSegment('global', tr('全局'), icon: Icons.public_rounded),
          GlassSegment('direct', tr('直连'), icon: Icons.bolt_rounded),
        ],
        selected: cur,
        accent: Theme.of(context).colorScheme.primary,
        onChanged: s.busy ? null : (id) => s.setRunMode(id),
      ),
    );
  }
}

/// Desktop: rate chart and session totals.
class _StatsCard extends ConsumerWidget {
  const _StatsCard({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(trafficStatsProvider);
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
class _MiniHome extends ConsumerWidget {
  const _MiniHome({
    required this.s,
    required this.leaf,
    required this.region,
    required this.onNode,
  });
  final AppState s;
  final String? leaf;
  final Region? region;
  final VoidCallback? onNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(trafficStatsProvider);
    final m = Mimo.of(context);
    final pad = MediaQuery.paddingOf(context);
    return LayoutBuilder(
      builder: (context, c) {
        final orb = math
            .min(c.maxWidth * 0.5, c.maxHeight * 0.32)
            .clamp(56.0, 120.0);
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
            padding: EdgeInsets.fromLTRB(12, pad.top + 12, 12, 12 + pad.bottom),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _TopBar(s: s),
                  const SizedBox(height: 12),
                  Center(
                    child: _Orb(s: s, size: orb),
                  ),
                  const SizedBox(height: 12),
                  // The node: tap to pick another in its region.
                  prism.PressRegion(
                    onTap: onNode,
                    shape: StadiumBorder(
                      side: BorderSide(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    fill: Colors.white.withValues(alpha: 0.07),
                    overlay: onNode == null
                        ? null
                        : prism.PressRegion.pressOverlay,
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
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (onNode != null)
                            Icon(
                              Icons.unfold_more_rounded,
                              size: 16,
                              color: m.muted,
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const SizedBox(height: 48, child: IpTestButton()),
                  const SizedBox(height: 8),
                  // Speed, one strip.
                  Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        rate(
                          Icons.arrow_upward_rounded,
                          Mimo.cyan,
                          s.traffic.up,
                        ),
                        const SizedBox(width: 8),
                        rate(
                          Icons.arrow_downward_rounded,
                          Mimo.violet,
                          s.traffic.down,
                        ),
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
