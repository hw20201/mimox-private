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
  bool menu = false,
}) {
  final dark = scheme.brightness == Brightness.dark;
  return prism.LiquidGlassStyle(
    contrast: style.contrast,
    blur: style.blur,
    haze: style.haze,
    hazeBlur: style.hazeBlur,
    refraction: style.refraction,
    bevel: style.bevel,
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
    )!.withValues(alpha: style.tint.a),
    saturation: dark ? 1.15 : 1.1,
    brightness: menu ? (dark ? 1.25 : 1.05) : 1,
    rim: style.rim * 0.75,
    rimAdded: style.rimAdded * 0.65,
  );
}

// Resting controls and the moving popup must use these SAME recipes; otherwise
// the last animation frame changes colour when the live control takes over.
prism.LiquidGlassStyle glassControl(prism.ColorScheme scheme) =>
    _soften(prism.LiquidGlassStyle.regular(scheme), scheme);

prism.LiquidGlassStyle glassMenu(prism.ColorScheme scheme) =>
    _soften(prism.LiquidGlassStyle.menu(scheme), scheme, menu: true);

prism.LiquidGlassStyle glassPill(prism.ColorScheme scheme) =>
    _soften(prism.LiquidGlassStyle.pill(scheme), scheme);
