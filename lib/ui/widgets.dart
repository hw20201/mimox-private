import 'dart:convert';
import 'dart:math' as math;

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
        child: InkWell(
          borderRadius: r,
          onTap: onTap,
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
        ? SizedBox.square(
            dimension: 10,
            child: CircularProgressIndicator(strokeWidth: 1.6, color: m.muted),
          )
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
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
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
  late final _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  @override
  void initState() {
    super.initState();
    if (widget.busy) _spin.repeat();
  }

  @override
  void didUpdateWidget(covariant PowerOrb old) {
    super.didUpdateWidget(old);
    if (widget.busy && !_spin.isAnimating) {
      _spin.repeat();
    } else if (!widget.busy && _spin.isAnimating) {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final s = widget.size;
    final accent = Theme.of(context).colorScheme.primary;
    final disc = AnimatedContainer(
      curve: Curves.easeOutCubic,
      duration: const Duration(milliseconds: 350),
      width: s * 0.7,
      height: s * 0.7,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: widget.on || !widget.glass ? (widget.on ? accent : m.panelHigh) : null,
        gradient: widget.on || !widget.glass
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: 0.16),
                  Colors.white.withValues(alpha: 0.03),
                ],
              ),
        border: widget.on
            ? null
            : Border.all(
                color: widget.glass ? Colors.white.withValues(alpha: 0.22) : m.border,
                width: 1.5,
              ),
      ),
      child: Material(
        type: MaterialType.transparency,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          child: Icon(
            Icons.power_settings_new_rounded,
            size: s * 0.3,
            color: widget.on
                ? Colors.white
                : (widget.glass ? Colors.white.withValues(alpha: 0.85) : m.muted),
          ),
        ),
      ),
    );
    return SizedBox.square(
      dimension: s,
      child: AnimatedBuilder(
        animation: _spin,
        builder: (context, child) => CustomPaint(
          painter: _OrbRing(
            t: _spin.value,
            busy: widget.busy,
            m: m,
            accent: accent,
          ),
          child: child,
        ),
        child: Center(child: disc),
      ),
    );
  }
}

class _OrbRing extends CustomPainter {
  _OrbRing({
    required this.t,
    required this.busy,
    required this.m,
    required this.accent,
  });
  final double t;
  final bool busy;
  final Mimo m;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 3;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = m.border,
    );
    if (!busy) return;
    final rect = Rect.fromCircle(center: c, radius: r);
    canvas.drawArc(
      rect,
      t * 2 * math.pi,
      1.6,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round
        ..color = accent,
    );
  }

  @override
  bool shouldRepaint(covariant _OrbRing old) =>
      old.t != t || old.busy != busy || old.m != m || old.accent != accent;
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
    return Padding(
      padding: margin,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
              child: Text(
                title!.toUpperCase(),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                  color: m.muted,
                ),
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: m.panel,
              borderRadius: BorderRadius.circular(kRadius),
              border: Border.all(color: m.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Material(
              type: MaterialType.transparency,
              child: Column(children: items),
            ),
          ),
        ],
      ),
    );
  }
}

/// Large page title with optional subtitle and actions (mobile pages and
/// the desktop content header).
class PageHeader extends StatelessWidget {
  const PageHeader(
    this.title, {
    super.key,
    this.subtitle,
    this.actions = const [],
    this.padding = const EdgeInsets.fromLTRB(20, 16, 12, 8),
  });
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    // The title is the first thing on every page, so it is also the first
    // piece of prism typography: iOS's page title. Only the text sits under
    // the bridge: prism's theme also sets an icon theme, and the actions are
    // still Material icons that answer to the page's own.
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: PrismBridge(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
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
  return resolved != null && resolved.family != IpFamily.domain ? resolved.family : raw;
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
          EngineTag(xray: runsOnXray(node)),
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
