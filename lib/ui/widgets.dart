import 'package:flutter/foundation.dart';

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/host_resolver.dart';
import '../core_bridge/mihomo_api.dart';
import '../data/db.dart';
import '../data/profile_repo.dart' show xrayOf, runsOnXray;
import '../domain/xray.dart';
import '../domain/ip_family.dart';
import '../domain/merge_patch.dart';
import '../l10n/l10n.dart';
import 'glass_style.dart';
import 'jelly_motion.dart';
import 'prism_bridge.dart';
import 'theme.dart';

/// Rounded surface with a hairline border: the building block of every page.
class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.gradient,
    this.color,
    this.radius = kRadius,
    this.margin,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final VoidCallback? onTap;
  final Gradient? gradient;
  final Color? color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final r = BorderRadius.circular(radius);
    return Container(
      margin: margin,
      // Content flush to the edges (lists) follows the rounded corners, so a
      // highlighted first or last row is not drawn as a square.
      clipBehavior: padding == EdgeInsets.zero ? Clip.antiAlias : Clip.none,
      decoration: BoxDecoration(
        color: gradient == null ? (color ?? m.panel) : null,
        gradient: gradient,
        borderRadius: r,
        border: gradient == null ? Border.all(color: m.border) : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: prism.PressRegion(
          onTap: onTap,
          shape: RoundedRectangleBorder(borderRadius: r),
          overlay: onTap == null ? null : prism.PressRegion.pressOverlay,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

/// Icon inside a tinted rounded square (Stash / Loon list style).
class IconBadge extends StatelessWidget {
  const IconBadge(
    this.icon, {
    super.key,
    this.color,
    this.size = 36,
    this.filled = false,
  });
  final IconData icon;
  final Color? color;
  final double size;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: filled ? null : c.withValues(alpha: 0.14),
        gradient: filled ? Mimo.of(context).accent : null,
        borderRadius: BorderRadius.circular(size * 0.32),
      ),
      child: Icon(icon, size: size * 0.55, color: filled ? Colors.white : c),
    );
  }
}

/// Brand mark: the app icon (assets/icon/icon_1024.png, docs/M3.3.md R9).
class LogoMark extends StatelessWidget {
  const LogoMark({super.key, this.size = 36});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(size * 0.225),
      boxShadow: [
        BoxShadow(
          color: Mimo.violet.withValues(alpha: 0.35),
          blurRadius: size * 0.4,
          offset: Offset(0, size * 0.1),
        ),
      ],
    ),
    child: Image.asset(
      'assets/icon/icon_1024.png',
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
    ),
  );
}

/// Brand wordmark with gradient fill.
class GradientText extends StatelessWidget {
  const GradientText(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;
  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.srcIn,
    shaderCallback: (r) => Mimo.of(context).accent.createShader(r),
    child: Text(text, style: style),
  );
}

class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.on, this.size = 8});
  final bool on;
  final double size;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final c = on ? m.good : m.muted;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c,
        shape: BoxShape.circle,
        boxShadow: on
            ? [BoxShadow(color: c.withValues(alpha: 0.6), blurRadius: size)]
            : null,
      ),
    );
  }
}

/// Delay as a coloured pill (F-PRX-2): -1 = timeout, null = not tested.
class DelayPill extends StatelessWidget {
  const DelayPill(this.ms, {super.key, this.testing = false, this.onTap});
  final int? ms;
  final bool testing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final c = m.delay(ms);
    final Widget label = testing
        ? prism.ActivityIndicator(size: 10, color: m.muted)
        : ms == null
        ? Icon(Icons.bolt, size: 13, color: m.muted)
        : Text(
            ms! < 0 ? tr('超时') : '$ms',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: c,
              height: 1.1,
            ),
          );
    return prism.PressRegion(
      onTap: onTap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      overlay: onTap == null ? null : prism.PressRegion.pressOverlay,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(8),
        ),
        child: label,
      ),
    );
  }
}

/// The connect button: one quiet circle. Off is an outlined disc; on is a
/// solid accent disc. A thin arc turns only while the core is starting or
/// stopping, so an idle page does not repaint every frame.
class PowerOrb extends StatefulWidget {
  const PowerOrb({
    super.key,
    required this.on,
    required this.busy,
    required this.onTap,
    this.size = 120,
    this.glass = false,
  });
  final bool on, busy;
  final VoidCallback? onTap;
  final double size;

  /// Over a glass surface: the off disc is a lit pane instead of a solid
  /// one, so the button reads as part of the pane rather than a hole in it.
  final bool glass;
  @override
  State<PowerOrb> createState() => _PowerOrbState();
}

class _PowerOrbState extends State<PowerOrb>
    with SingleTickerProviderStateMixin {
  bool _down = false;
  bool _reduceMotion = false;

  bool get _enabled => !widget.busy && widget.onTap != null;

  void _setPressed(bool pressed) {
    final down = pressed && _enabled;
    if (_down != down) setState(() => _down = down);
  }

  void _activate() {
    if (_enabled) widget.onTap?.call();
  }

  /// Drives one frost run; the run's tween and curve are set per direction.
  late final AnimationController _frost = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );

  /// The frost amount last put on screen (0 clear lens … 1 frosted). A new
  /// run starts from it, so a reversal mid-flight carries on from what the
  /// eye already sees instead of re-reading the controller on the other
  /// curve, which would jump.
  late double _shown = widget.on ? 1 : 0;
  late Tween<double> _tween = Tween<double>(begin: _shown, end: _shown);
  Curve _curve = Curves.linear;

  /// The frost amount of the current run.
  double get _t => _tween.transform(_curve.transform(_frost.value));

  @override
  void initState() {
    super.initState();
    _frost.addListener(() => _shown = _t);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion == reduceMotion) return;
    _reduceMotion = reduceMotion;
    if (_reduceMotion) {
      _frost.stop();
      _shown = widget.on ? 1 : 0;
      _tween = Tween<double>(begin: _shown, end: _shown);
    }
  }

  @override
  void didUpdateWidget(covariant PowerOrb old) {
    super.didUpdateWidget(old);
    if (!_enabled) _down = false;
    if (widget.on == old.on) return;
    final on = widget.on;
    final target = on ? 1.0 : 0.0;
    _tween = Tween<double>(begin: _shown, end: target);
    if (_reduceMotion) {
      _frost.stop();
      _shown = target;
      _tween = Tween<double>(begin: target, end: target);
      return;
    }
    // Frosting in is quick and eased out: the press should answer at once.
    // Clearing keeps a flat, even rate for longer: an eased-out curve spends
    // most of the visible change in its middle and reads as a snap.
    _curve = on ? Curves.easeOutCubic : Curves.linear;
    _frost.duration = Duration(milliseconds: on ? 380 : 800);
    _frost.forward(from: 0);
  }

  @override
  void dispose() {
    _frost.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final s = widget.size;
    final accent = Theme.of(context).colorScheme.primary;
    final enabled = _enabled;
    final core = Semantics(
      button: true,
      enabled: enabled,
      toggled: widget.on,
      label: widget.on ? tr('断开') : tr('连接'),
      value: widget.busy ? tr('正在处理…') : (widget.on ? tr('已连接') : tr('未连接')),
      onTap: enabled ? _activate : null,
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: prism.PressRegion(
          key: ValueKey(enabled),
          onTap: enabled ? _activate : null,
          onPressedChanged: _setPressed,
          excludeFromSemantics: true,
          shape: const CircleBorder(),
          overlay: enabled ? prism.PressRegion.pressOverlay : null,
          child: Center(
            child: widget.busy
                ? TickerMode(
                    enabled: !_reduceMotion,
                    child: prism.ActivityIndicator(
                      size: s * 0.23,
                      color: widget.glass || widget.on ? Colors.white : m.muted,
                    ),
                  )
                : Icon(
                    Icons.power_settings_new_rounded,
                    size: s * 0.3,
                    color: widget.on
                        ? Colors.white
                        : (widget.glass
                              ? Colors.white.withValues(alpha: 0.85)
                              : m.muted),
                  ),
          ),
        ),
      ),
    );
    final Widget disc;
    if (widget.glass) {
      // Match the profile glass at rest. Starting frosts the disc and the
      // accent glow swells with the frosting.
      final d = s * 0.7;
      // The blur thins faster than the tint, so the glass sharpens early and
      // the last of the colour leaves gently.
      disc = AnimatedBuilder(
        animation: _frost,
        builder: (context, _) {
          final t = _t;
          return Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: t <= 0.001
                  ? const []
                  : [
                      BoxShadow(
                        color: accent.withValues(
                          alpha: (_down ? 0.55 : 0.4) * t,
                        ),
                        blurRadius: (_down ? 36 : 28) * t,
                        spreadRadius: (_down ? 6 : 2) * t,
                      ),
                    ],
            ),
            child: SizedBox.square(
              dimension: d,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned.fill(
                    child: prism.LiquidGlass(
                      style: glassControl(prismSchemeOf(context)),
                      borderRadius: BorderRadius.circular(d),
                      pressed: _down,
                    ),
                  ),
                  if (t > 0.001)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ClipOval(
                          child: BackdropFilter(
                            filter: ImageFilter.blur(
                              sigmaX: 18 * t * t,
                              sigmaY: 18 * t * t,
                            ),
                            child: ColoredBox(
                              key: const ValueKey('orb-frost'),
                              color: accent.withValues(alpha: 0.42 * t),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned.fill(child: core),
                ],
              ),
            ),
          );
        },
      );
    } else {
      disc = AnimatedContainer(
        curve: Curves.easeOutCubic,
        duration: _reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 350),
        width: s * 0.7,
        height: s * 0.7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: widget.on ? accent : m.panelHigh,
          border: widget.on ? null : Border.all(color: m.border, width: 1.5),
          boxShadow: widget.on
              ? [
                  BoxShadow(
                    color: accent.withValues(alpha: _down ? 0.55 : 0.35),
                    blurRadius: _down ? 34 : 24,
                    spreadRadius: _down ? 4 : 1,
                  ),
                ]
              : null,
        ),
        child: core,
      );
    }
    return SizedBox.square(
      dimension: s,
      child: Center(
        child: JellyMotion(
          enabled: enabled,
          maxOffset: 4,
          maxStretch: 0.025,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: enabled ? (_) => _setPressed(true) : null,
            onPointerUp: enabled ? (_) => _setPressed(false) : null,
            onPointerCancel: enabled ? (_) => _setPressed(false) : null,
            child: AnimatedScale(
              scale: _down && !_reduceMotion ? 0.985 : 1,
              duration: _reduceMotion
                  ? Duration.zero
                  : Duration(milliseconds: _down ? 90 : 180),
              curve: _down ? Curves.easeOutCubic : Curves.easeOutBack,
              child: disc,
            ),
          ),
        ),
      ),
    );
  }
}

/// Smooth upload / download area chart (F-MON-1).
class RateChart extends StatelessWidget {
  const RateChart(
    this.samples, {
    super.key,
    this.height = 120,
    this.showGrid = true,
    this.onAccent = false,
  });
  final List<Traffic> samples;
  final double height;
  final bool showGrid;

  /// Drawn on the accent gradient: white lines.
  final bool onAccent;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _RatePainter(List.of(samples), m, showGrid, onAccent),
      ),
    );
  }
}

class _RatePainter extends CustomPainter {
  _RatePainter(this.samples, this.m, this.grid, this.onAccent);
  final List<Traffic> samples;
  final Mimo m;
  final bool grid, onAccent;

  @override
  void paint(Canvas canvas, Size size) {
    if (grid) {
      final gp = Paint()
        ..color = m.border
        ..strokeWidth = 1;
      for (var i = 1; i <= 3; i++) {
        final y = size.height * i / 4;
        for (var x = 0.0; x < size.width; x += 8) {
          canvas.drawLine(Offset(x, y), Offset(x + 3, y), gp);
        }
      }
    }
    if (samples.length < 2) return;
    final peak =
        math.max(
          1024,
          samples.fold<int>(0, (v, t) => math.max(v, math.max(t.up, t.down))),
        ) *
        1.15;
    Path curve(int Function(Traffic) v) {
      final pts = [
        for (var i = 0; i < samples.length; i++)
          Offset(
            size.width * (i + 60 - samples.length) / 59,
            size.height - size.height * v(samples[i]) / peak,
          ),
      ];
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 1; i < pts.length; i++) {
        final a = pts[i - 1], b = pts[i];
        final mx = (a.dx + b.dx) / 2;
        path.cubicTo(mx, a.dy, mx, b.dy, b.dx, b.dy);
      }
      return path;
    }

    void draw(int Function(Traffic) v, Color c) {
      final line = curve(v);
      final first = size.width * (60 - samples.length) / 59;
      final area = Path.from(line)
        ..lineTo(size.width, size.height)
        ..lineTo(first, size.height)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [c.withValues(alpha: 0.35), c.withValues(alpha: 0)],
          ).createShader(Offset.zero & size),
      );
      canvas.drawPath(
        line,
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round,
      );
    }

    draw((t) => t.down, onAccent ? Colors.white : Mimo.violet);
    draw((t) => t.up, onAccent ? const Color(0xFFA5F3FC) : Mimo.cyan);
  }

  @override
  bool shouldRepaint(covariant _RatePainter old) => true;
}

/// iOS-style inset group (Stash): a title above one rounded panel whose
/// children are separated by hairlines.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.title,
    required this.children,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 16),
  });
  final String? title;
  final List<Widget> children;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) items.add(Divider(height: 1, indent: 56, color: m.border));
      items.add(children[i]);
    }
    // An iOS grouped list: a small header over one rounded card.
    return PrismBridge(
      child: Padding(
        padding: margin,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null) prism.ListHeader(title: title!),
            prism.Card(
              padding: EdgeInsets.zero,
              child: Column(children: items),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shared title inset for root pages. The 900px breakpoint matches HomeShell's
/// wide layout, so a title keeps the same margins as the navigation around it.
EdgeInsets pageHeaderPadding(BuildContext context) {
  final wide = MediaQuery.sizeOf(context).width >= 900;
  return EdgeInsets.fromLTRB(wide ? 28 : 20, wide ? 22 : 12, 16, 8);
}

/// Large page title with optional subtitle and actions (mobile pages and
/// the desktop content header).
class PageHeader extends StatelessWidget {
  const PageHeader(
    this.title, {
    super.key,
    this.subtitle,
    this.actions = const [],
    this.padding,
  });
  final String title;
  final String? subtitle;
  final List<Widget> actions;

  /// Overrides [pageHeaderPadding]; leave null so every tab keeps one geometry.
  final EdgeInsetsGeometry? padding;

  /// One row height for every page, with or without trailing actions: the
  /// 44dp import button no longer pushes the title off its baseline.
  static const rowHeight = 44.0;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    // The title is the first thing on every page, so it is also the first
    // piece of prism typography: iOS's page title. Only the text sits under
    // the bridge: prism's theme also sets an icon theme, and the actions are
    // still Material icons that answer to the page's own.
    return Padding(
      padding: padding ?? pageHeaderPadding(context),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: rowHeight),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: PrismBridge(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: prism.AppTextStyle.pageTitle.of(context),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TextStyle(color: m.muted, fontSize: 13),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// Small key / value metric used on dashboards.
class Metric extends StatelessWidget {
  const Metric({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.color,
  });
  final IconData icon;
  final String label, value;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color ?? m.muted),
        const SizedBox(width: 5),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 15,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            Text(label, style: TextStyle(color: m.muted, fontSize: 11)),
          ],
        ),
      ],
    );
  }
}

/// The node's mihomo map with the user's edits applied, or the summary of
/// its Xray outbound for an Xray-only node (SPEC §3.10).
Map<String, Object?>? nodeSpecOf(Node n) {
  try {
    if (n.mihomoSpec == null) {
      final x = xrayOf(n);
      return x == null ? null : xraySummary(x, name: n.upstreamName);
    }
    return mergePatch(
      Map<String, Object?>.from(jsonDecode(n.mihomoSpec!) as Map),
      n.userPatch == null
          ? null
          : Map<String, Object?>.from(jsonDecode(n.userPatch!) as Map),
    );
  } on Object {
    return null;
  }
}

/// The node's IP family with the user's edits applied (docs/M3.2.md R5).
/// Domain servers lazily resolve via encrypted DoH so real `v4` / `v6` / `v4/v6`
/// badges replace `DNS` without plaintext ISP queries or Fake-IP pollution.
IpFamily? nodeIpFamily(Node n) {
  final spec = nodeSpecOf(n);
  if (spec == null) return null;
  final raw = ipFamilyOf(spec);
  if (raw != IpFamily.domain) return raw;
  final server = spec['server'];
  if (server is! String) return raw;
  final resolved = HostResolver.instance.resolve(server);
  return resolved != null && resolved.family != IpFamily.domain
      ? resolved.family
      : raw;
}

/// The small labels after a node's name: IP family, and the core that runs
/// it (F-PRX-12), so a node that fails is not mistaken for a core problem.
class NodeTags extends StatelessWidget {
  const NodeTags(this.node, {super.key});
  final Node node;
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: HostResolver.instance,
      builder: (context, _) => Wrap(
        spacing: 4,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          IpTag(nodeIpFamily(node)),
          EngineTag(
            xray:
                defaultTargetPlatform != TargetPlatform.android &&
                runsOnXray(node),
          ),
        ],
      ),
    );
  }
}

/// "mihomo" / "Xray": which core runs the node.
class EngineTag extends StatelessWidget {
  const EngineTag({super.key, required this.xray});
  final bool xray;
  @override
  Widget build(BuildContext context) {
    final c = xray ? Mimo.violet : Mimo.of(context).muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        xray ? 'Xray' : 'mihomo',
        style: TextStyle(
          fontSize: 10,
          height: 1.2,
          fontWeight: FontWeight.w800,
          color: c,
        ),
      ),
    );
  }
}

/// Small "v4" / "v6" / "v4/v6" / "DNS" label.
class IpTag extends StatelessWidget {
  const IpTag(this.family, {super.key});
  final IpFamily? family;
  @override
  Widget build(BuildContext context) {
    final f = family;
    if (f == null) return const SizedBox.shrink();
    final m = Mimo.of(context);
    final c = switch (f) {
      IpFamily.v4 => m.good,
      IpFamily.v6 => Mimo.cyan,
      IpFamily.dual => Mimo.violet,
      IpFamily.domain => m.muted,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: c.withValues(alpha: 0.6), width: 0.8),
      ),
      child: Text(
        ipFamilyLabel(f),
        style: TextStyle(
          fontSize: 10,
          height: 1.2,
          fontWeight: FontWeight.w700,
          color: c,
        ),
      ),
    );
  }
}
