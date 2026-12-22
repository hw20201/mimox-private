// The 0.5-compatible APIs of tray_manager / window_manager (legacy.dart):
// a supported bridge; moving to their native API is a later clean-up.
// ignore_for_file: deprecated_member_use
import '../ui/compact_home.dart';

import 'dart:async';
import 'dart:io';

import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';

import '../l10n/l10n.dart';
import 'app_state.dart';

/// Desktop chrome (M5, SPEC §10): the tray icon and its menu, closing to the
/// tray, and starting at login. Windows for now.
class DesktopShell with TrayListener, WindowListener {
  DesktopShell(this.s);
  final AppState s;

  static bool get supported => Platform.isWindows;

  /// Command-line flag the login entry passes: start hidden in the tray.
  static const minimizedFlag = '--minimized';

  bool? _lastRunning;
  String? _lastMode;
  DateTime? _lastTunCheck;

  Future<void> init({required bool startHidden}) async {
    await windowManager.ensureInitialized();
    windowManager.addListener(this);
    // The close button is ours: hide to the tray, or quit cleanly.
    await windowManager.setPreventClose(true);
    // The pages draw their own title bar (ui/desktop_frame.dart), so the
    // window has no light strip above a dark page.
    await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
    // Below the pages' smallest size the compact panel takes over
    // (ui/compact_home.dart); the window never gets smaller than it.
    await windowManager.setMinimumSize(compactMinSize);
    trayManager.addListener(this);
    await trayManager.setIcon('assets/icon/tray.ico');
    await trayManager.setToolTip('Acra');
    await _menu();
    s.addListener(_onState);
    if (startHidden) {
      await windowManager.hide();
    }
  }

  void _onState() {
    if (s.running != _lastRunning || s.settings.runMode != _lastMode) {
      unawaited(_menu());
    }
  }

  Future<void> _menu() async {
    _lastRunning = s.running;
    _lastMode = s.settings.runMode;
    final mode = s.settings.runMode;
    await trayManager.setToolTip(
      s.running ? tr('Acra · 已连接 · {0}', [s.activeLabel]) : tr('Acra · 未连接'),
    );
    await trayManager.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'show', label: tr('显示 Acra')),
          MenuItem.separator(),
          MenuItem(key: 'toggle', label: s.running ? tr('断开') : tr('连接')),
          MenuItem.separator(),
          MenuItem.checkbox(
            key: 'mode:rule',
            label: tr('规则'),
            checked: mode == 'rule',
          ),
          MenuItem.checkbox(
            key: 'mode:global',
            label: tr('全局'),
            checked: mode == 'global',
          ),
          MenuItem.checkbox(
            key: 'mode:direct',
            label: tr('直连'),
            checked: mode == 'direct',
          ),
          MenuItem.separator(),
          MenuItem(key: 'quit', label: tr('退出')),
        ],
      ),
    );
  }

  Future<void> show() async {
    await windowManager.show();
    await windowManager.focus();
  }

  /// Quits for real: TUN and system proxy restored, core stopped.
  Future<void> quit() async {
    await s.shutdown();
    await trayManager.destroy();
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }

  @override
  void onTrayIconMouseDown() => unawaited(show());

  @override
  void onTrayIconRightMouseDown() => unawaited(trayManager.popUpContextMenu());

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    final k = menuItem.key ?? '';
    if (k == 'show') unawaited(show());
    if (k == 'toggle') unawaited(s.running ? s.disconnect() : s.connect());
    if (k.startsWith('mode:')) unawaited(s.setRunMode(k.substring(5)));
    if (k == 'quit') unawaited(quit());
  }

  @override
  void onWindowFocus() {
    if (!s.running || s.busy) return;
    if (!s.settings.desktopTun && !s.settings.desktopProxify) return;
    final now = DateTime.now();
    if (_lastTunCheck != null &&
        now.difference(_lastTunCheck!) < const Duration(seconds: 10)) {
      return;
    }
    _lastTunCheck = now;
    unawaited(s.refreshTunStatus());
  }

  @override
  void onWindowClose() {
    if (s.settings.closeToTray) {
      unawaited(windowManager.hide());
    } else {
      unawaited(quit());
    }
  }
}

/// Start at login: a per-user Run entry (HKCU, no administrator needed),
/// written or removed only when the user flips the switch.
class Autostart {
  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const _value = 'Acra';

  static Future<bool> enabled() async {
    if (!Platform.isWindows) return false;
    final r = await Process.run('reg', ['query', _key, '/v', _value]);
    return r.exitCode == 0;
  }

  static Future<String?> set(bool on) async {
    if (!Platform.isWindows) return null;
    final r = on
        ? await Process.run('reg', [
            'add',
            _key,
            '/v',
            _value,
            '/t',
            'REG_SZ',
            '/f',
            '/d',
            '"${Platform.resolvedExecutable}" ${DesktopShell.minimizedFlag}',
          ])
        : await Process.run('reg', ['delete', _key, '/v', _value, '/f']);
    return r.exitCode == 0 ? null : '${r.stderr}'.trim();
  }
}

/// Ensures Windows per-user URL scheme handlers exist after an in-app ZIP
/// upgrade (from pre-0.7.7) or moved portable folder (SPEC F-IMP-7).
/// Checks the merged `HKCR` view (both HKCU and HKLM) so it never shadows
/// another Clash client registered either per-user or machine-wide.
class UrlSchemes {
  /// Returns true when Acra should write `HKCU\Software\Classes\<scheme>`.
  static bool shouldRegister({
    required String? effectiveCommand,
    required String exe,
    required bool overwriteOther,
  }) {
    final wantCmd = '"$exe" "%1"'.toLowerCase();
    if (effectiveCommand != null && effectiveCommand.trim().isNotEmpty) {
      final low = effectiveCommand.toLowerCase();
      if (low.contains(wantCmd)) return false;
      if (!overwriteOther && !low.contains('mimox.exe')) {
        return false; // preserve another Clash client's HKCU or HKLM registration
      }
    }
    return true;
  }

  static Future<void> ensureRegistered() async {
    if (!Platform.isWindows) return;
    final exe = Platform.resolvedExecutable;
    if (exe.isEmpty) return;
    await _ensure('acra', 'URL:Acra Protocol', exe, overwriteOther: true);
    await _ensure('mimox', 'URL:MimoX Protocol', exe, overwriteOther: true);
    await _ensure('clash', 'URL:Clash Protocol', exe, overwriteOther: false);
  }

  static Future<void> _ensure(
    String scheme,
    String desc,
    String exe, {
    required bool overwriteOther,
  }) async {
    final base = 'HKCU\\Software\\Classes\\$scheme';
    final cmdKey = '$base\\shell\\open\\command';
    final mergedCmdKey = 'HKCR\\$scheme\\shell\\open\\command';
    final wantCmd = '"$exe" "%1"';
    try {
      // Query HKCR first so machine-wide (HKLM) handlers from other Clash
      // clients are seen and never shadowed by adding an HKCU entry.
      String? effective;
      final qMerged = await Process.run('reg', ['query', mergedCmdKey, '/ve']);
      if (qMerged.exitCode == 0) {
        effective = '${qMerged.stdout}';
      } else {
        final qUser = await Process.run('reg', ['query', cmdKey, '/ve']);
        if (qUser.exitCode == 0) effective = '${qUser.stdout}';
      }
      if (!shouldRegister(
        effectiveCommand: effective,
        exe: exe,
        overwriteOther: overwriteOther,
      )) {
        return;
      }
      await Process.run('reg', [
        'add',
        base,
        '/ve',
        '/t',
        'REG_SZ',
        '/d',
        desc,
        '/f',
      ]);
      await Process.run('reg', [
        'add',
        base,
        '/v',
        'URL Protocol',
        '/t',
        'REG_SZ',
        '/d',
        '',
        '/f',
      ]);
      await Process.run('reg', [
        'add',
        '$base\\DefaultIcon',
        '/ve',
        '/t',
        'REG_SZ',
        '/d',
        '"$exe",0',
        '/f',
      ]);
      await Process.run('reg', [
        'add',
        cmdKey,
        '/ve',
        '/t',
        'REG_SZ',
        '/d',
        wantCmd,
        '/f',
      ]);
    } catch (_) {
      // Never block app startup on registry errors.
    }
  }
}
