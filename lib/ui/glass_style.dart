import 'dart:ui' show Brightness;

import 'package:flutter/painting.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

/// Preserve the chosen accent's hue, with a warmer, quieter reading colour.
Color glassAccent(Color accent, Brightness brightness) => Color.lerp(
  accent,
  brightness == Brightness.dark
      ? const Color(0xFFCFC4BD)
      : const Color(0xFF675D65),
  0.62,
)!;

prism.LiquidGlassStyle _soften(
  prism.LiquidGlassStyle style,
  prism.ColorScheme scheme, {
  double tintOpacity = 1,
  double? saturation,
  double brightness = 1,
  double rimOpacity = 0.75,
  double rimAddedOpacity = 0.65,
  double? contrast,
  double? blur,
  double? refraction,
  double? bevel,
}) {
  final dark = scheme.brightness == Brightness.dark;
  return prism.LiquidGlassStyle(
    contrast: contrast ?? style.contrast,
    blur: blur ?? style.blur,
    haze: style.haze,
    hazeBlur: style.hazeBlur,
    refraction: refraction ?? style.refraction,
    bevel: bevel ?? style.bevel,
    rimWidth: style.rimWidth,
    rimTail: style.rimTail,
    rimFocus: style.rimFocus,
    endShade: style.endShade,
    dispersion: style.dispersion,
    rimBlur: style.rimBlur,
    hairline: style.hairline,
    hairlineSide: style.hairlineSide,
    tint: Color.lerp(
      style.tint.withValues(alpha: 1),
      dark ? const Color(0xFF2B2829) : const Color(0xFFF8F4EF),
      0.65,
    )!.withValues(alpha: style.tint.a * tintOpacity),
    saturation: saturation ?? (dark ? 1.15 : 1.1),
    brightness: brightness,
    rim: style.rim * rimOpacity,
    rimAdded: style.rimAdded * rimAddedOpacity,
  );
}

prism.LiquidGlassStyle glassControl(prism.ColorScheme scheme) {
  final dark = scheme.brightness == Brightness.dark;
  return _soften(
    prism.LiquidGlassStyle.regular(scheme),
    scheme,
    tintOpacity: 0.9,
    saturation: dark ? 1.08 : 1.06,
    rimOpacity: 0.55,
    rimAddedOpacity: 0.5,
    refraction: 18,
    bevel: 9,
  );
}

/// Non-interactive panes let more of the dark scene show through. Their calm
/// edge is deliberately lighter than a control so cards do not read as blocks.
prism.LiquidGlassStyle glassPane(prism.ColorScheme scheme) {
  final dark = scheme.brightness == Brightness.dark;
  return _soften(
    prism.LiquidGlassStyle.regular(scheme),
    scheme,
    tintOpacity: dark ? 0.42 : 0.58,
    saturation: dark ? 1.02 : 1.04,
    brightness: dark ? 1.12 : 1.02,
    rimOpacity: 0.24,
    rimAddedOpacity: 0.16,
    contrast: dark ? -0.05 : 0.15,
    blur: 10,
    refraction: 7,
    bevel: 3,
  );
}

prism.LiquidGlassStyle glassMenu(prism.ColorScheme scheme) {
  final dark = scheme.brightness == Brightness.dark;
  return _soften(
    prism.LiquidGlassStyle.menu(scheme),
    scheme,
    tintOpacity: dark ? 0.42 : 0.60,
    saturation: dark ? 1.02 : 1.04,
    brightness: dark ? 1.14 : 1.02,
    rimOpacity: 0,
    rimAddedOpacity: 0,
    contrast: dark ? -0.05 : 0.15,
    blur: 8,
    refraction: 5,
    bevel: 2,
  );
}

// Floating mode and destination bars sit against dark scenes: let the scene
// show through and keep their rim/lens refinement instead of a dark slab.
prism.LiquidGlassStyle glassPill(prism.ColorScheme scheme) {
  final dark = scheme.brightness == Brightness.dark;
  return _soften(
    prism.LiquidGlassStyle.pill(scheme),
    scheme,
    tintOpacity: dark ? 0.42 : 0.70,
    saturation: dark ? 1.02 : 1.04,
    brightness: dark ? 1.06 : 1.02,
    rimOpacity: 0.22,
    rimAddedOpacity: 0.16,
    contrast: dark ? -0.05 : 0.12,
    blur: 7,
    refraction: 7,
    bevel: 3,
  );
}

prism.LiquidGlassRim glassMenuRim(prism.ColorScheme scheme) =>
    prism.LiquidGlassRim.menu(scheme).scale(0.3);
