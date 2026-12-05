import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import 'palettes.dart';

/// MimoX visual language ("Aurora"): deep navy surfaces, a violet → cyan
/// accent gradient, large radii, soft borders instead of shadows.
///
/// Every page reads its colours from [ColorScheme] and the [Mimo] extension,
/// so changing a token here restyles the whole app.
class Mimo extends ThemeExtension<Mimo> {
  const Mimo({
    required this.accent,
    required this.accentSoft,
    required this.panel,
    required this.panelHigh,
    required this.border,
    required this.muted,
    required this.good,
    required this.fair,
    required this.bad,
    required this.glow,
    required this.dark,
  });

  /// The brand gradient: connect button, selected items, hero cards.
  final Gradient accent;

  /// Same hues at low opacity, for selected backgrounds.
  final Gradient accentSoft;
  final Color panel, panelHigh, border, muted;

  /// Delay colours (F-PRX-2).
  final Color good, fair, bad;
  final Color glow;
  final bool dark;

  /// The palette the app was last themed with (设置 → 配色). The accent
  /// stops below follow it, so pages can use them without a BuildContext.
  static Palette current = palettes.first;
  static Color get violet => current.accent[0];
  static Color get indigo => current.accent[1];
  static Color get cyan => current.accent[2];
  static const pink = Color(0xFFF472B6);

  static Mimo of(BuildContext context) => Theme.of(context).extension<Mimo>()!;

  Color delay(int? ms) {
    if (ms == null) return muted;
    if (ms < 0) return bad;
    if (ms < 300) return good;
    if (ms < 800) return fair;
    return bad;
  }

  @override
  Mimo copyWith() => this;

  @override
  Mimo lerp(Mimo? other, double t) {
    if (other == null) return this;
    // Blends every colour, so theme changes (Earth's dark chrome, palette or
    // light/dark switches) fade instead of snapping.
    return Mimo(
      accent: Gradient.lerp(accent, other.accent, t)!,
      accentSoft: Gradient.lerp(accentSoft, other.accentSoft, t)!,
      panel: Color.lerp(panel, other.panel, t)!,
      panelHigh: Color.lerp(panelHigh, other.panelHigh, t)!,
      border: Color.lerp(border, other.border, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      good: Color.lerp(good, other.good, t)!,
      fair: Color.lerp(fair, other.fair, t)!,
      bad: Color.lerp(bad, other.bad, t)!,
      glow: Color.lerp(glow, other.glow, t)!,
      dark: t < 0.5 ? dark : other.dark,
    );
  }
}

const double kRadius = 20;
const double kRadiusSmall = 14;

/// Builds the light or dark theme. [accent] replaces the violet primary
/// (wallpaper colour when "动态取色" is on).
/// The colours of space (the earth page): in Earth mode every page uses
/// them, so leaving the globe for a setting or a list does not jump to a
/// different-looking app.
const spaceShade = Shade(
  bg: Color(0xFF05070D),
  panel: Color(0xFF0D1018),
  panelHigh: Color(0xFF151925),
  border: Color(0xFF222737),
  text: Color(0xFFE8EBF5),
  muted: Color(0xFF8A90A8),
);

/// [space]: dark, in the earth page's colours (Earth mode), whatever the
/// palette's own dark shade.
ThemeData buildMimoTheme(Brightness b, {Color? accent, Palette? palette, bool space = false}) {
  final pal = palette ?? Mimo.current;
  Mimo.current = pal;
  if (space) b = Brightness.dark;
  final dark = b == Brightness.dark;
  final sh = space ? spaceShade : (dark ? pal.dark : pal.light);
  final primary = accent ?? pal.primary;
  final bg = sh.bg;
  final panel = sh.panel;
  final panelHigh = sh.panelHigh;
  final border = sh.border;
  final text = sh.text;
  final muted = sh.muted;

  final base = ColorScheme.fromSeed(seedColor: primary, brightness: b);
  final cs = base.copyWith(
    primary: primary,
    onPrimary: primary.computeLuminance() > 0.55
        ? const Color(0xFF111111)
        : Colors.white,
    secondary: pal.secondary,
    tertiary: Mimo.pink,
    surface: panel,
    onSurface: text,
    onSurfaceVariant: muted,
    surfaceContainerLowest: bg,
    surfaceContainerLow: panel,
    surfaceContainer: panel,
    surfaceContainerHigh: panelHigh,
    surfaceContainerHighest: Color.lerp(panelHigh, text, 0.06),
    outline: muted,
    outlineVariant: border,
    primaryContainer: Color.alphaBlend(
      primary.withValues(alpha: dark ? 0.28 : 0.14),
      panel,
    ),
    onPrimaryContainer: dark
        ? Colors.white
        : Color.lerp(primary, Colors.black, 0.35),
  );

  final mimo = Mimo(
    accent: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: accent == null
          ? pal.accent
          : [accent, Color.lerp(accent, pal.secondary, 0.6)!],
    ),
    accentSoft: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        primary.withValues(alpha: dark ? 0.30 : 0.16),
        pal.secondary.withValues(alpha: dark ? 0.16 : 0.10),
      ],
    ),
    panel: panel,
    panelHigh: panelHigh,
    border: border,
    muted: muted,
    good: const Color(0xFF22C55E),
    fair: const Color(0xFFF59E0B),
    bad: const Color(0xFFF43F5E),
    glow: primary,
    dark: dark,
  );

  final round = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(kRadiusSmall),
  );
  final t = ThemeData(
    useMaterial3: true,
    colorScheme: cs,
    brightness: b,
    // Windows: Microsoft YaHei for the whole UI. The default (Segoe UI with
    // the system's CJK fallback) draws a number of Chinese characters with
    // the wrong glyph forms.
    fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null,
    fontFamilyFallback: Platform.isWindows ? const ['Microsoft YaHei', 'Segoe UI', 'Segoe UI Emoji'] : null,
  );
  return t.copyWith(
    // Every pushed page: the same rise-and-fade on all platforms (the
    // platform defaults are barely visible on desktop).
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: MimoPageTransitions(),
      TargetPlatform.windows: MimoPageTransitions(),
      TargetPlatform.linux: MimoPageTransitions(),
      TargetPlatform.macOS: MimoPageTransitions(),
      TargetPlatform.iOS: MimoPageTransitions(),
    }),
    extensions: [mimo],
    scaffoldBackgroundColor: bg,
    canvasColor: bg,
    dividerColor: border,
    dividerTheme: DividerThemeData(color: border, space: 1, thickness: 1),
    textTheme: t.textTheme
        .apply(bodyColor: text, displayColor: text)
        .copyWith(
          headlineMedium: t.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
            color: text,
          ),
          headlineSmall: t.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: text,
          ),
          titleLarge: t.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            color: text,
          ),
          titleMedium: t.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: text,
          ),
        ),
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      centerTitle: false,
      foregroundColor: text,
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        color: text,
        letterSpacing: -0.2,
      ),
    ),
    cardTheme: CardThemeData(
      color: panel,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: const EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadius),
        side: BorderSide(color: border),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: muted,
      shape: round,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      subtitleTextStyle: TextStyle(color: muted, fontSize: 12.5),
    ),
    expansionTileTheme: ExpansionTileThemeData(
      shape: round,
      collapsedShape: round,
      iconColor: muted,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: panelHigh,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(kRadiusSmall),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(kRadiusSmall),
        borderSide: BorderSide(color: border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(kRadiusSmall),
        borderSide: BorderSide(color: primary, width: 1.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: round,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: round,
        side: BorderSide(color: border),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: round),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: primary,
      foregroundColor: Colors.white,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(round),
        side: WidgetStatePropertyAll(BorderSide(color: border)),
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? cs.primaryContainer : panel,
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.white : muted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? primary : panelHigh,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? primary : border,
      ),
    ),
    chipTheme: t.chipTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      side: BorderSide(color: border),
      backgroundColor: panel,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: panel,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadiusSmall),
        side: BorderSide(color: border),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadiusSmall),
      ),
      backgroundColor: dark ? panelHigh : const Color(0xFF1B2140),
      contentTextStyle: const TextStyle(color: Colors.white),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: Colors.transparent,
      indicatorSize: TabBarIndicatorSize.label,
      labelColor: primary,
      unselectedLabelColor: muted,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: primary,
      linearTrackColor: Colors.transparent,
    ),
  );
}

/// The earth page's chrome theme, localized with [base]'s text geometry exactly
/// like `Theme.of` does. An [AnimatedTheme] between a raw [buildMimoTheme] and a
/// localized theme throws "Failed to interpolate TextStyles with different
/// inherit values" on every switch between the home and another page.
ThemeData earthChromeTheme(ThemeData base, {ScriptCategory? category}) => ThemeData.localize(
  buildMimoTheme(Brightness.dark, space: true),
  base.typography.geometryThemeFor(category ?? ScriptCategory.englishLike),
);


/// A new page rises a little and fades in over the old one, which dims and
/// sinks back slightly; popping plays it backwards.
class MimoPageTransitions extends PageTransitionsBuilder {
  const MimoPageTransitions();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 340);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final inT = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    final outT = CurvedAnimation(parent: secondaryAnimation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    return AnimatedBuilder(
      animation: Listenable.merge([inT, outT]),
      child: child,
      builder: (context, child) {
        final a = inT.value, b = outT.value;
        return Opacity(
          opacity: a.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 36 * (1 - a)),
            child: Transform.scale(
              scale: (0.97 + 0.03 * a) * (1 - 0.02 * b),
              child: b <= 0
                  ? child
                  : ColorFiltered(
                      colorFilter: ColorFilter.mode(Colors.black.withValues(alpha: 0.18 * b), BlendMode.srcATop),
                      child: child,
                    ),
            ),
          ),
        );
      },
    );
  }
}
