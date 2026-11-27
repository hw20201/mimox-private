import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app/app_state.dart';
import 'app/desktop_shell.dart';
import 'app/providers.dart';
import 'l10n/l10n.dart';
import 'ui/shell.dart';
import 'ui/palettes.dart';
import 'ui/theme.dart';

/// Kept alive for the whole run: restores the system proxy when the window
/// is closed (SPEC §6.2).
// ignore: unused_element
AppLifecycleListener? _exitListener;

/// The tray and window handling on desktop (null elsewhere).
DesktopShell? desktopShell;

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final state = await AppState.open();
  _exitListener = AppLifecycleListener(onExitRequested: () async {
    await state.shutdown();
    return AppExitResponse.exit;
  });
  // Desktop (M5): tray, close to tray, start hidden from the login entry.
  if (DesktopShell.supported) {
    desktopShell = DesktopShell(state);
    await desktopShell!.init(startHidden: args.contains(DesktopShell.minimizedFlag));
    unawaited(state.refreshTunStatus());
  }
  runApp(ProviderScope(
    overrides: [appStateProvider.overrideWith((ref) => state)],
    child: const MimoXApp(),
  ));
}

class MimoXApp extends ConsumerWidget {
  const MimoXApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    // F-SET-6: "system" means English unless the system language is Chinese.
    final lang = s.language == 'system'
        ? (WidgetsBinding.instance.platformDispatcher.locale.languageCode == 'zh' ? 'zh' : 'en')
        : s.language;
    L10n.english = lang == 'en';
    return DynamicColorBuilder(builder: (light, dark) {
      // "动态取色" only swaps the accent; the rest of the palette stays MimoX.
      final accent = s.dynamicColor ? light?.primary : null;
      final palette = paletteById(s.palette);
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(statusBarColor: Colors.transparent),
        child: MaterialApp(
          // A new key rebuilds every page in the new language.
          key: ValueKey(lang),
          title: 'MimoX',
          locale: Locale(lang),
          debugShowCheckedModeBanner: false,
          themeMode: s.themeMode,
          theme: buildMimoTheme(Brightness.light, accent: accent, palette: palette),
          darkTheme: buildMimoTheme(Brightness.dark, accent: s.dynamicColor ? dark?.primary : null, palette: palette),
          home: const HomeShell(),
        ),
      );
    });
  }
}
