import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'theme.dart';
import 'glass_style.dart';

/// The prism scheme for the current page, built from the same tokens as the
/// Material one instead of a seed colour.
prism.ColorScheme prismSchemeOf(BuildContext context) {
  final m = Mimo.of(context);
  final base = Theme.of(context).colorScheme;
  return prism.ColorScheme(
    brightness: m.dark ? Brightness.dark : Brightness.light,
    primary: glassAccent(base.primary, base.brightness),
    onPrimary: base.onPrimary,
    primaryContainer: base.primaryContainer,
    onPrimaryContainer: base.onPrimaryContainer,
    secondary: glassAccent(base.secondary, base.brightness),
    onSecondary: base.onSecondary,
    secondaryContainer: base.secondaryContainer,
    onSecondaryContainer: base.onSecondaryContainer,
    error: m.bad,
    onError: Colors.white,
    surface: m.panel,
    onSurface: Color.lerp(
      base.onSurface,
      m.dark ? const Color(0xFFDAD1CB) : const Color(0xFF322E33),
      0.35,
    )!,
    onSurfaceVariant: Color.lerp(
      m.muted,
      m.dark ? const Color(0xFFA49B96) : const Color(0xFF6D6468),
      0.45,
    )!,
    surfaceContainerLowest: base.surfaceContainerLowest,
    surfaceContainerLow: m.panel,
    surfaceContainer: m.panel,
    surfaceContainerHigh: m.panelHigh,
    surfaceContainerHighest: base.surfaceContainerHighest,
    outline: m.muted,
    outlineVariant: m.border,
  );
}

/// Bridges MimoX's Material world into prism_ui while the UI migrates page by
/// page: everything below gets prism's own theme, view scope and glass switch,
/// so prism widgets can live inside the existing [MaterialApp].
///
/// The prism scheme is built from the same tokens as the Material one instead
/// of a seed colour, so a prism widget dropped on a MimoX page does not look
/// like it came from another app.
class PrismBridge extends StatelessWidget {
  const PrismBridge({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final material = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    // prism measures its rows from the text scale; PrismApp normally provides
    // this, and without PrismApp we are the ones who must.
    final factor = MediaQuery.textScalerOf(context).scale(10) / 10;
    final scheme = prismSchemeOf(context);
    return prism.Theme(
      data: prism.ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: material.scaffoldBackgroundColor,
        // The same Windows font override the Material theme uses: Segoe's CJK
        // fallback draws several Chinese characters with the wrong forms.
        fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null,
        fontFamilyFallback: Platform.isWindows
            ? const ['Microsoft YaHei', 'Segoe UI', 'Segoe UI Emoji']
            : null,
      ),
      child: prism.MeasureScope(
        measure: prism.Measure.of(context, factor),
        child: prism.ViewScope(
          size: size,
          isMobile: size.width < 600,
          child: prism.LiquidGlassScope(
            // Without Impeller the glass frosts instead of refracting; it is a
            // degradation, not a failure, so it stays on everywhere.
            enabled: true,
            quality: prism.LiquidGlassQuality.standard,
            child: child,
          ),
        ),
      ),
    );
  }
}
