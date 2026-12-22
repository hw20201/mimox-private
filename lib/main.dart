import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:shared_preferences/shared_preferences.dart';

import 'app/app_state.dart';
import 'app/deep_links.dart';
import 'app/demo.dart';
import 'app/desktop_shell.dart';
import 'app/providers.dart';
import 'app/settings.dart';
import 'l10n/l10n.dart';
import 'ui/earth/globe.dart';
import 'ui/compact_home.dart';
import 'ui/desktop_frame.dart';
import 'ui/shell.dart';
import 'ui/palettes.dart';
import 'ui/prism_bridge.dart';
import 'ui/prism_l10n.dart';
import 'ui/theme.dart';

/// Kept alive for the whole run: restores the system proxy when the window
/// is closed (SPEC §6.2).
// ignore: unused_element
AppLifecycleListener? _exitListener;

/// The tray and window handling on desktop (null elsewhere).
DesktopShell? desktopShell;

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Compile and decode alongside independent startup IO, ahead of the first globe.
  unawaited(Globe.preload());
  demoMode = args.contains('--demo');
  if (demoMode) {
    // Settings in memory only: the user's settings file is never written.
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues(demoPrefs);
  }
  final state = await AppState.open();
  if (demoMode) unawaited(seedDemo(state));
  _exitListener = AppLifecycleListener(
    onHide: () => state.setUiBackground(true),
    onPause: () => state.setUiBackground(true),
    onShow: () => state.setUiBackground(false),
    onResume: () => state.setUiBackground(false),
    onExitRequested: () async {
      await state.shutdown();
      return AppExitResponse.exit;
    },
  );
  // Desktop (M5): tray, close to tray, start hidden from the login entry.
  if (DesktopShell.supported) {
    desktopShell = DesktopShell(state);
    await desktopShell!.init(
      startHidden: args.contains(DesktopShell.minimizedFlag),
    );
    unawaited(state.refreshTunStatus());
  }
  runApp(
    ProviderScope(
      overrides: [appStateProvider.overrideWith((ref) => state)],
      child: const AcraApp(),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      state.prepareGeodata().catchError((Object e) {
        // A later connect awaits the same Future and reports the failure to UI.
        debugPrint('deferred geodata unavailable: $e');
      }),
    );
    state.scheduleCorePreparation();
    // HomeShell now listens for links and its Navigator is ready. Native
    // initial-link retrieval must not delay runApp or the first frame.
    if (!demoMode) {
      if (DesktopShell.supported) unawaited(UrlSchemes.ensureRegistered());
      unawaited(
        DeepLinks.instance.init(
          args: args,
          onActivate: () async {
            await desktopShell?.show();
          },
        ),
      );
    }
  });
  final tour = args.indexOf('--tour');
  if (demoMode && tour >= 0 && tour + 1 < args.length) {
    unawaited(runTour(state, args[tour + 1]));
  }
}

class AcraApp extends ConsumerWidget {
  const AcraApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (language, dynamicColor, paletteId, uiMode, themeMode) = ref.watch(
      settingsProvider.select(
        (s) => (s.language, s.dynamicColor, s.palette, s.uiMode, s.themeMode),
      ),
    );
    // F-SET-6: "system" means English unless the system language is Chinese.
    final lang = language == 'system'
        ? (WidgetsBinding.instance.platformDispatcher.locale.languageCode ==
                  'zh'
              ? 'zh'
              : 'en')
        : language;
    L10n.english = lang == 'en';
    return DynamicColorBuilder(
      builder: (light, dark) {
        // "动态取色" only swaps the accent; the rest of the palette stays Acra.
        // Android only (Material You); desktop keeps the Acra palette.
        final dynamic = dynamicColor && Platform.isAndroid;
        final accent = dynamic ? light?.primary : null;
        final palette = paletteById(paletteId);
        final earth = uiMode == UiMode.earth;
        final darkTheme = buildMimoTheme(
          Brightness.dark,
          accent: dynamic ? dark?.primary : null,
          palette: palette,
          space: earth,
        );
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: const SystemUiOverlayStyle(statusBarColor: Colors.transparent),
          child: MaterialApp(
            // A new key rebuilds every page in the new language.
            key: ValueKey(lang),
            title: 'Acra',
            locale: Locale(lang),
            // prism_ui's own component text (search fields, menus, selection
            // handles); the Material defaults stay for everything still on
            // Material.
            localizationsDelegates: const [
              DefaultMaterialLocalizations.delegate,
              DefaultWidgetsLocalizations.delegate,
              MimoUiLocalizationsDelegate(),
            ],
            debugShowCheckedModeBanner: false,
            // Earth mode: every page in the globe's space colours (dark), so
            // the pages behind it match; standard and advanced follow the
            // chosen theme.
            themeMode: earth ? ThemeMode.dark : themeMode,
            theme: earth
                ? darkTheme
                : buildMimoTheme(
                    Brightness.light,
                    accent: accent,
                    palette: palette,
                  ),
            darkTheme: darkTheme,
            // Windows: Acra's own title bar over the pages.
            // Small windows: the compact panel over every page.
            // The prism theme sits above the navigator, so prism components and
            // dialogs work on every route, not just inside a page's own bridge.
            builder: (context, child) => PrismBridge(
              // Real glass: panes bend one capture of what lies behind them
              // instead of each reading the backdrop on their own.
              child: prism.LiquidGlassScope(
                enabled: true,
                quality: prism.LiquidGlassQuality.standard,
                child: prism.LiquidGlassHost(
                  enabled: true,
                  child: RepaintBoundary(
                    key: demoBoundary,
                    child: DesktopFrame(
                      child: CompactSwitch(
                        child: child ?? const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            navigatorKey: demoNavigator,
            home: const HomeShell(),
          ),
        );
      },
    );
  }
}
