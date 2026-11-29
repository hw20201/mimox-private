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
    await trayManager.setToolTip('MimoX');
    await _menu();
    s.addListener(_onState);
    if (startHidden) {
      await windowManager.hide();
    }
  }

  void _onState() {
    if (s.running != _lastRunning || s.settings.runMode != _lastMode) unawaited(_menu());
  }

  Future<void> _menu() async {
    _lastRunning = s.running;
    _lastMode = s.settings.runMode;
    final mode = s.settings.runMode;
    await trayManager.setToolTip(s.running ? tr('MimoX · 已连接 · {0}', [s.activeLabel]) : tr('MimoX · 未连接'));
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'show', label: tr('显示 MimoX')),
      MenuItem.separator(),
      MenuItem(key: 'toggle', label: s.running ? tr('断开') : tr('连接')),
      MenuItem.separator(),
      MenuItem.checkbox(key: 'mode:rule', label: tr('规则'), checked: mode == 'rule'),
      MenuItem.checkbox(key: 'mode:global', label: tr('全局'), checked: mode == 'global'),
      MenuItem.checkbox(key: 'mode:direct', label: tr('直连'), checked: mode == 'direct'),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: tr('退出')),
    ]));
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
    if (_lastTunCheck != null && now.difference(_lastTunCheck!) < const Duration(seconds: 10)) return;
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
  static const _value = 'MimoX';

  static Future<bool> enabled() async {
    if (!Platform.isWindows) return false;
    final r = await Process.run('reg', ['query', _key, '/v', _value]);
    return r.exitCode == 0;
  }

  static Future<String?> set(bool on) async {
    if (!Platform.isWindows) return null;
    final r = on
        ? await Process.run('reg', [
            'add', _key, '/v', _value, '/t', 'REG_SZ', '/f',
            '/d', '"${Platform.resolvedExecutable}" ${DesktopShell.minimizedFlag}',
          ])
        : await Process.run('reg', ['delete', _key, '/v', _value, '/f']);
    return r.exitCode == 0 ? null : '${r.stderr}'.trim();
  }
}
