// The 0.5-compatible window_manager API, as in app/desktop_shell.dart.
// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:ffi' show DynamicLibrary, DynamicLibraryExtension, Int16, Int32;
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/legacy.dart';

import '../app/app_state.dart';
import '../app/providers.dart';
import '../core_bridge/core_controller.dart';
import '../core_bridge/tun_service.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'segments.dart';
import 'takeover.dart';
import 'theme.dart';
import 'widgets.dart';

/// Compact mode (SPEC #46): a window small in both directions (or smaller
/// than the card) becomes the card, gliding to the card size once the resize
/// stops; pulled a little larger, it springs back to the pages size.
/// The window that fits the card, until the card has been measured.
const _cardWindowGuess = Size(384, 300);

/// The compact panel takes over once the window is dragged below the card's
/// own size, and lets go once it is a little larger than the card again.
const _leaveSlack = 32.0;

/// How far below the card the window may be dragged (to trigger compact;
/// it then glides back to the card's size).
const _belowCard = 48.0;

Size get _cardWindow => compactWindowSize.value ?? _cardWindowGuess;

/// The window's minimum size: a little under the card, so dragging past the
/// card is possible and switches to compact.
Size get compactMinSize => Size(_cardWindow.width - _belowCard, _cardWindow.height - _belowCard);

/// The pages need room in at least one direction: a window narrower than
/// this AND shorter than this squeezes the globe and the panels (a narrow
/// but tall window, or a wide but short one, still works).
const _zone = Size(680, 640);

/// The window is too small for the pages: compact.
bool _tooSmall(Size s) =>
    (s.width < _zone.width && s.height < _zone.height) ||
    s.width < _cardWindow.width - 1 ||
    s.height < _cardWindow.height - 1;

/// Where the window goes back to when it leaves compact mode, if it was
/// never larger.
const _defaultNormal = Size(1040, 720);

/// The card's width in the compact window.
const _cardWidth = 360.0;

/// Measured size of the window that fits the compact card exactly.
final compactWindowSize = ValueNotifier<Size?>(null);

/// Incrementing this asks [CompactSwitch] to leave compact mode and expand
/// back to the full pages size (e.g. when a deep link opens the import page).
final expandCompactRequest = ValueNotifier<int>(0);

bool get _desktop => Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// Left mouse button held: the user is still dragging the window edge.
final bool Function() _mouseDown = () {
  if (!Platform.isWindows) return () => false;
  try {
    final f = DynamicLibrary.open('user32.dll').lookupFunction<Int16 Function(Int32), int Function(int)>('GetAsyncKeyState');
    return () => f(0x01) & 0x8000 != 0;
  } catch (_) {
    return () => false;
  }
}();

/// Swaps the whole app for the compact panel when the window is small, on
/// any page, cross-fading between them. The pages stay alive (offstage,
/// paused) underneath, so growing the window brings back exactly what was
/// open.
class CompactSwitch extends StatefulWidget {
  const CompactSwitch({super.key, required this.child, this.compact = _home, this.snapWindow = true});
  final Widget child;

  /// The compact panel (tests put a stand-in here).
  final WidgetBuilder compact;
  static Widget _home(BuildContext _) => const CompactHome();

  /// Resize the real window to the card (off in tests).
  final bool snapWindow;
  @override
  State<CompactSwitch> createState() => _CompactSwitchState();
}

class _CompactSwitchState extends State<CompactSwitch> with SingleTickerProviderStateMixin, WindowListener {
  bool _compact = false;
  late final _ctl = AnimationController(vsync: this, duration: const Duration(milliseconds: 320));
  Timer? _settle;
  bool _snapping = false;

  bool get _window => _desktop && widget.snapWindow;

  @override
  void initState() {
    super.initState();
    expandCompactRequest.addListener(_expandFromCompact);
    if (_window) {
      windowManager.addListener(this);
      compactWindowSize.addListener(_minSize);
    }
  }

  @override
  void dispose() {
    expandCompactRequest.removeListener(_expandFromCompact);
    if (_window) {
      windowManager.removeListener(this);
      compactWindowSize.removeListener(_minSize);
    }
    _settle?.cancel();
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _expandFromCompact() async {
    if (!_compact || !mounted) return;
    _atCard = false;
    _leave();
    if (!_window) return;
    final back = _lastNormal;
    final target = back == null || _tooSmall(back) ? _defaultNormal : back;
    _snapping = true;
    try {
      await windowManager.setSize(target);
    } finally {
      _snapping = false;
    }
  }

  void _minSize() => windowManager.setMinimumSize(compactMinSize);

  @override
  void onWindowResize() {
    if (_snapping) return;
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 350), _snapWhenReleased);
  }

  /// The window size the pages last settled at (where leaving compact
  /// returns to): taken when a resize ends, not mid-drag.
  Size? _lastNormal;

  /// The compact window has glided to the card's size (only then does
  /// pulling it larger bring the pages back).
  bool _atCard = false;

  @override
  void onWindowMaximize() {
    if (_compact) _leave();
  }

  void _leave() {
    if (!_compact || !mounted) return;
    setState(() => _compact = false);
    _ctl.reverse();
  }

  /// After the resize stopped and the mouse is up. In compact mode: pulled
  /// a little larger than the card, the window springs back to the pages'
  /// size; otherwise it glides back to the card's size.
  Future<void> _snapWhenReleased() async {
    if (!mounted) return;
    if (_mouseDown()) {
      _settle = Timer(const Duration(milliseconds: 120), _snapWhenReleased);
      return;
    }
    if (!_compact) {
      final s = await windowManager.getSize();
      if (!_tooSmall(s) && !await windowManager.isMaximized()) _lastNormal = s;
      return;
    }
    final card = compactWindowSize.value;
    if (card == null || await windowManager.isMaximized() || !mounted) return;
    final from = await windowManager.getSize();
    if (!mounted) return;
    // Just shrunk into compact: settle on the card first. Pulled larger
    // than the card afterwards: back to the pages' size.
    final grown = _atCard && (from.width > card.width + _leaveSlack || from.height > card.height + _leaveSlack);
    Size target;
    if (grown) {
      _atCard = false;
      _leave();
      if (!_tooSmall(from)) return; // already big enough for the pages
      final back = _lastNormal;
      target = back == null || _tooSmall(back) ? _defaultNormal : back;
    } else {
      target = card;
      _atCard = true;
    }
    if ((from.width - target.width).abs() < 2 && (from.height - target.height).abs() < 2) return;
    _snapping = true;
    try {
      const steps = 12;
      for (var i = 1; i <= steps; i++) {
        final t = Curves.easeOutCubic.transform(i / steps);
        await windowManager.setSize(Size.lerp(from, target, t)!);
        await Future<void>.delayed(const Duration(milliseconds: 16));
        if (!mounted || _compact == grown) break;
      }
    } finally {
      _snapping = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_desktop) return widget.child;
    final sz = MediaQuery.sizeOf(context);
    if (!sz.isEmpty && !_snapping) {
      // Into compact as soon as the window is too small for the pages. Out
      // of it (real window): when the resize ends, in _snapWhenReleased.
      final next = _compact ? (_window ? true : _tooSmall(sz)) : _tooSmall(sz);
      if (next != _compact) {
        _compact = next;
        if (next) _atCard = false;
        next ? _ctl.forward() : _ctl.reverse();
        if (next && _window) {
          _settle?.cancel();
          _settle = Timer(const Duration(milliseconds: 350), _snapWhenReleased);
        }
      }
    }
    return AnimatedBuilder(
      animation: _ctl,
      builder: (context, _) {
        final t = Curves.easeInOutCubic.transform(_ctl.value);
        final pagesGone = _ctl.value >= 1;
        return Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: pagesGone,
              child: TickerMode(
                enabled: !pagesGone,
                child: IgnorePointer(
                  ignoring: _compact,
                  child: Opacity(
                    opacity: 1 - t,
                    child: Transform.scale(scale: 1 - 0.05 * t, child: widget.child),
                  ),
                ),
              ),
            ),
            if (_ctl.value > 0)
              IgnorePointer(
                ignoring: !_compact,
                child: Opacity(
                  opacity: t,
                  child: Transform.scale(
                    scale: 0.92 + 0.08 * t,
                    // Its own navigator: the node list and the program panel
                    // open over the compact panel, not over the hidden pages.
                    // No hero controller of its own: MaterialApp's belongs
                    // to the main navigator, and sharing it breaks every
                    // push there once this navigator has been disposed
                    // (0.6.8: settings pages would not open after the window
                    // had been small once).
                    child: HeroControllerScope.none(
                      child: Navigator(
                        key: const ValueKey('compact-nav'),
                        onGenerateRoute: (_) => PageRouteBuilder<void>(
                          pageBuilder: (context, _, _) => widget.compact(context),
                          transitionDuration: Duration.zero,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

final _cardKey = GlobalKey();

/// The compact app: one card with the switch, the node, the rule mode, the
/// takeover (desktop) and the speed.
class CompactHome extends ConsumerWidget {
  const CompactHome({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    final m = Mimo.of(context);
    final pad = MediaQuery.paddingOf(context);
    final g = s.primaryGroup;
    final chain = g == null ? const <String>[] : s.chainOf(g.name);
    final leaf = chain.isEmpty ? null : chain.last;
    final busy = s.busy || s.status.state == CoreState.starting || s.status.state == CoreState.stopping;
    final cur = s.settings.runMode;
    // The window that fits the card exactly (the snap target and the
    // window's minimum size).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final h = _cardKey.currentContext?.size?.height;
      if (h == null) return;
      final w = Size(_cardWidth + 24, (pad.top + 6 + h + 12).ceilToDouble());
      final old = compactWindowSize.value;
      if (old == null || (old.height - w.height).abs() > 1 || (old.width - w.width).abs() > 1) compactWindowSize.value = w;
    });
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, pad.top + 6, 12, 12),
        child: Center(
          child: SizedBox(
            width: _cardWidth,
            child: SingleChildScrollView(
              child: Container(
                key: _cardKey,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: BoxDecoration(
                  color: m.panel,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: m.border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        PowerOrb(
                          on: s.running,
                          busy: busy,
                          onTap: busy ? null : (s.running ? s.disconnect : s.connect),
                          size: 64,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(children: [
                                StatusDot(on: s.running),
                                const SizedBox(width: 6),
                                Text(
                                  s.running ? tr('已连接') : tr('未连接'),
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                                ),
                              ]),
                              const SizedBox(height: 6),
                              _NodeButton(s: s, leaf: leaf),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SlidingSegments<String>(
                      height: 34,
                      radius: 12,
                      fontSize: 12.5,
                      segments: [
                        Segment('rule', tr('规则'), icon: Icons.alt_route_rounded),
                        Segment('global', tr('全局'), icon: Icons.public_rounded),
                        Segment('direct', tr('直连'), icon: Icons.east_rounded),
                      ],
                      selected: cur,
                      onChanged: s.busy ? null : (id) => id == cur ? null : s.setRunMode(id),
                    ),
                    if (TunService.supported) ...[
                      const SizedBox(height: 8),
                      TakeoverModes(s: s, dense: true),
                    ],
                    const SizedBox(height: 10),
                    _SpeedStrip(s: s),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NodeButton extends StatelessWidget {
  const _NodeButton({required this.s, required this.leaf});
  final AppState s;
  final String? leaf;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final g = s.primaryGroup;
    return Material(
      color: m.panelHigh,
      shape: StadiumBorder(side: BorderSide(color: m.border)),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: g == null ? null : () => _pickNode(context, s),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
          child: Row(children: [
            Expanded(
              child: Text(
                leaf ?? (s.running ? '-' : tr('连接后显示')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            if (leaf != null) ...[
              const SizedBox(width: 6),
              DelayPill(s.delays[leaf], testing: s.testing.contains(leaf), onTap: () => s.testOne(leaf!)),
            ],
            Icon(Icons.unfold_more_rounded, size: 16, color: m.muted),
          ]),
        ),
      ),
    );
  }
}

/// The exit group's nodes; tap one to use it.
Future<void> _pickNode(BuildContext context, AppState s) => showDialog<void>(
      context: context,
      builder: (context) => Consumer(builder: (context, ref, _) {
        final s = ref.watch(appStateProvider);
        final g = s.primaryGroup;
        if (g == null) return const SizedBox.shrink();
        final leaves = s.leavesOf(g.name);
        final chain = s.chainOf(g.name);
        final cur = chain.isEmpty ? null : chain.last;
        final m = Mimo.of(context);
        return Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420, maxHeight: 520),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 8, 4),
                child: Row(children: [
                  Expanded(
                    child: Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium),
                  ),
                  TextButton.icon(
                    onPressed: () => s.testMany(leaves),
                    icon: const Icon(Icons.bolt_rounded, size: 16),
                    label: Text(tr('测速')),
                  ),
                ]),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                  itemCount: leaves.length,
                  itemBuilder: (context, i) {
                    final n = leaves[i];
                    final sel = n == cur;
                    return ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      selected: sel,
                      leading: Icon(sel ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, size: 18, color: sel ? null : m.muted),
                      title: Text(n, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: DelayPill(s.delays[n], testing: s.testing.contains(n), onTap: () => s.testOne(n)),
                      onTap: () async {
                        await s.selectLeaf(n);
                        if (context.mounted) Navigator.pop(context);
                      },
                    );
                  },
                ),
              ),
            ]),
          ),
        );
      }),
    );

class _SpeedStrip extends StatelessWidget {
  const _SpeedStrip({required this.s});
  final AppState s;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    Widget rate(IconData i, Color c, String v) => Expanded(
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(i, size: 14, color: c),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                v,
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()]),
              ),
            ),
          ]),
        );
    return Container(
      height: 32,
      decoration: BoxDecoration(
        color: m.panelHigh,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: m.border),
      ),
      child: Row(children: [
        rate(Icons.arrow_upward_rounded, Mimo.cyan, fmtRate(s.traffic.up)),
        rate(Icons.arrow_downward_rounded, Mimo.violet, fmtRate(s.traffic.down)),
        rate(Icons.swap_vert_rounded, m.good, '${s.stats.connections}'),
      ]),
    );
  }
}
