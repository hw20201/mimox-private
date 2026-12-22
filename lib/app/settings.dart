import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yaml/yaml.dart';

import '../domain/clash_profile.dart' show plain;

import '../core_bridge/core_controller.dart';
import '../domain/generator.dart';
import '../l10n/l10n.dart';

/// F-SET-7: earth (was "simple") shows the globe home and hides advanced entries; "设置 → 界面模式" is always visible.
enum UiMode { earth, standard, advanced }

/// App settings (SPEC §2.8), kept in shared preferences.
class AppSettings extends ChangeNotifier {
  AppSettings(this._p);
  final SharedPreferences _p;

  /// For other stores that keep a few values of their own (updates).
  SharedPreferences get prefs => _p;

  T _get<T>(String k, T def) => (_p.get(k) as T?) ?? def;

  static const int defaultTunMtu = 1500;
  static const int minTunMtu = 1280;
  static const int maxTunMtu = 9000;

  static bool _isValidTunMtu(Object? value) =>
      value is int && value >= minTunMtu && value <= maxTunMtu;

  /// Heal values persisted by older builds or imported from malformed backups.
  Future<void> normalizeLegacyTunMtu() async {
    final value = _p.get('tun.mtu');
    if (value != null && !_isValidTunMtu(value)) {
      if (!await _p.setInt('tun.mtu', defaultTunMtu)) {
        throw StateError('Could not normalize legacy TUN MTU');
      }
    }
  }

  Future<void> _set(String k, Object? v) async {
    await _write(k, v);
    notifyListeners();
  }

  Future<bool> _write(String key, Object? value) => switch (value) {
    null => _p.remove(key),
    bool b => _p.setBool(key, b),
    int i => _p.setInt(key, i),
    double d => _p.setDouble(key, d),
    String s => _p.setString(key, s),
    List l when l.every((v) => v is String) => _p.setStringList(
      key,
      l.cast<String>(),
    ),
    _ => throw FormatException('Unsupported preference type for $key'),
  };

  // ---- appearance (F-SET-5, F-SET-7)
  ThemeMode get themeMode =>
      ThemeMode.values.byName(_get('ui.theme', ThemeMode.system.name));
  set themeMode(ThemeMode v) => _set('ui.theme', v.name);

  /// docs/M3.2.md R1: id from lib/ui/palettes.dart.
  String get palette => _get('ui.palette', 'aurora');
  set palette(String v) => _set('ui.palette', v);
  bool get dynamicColor => _get('ui.dynamicColor', false);
  set dynamicColor(bool v) => _set('ui.dynamicColor', v);

  /// Earth is the only UI now (the globe home), so this is a constant. It
  /// stays a getter because pages still branch on the mode.
  UiMode get uiMode => UiMode.earth;

  // ---- delay test (F-SET-4)
  String get testUrl =>
      _get('test.url', 'https://www.gstatic.com/generate_204');
  set testUrl(String v) => _set('test.url', v.trim().isEmpty ? null : v.trim());
  int get testTimeoutMs => _get('test.timeout', 5000);
  set testTimeoutMs(int v) => _set('test.timeout', v);

  // ---- run (F-RUN-2, F-SET-1)
  String get runMode => _get('run.mode', 'rule');
  set runMode(String v) => _set('run.mode', v);

  /// Mode changes are serialized with the corresponding runtime apply.
  Future<void> setRunMode(String mode) async {
    if (!const {'rule', 'global', 'direct'}.contains(mode)) {
      throw ArgumentError.value(mode, 'mode', 'Unsupported run mode');
    }
    if (!await _p.setString('run.mode', mode)) {
      throw StateError('Could not save run mode');
    }
    notifyListeners();
  }

  // Desktop avoids 7890, which other Clash clients on the same PC usually hold.
  int get mixedPort => _get('net.mixedPort', Platform.isWindows ? 7897 : 7890);
  set mixedPort(int v) => _set('net.mixedPort', v);
  bool get allowLan => _get('net.allowLan', false);
  bool get ipv6 => _get('net.ipv6', true);
  set ipv6(bool v) => _set('net.ipv6', v);
  String? get lanUser => _p.getString('net.lanUser');
  String? get lanPassword => _p.getString('net.lanPassword');

  /// Allowing LAN requires credentials (F-SET-1).
  Future<void> setAllowLan(bool on, {String? user, String? password}) async {
    if (on &&
        (user == null ||
            user.isEmpty ||
            password == null ||
            password.isEmpty)) {
      throw ArgumentError(tr('允许局域网连接时必须设置用户名和密码'));
    }
    await _p.setString('net.lanUser', user ?? lanUser ?? '');
    await _p.setString('net.lanPassword', password ?? lanPassword ?? '');
    await _set('net.allowLan', on);
  }

  ManagedSettings get managed => ManagedSettings(
    mixedPort: mixedPort,
    allowLan: allowLan,
    lanUser: allowLan ? lanUser : null,
    lanPassword: allowLan ? lanPassword : null,
    ipv6: ipv6,
    mode: runMode,
    tunStack: tunStack,
    tunMtu: tunMtu,
    dns: customDns,
    dnsForce: dnsForce,
    sniffer: sniffer,
    advanced: advanced,
  );

  // ---- 高级设置 (docs/M3.3.md R7): nested mihomo keys, JSON in prefs
  Map<String, Object?> get advanced {
    final j = _p.getString('adv.json');
    if (j == null) return const {};
    try {
      return Map<String, Object?>.from(jsonDecode(j) as Map);
    } catch (_) {
      return const {};
    }
  }

  /// Value at a dotted path ("dns.enhanced-mode"), or null when unset.
  Object? advancedAt(String path) {
    Object? cur = advanced;
    for (final k in path.split('.')) {
      if (cur is! Map) return null;
      cur = cur[k];
    }
    return cur;
  }

  /// Sets (or, with null, removes) a value at a dotted path.
  Future<void> setAdvanced(String path, Object? value) {
    final root = _deepCopy(advanced);
    final keys = path.split('.');
    final chain = <Map<String, Object?>>[root];
    for (final k in keys.take(keys.length - 1)) {
      final next = chain.last[k];
      final m = next is Map
          ? Map<String, Object?>.from(next)
          : <String, Object?>{};
      chain.last[k] = m;
      chain.add(m);
    }
    if (value == null) {
      chain.last.remove(keys.last);
      for (var i = keys.length - 2; i >= 0; i--) {
        if (chain[i + 1].isEmpty) chain[i].remove(keys[i]);
      }
    } else {
      chain.last[keys.last] = value;
    }
    return _set('adv.json', root.isEmpty ? null : jsonEncode(root));
  }

  Future<void> resetAdvanced() => _set('adv.json', null);

  static Map<String, Object?> _deepCopy(Map<String, Object?> m) => {
    for (final e in m.entries)
      e.key: e.value is Map
          ? _deepCopy(Map<String, Object?>.from(e.value as Map))
          : e.value,
  };

  // ---- delay test concurrency (高级设置 → 测速)
  /// 代理 page (F-PRX-6): node order ('default' | 'delay' | 'name'), and
  /// whether timed-out / hidden nodes are shown.
  String get proxySort => _get('proxies.sort', 'default');
  set proxySort(String v) => _set('proxies.sort', v);
  bool get proxyHideTimeout => _get('proxies.hideTimeout', false);
  set proxyHideTimeout(bool v) => _set('proxies.hideTimeout', v);
  bool get proxyShowHidden => _get('proxies.showHidden', false);
  set proxyShowHidden(bool v) => _set('proxies.showHidden', v);

  int get testConcurrency => _get('test.concurrency', 8);
  set testConcurrency(int v) => _set('test.concurrency', v);

  // ---- desktop system proxy (F-RUN-3): set while connected, restored on disconnect / exit
  bool get systemProxy => _get('desktop.sysProxy', true);
  set systemProxy(bool v) => _set('desktop.sysProxy', v);

  /// Desktop TUN through mimox-svc (M5, SPEC §6.5.6): all programs, plus
  /// per-program rules (§6.5.7). Off by default.
  bool get desktopTun => _get('desktop.tun', false);
  set desktopTun(bool v) => _set('desktop.tun', v);

  /// The process proxy (Windows Packet Filter, M6c): only the programs in
  /// the rules go through Acra, with no virtual adapter. Exclusive with
  /// [desktopTun].
  bool get desktopProxify => !desktopTun && _get('desktop.proxify', false);
  set desktopProxify(bool v) => _set('desktop.proxify', v);

  /// mixed / gvisor / system.
  String get desktopTunStack => _get('desktop.tunStack', 'mixed');
  set desktopTunStack(String v) => _set('desktop.tunStack', v);

  /// Close button hides the window to the tray instead of quitting.
  bool get closeToTray => _get('desktop.closeToTray', true);
  set closeToTray(bool v) => _set('desktop.closeToTray', v);

  // ---- language (F-SET-6): 'system' | 'zh' | 'en'
  String get language => _get('ui.lang', 'system');
  set language(String v) => _set('ui.lang', v);

  // ---- DNS (F-SET-2, P1): custom YAML replaces the default template
  String? get dnsYaml => _p.getString('dns.yaml');
  set dnsYaml(String? v) =>
      _set('dns.yaml', v == null || v.trim().isEmpty ? null : v);
  bool get dnsForce => _get('dns.force', false);
  set dnsForce(bool v) => _set('dns.force', v);
  Map<String, Object?>? get customDns {
    final y = dnsYaml;
    if (y == null) return null;
    try {
      final m = loadYaml(y);
      return m is Map ? plain(m) as Map<String, Object?> : null;
    } catch (_) {
      return null;
    }
  }

  // ---- sniffer / TUN (F-SET-3)
  bool get sniffer => _get('net.sniffer', true);
  set sniffer(bool v) => _set('net.sniffer', v);
  String get tunStack => _get('tun.stack', 'gvisor');
  set tunStack(String v) => _set('tun.stack', v);
  int get tunMtu {
    final value = _p.get('tun.mtu');
    return _isValidTunMtu(value) ? value as int : defaultTunMtu;
  }

  Future<void> setTunMtu(int value) {
    if (!_isValidTunMtu(value)) {
      throw ArgumentError.value(
        value,
        'tunMtu',
        'must be between 1280 and 9000',
      );
    }
    return _set('tun.mtu', value);
  }

  /// TCP congestion control in the TUN stack: cubic, reno or bbr.
  String get tunCongestion => _get('tun.congestion', 'cubic');
  set tunCongestion(String v) => _set('tun.congestion', v);

  // ---- logs (F-MON-3)
  String get logLevel => _get('log.level', 'info');
  set logLevel(String v) => _set('log.level', v);

  /// Device-local credentials that must never be written into exported backups
  /// (especially unencrypted local ZIP exports); re-enter on a new device.
  static const backupExcludedKeys = {'webdav.pass'};

  /// Everything above except [backupExcludedKeys], for the backup (F-SET-8).
  Map<String, Object?> export() => {
    for (final k in _p.getKeys())
      if (!backupExcludedKeys.contains(k)) k: _p.get(k),
  };

  Future<void> import(Map<String, Object?> m) async {
    final normalized = Map<String, Object?>.from(m);
    if (normalized.containsKey('tun.mtu') &&
        !_isValidTunMtu(normalized['tun.mtu'])) {
      normalized['tun.mtu'] = defaultTunMtu;
    }
    final previousKeys = _p.getKeys();
    for (final e in normalized.entries) {
      if (backupExcludedKeys.contains(e.key)) continue;
      if (!await _write(e.key, e.value)) {
        throw StateError('Could not restore preference ${e.key}');
      }
    }
    for (final key in previousKeys.difference(normalized.keys.toSet())) {
      if (backupExcludedKeys.contains(key)) continue;
      if (!await _p.remove(key)) {
        throw StateError('Could not clear preference $key');
      }
    }
    notifyListeners();
  }

  // ---- per-app (F-RUN-4); keys kept from M0 so earlier choices survive
  AppMode get appMode =>
      AppMode.values.byName(_get('m0.appMode', AppMode.all.name));
  set appMode(AppMode v) => _set('m0.appMode', v.name);
  List<String> get apps => _p.getStringList('m0.apps') ?? const [];
  set apps(List<String> v) => _set('m0.apps', v);

  // ---- Android VPN options (v2rayNG / NekoBox-style); apply on the next connect
  /// Apps may bind their own sockets around the VPN (VpnService allowBypass).
  bool get vpnAllowBypass => _get('vpn.allowBypass', false);
  set vpnAllowBypass(bool v) => _set('vpn.allowBypass', v);

  /// Private / LAN ranges stay outside the VPN (printers, NAS, casting).
  bool get vpnBypassLan => _get('vpn.bypassLan', false);
  set vpnBypassLan(bool v) => _set('vpn.bypassLan', v);

  /// The VPN carries an HTTP proxy to Acra's port (Android 10+), for apps
  /// that read the system proxy.
  bool get vpnHttpProxy => _get('vpn.httpProxy', false);
  set vpnHttpProxy(bool v) => _set('vpn.httpProxy', v);

  /// The mixed port asks for credentials (allow-lan with a username).
  bool get mixedPortHasAuth => allowLan && (lanUser ?? '').isNotEmpty;

  /// Port handed to the VPN's HTTP proxy; 0 means "do not attach one".
  /// `VpnService.setHttpProxy` cannot carry credentials, so an authenticated
  /// mixed port is left to the TUN instead of becoming the system proxy.
  int get vpnHttpProxyPort => vpnHttpProxy && !mixedPortHasAuth ? mixedPort : 0;

  /// Android lightweight background mode: after staying in background for
  /// [androidLightweightDelaySec] while connected, exits the Flutter UI
  /// process and leaves `:core` running the VPN, card and tiles.
  bool get androidLightweight => _get('android.lightweight', false);
  set androidLightweight(bool v) => _set('android.lightweight', v);

  int get androidLightweightDelaySec {
    final v = _get('android.lightweightDelay', 30);
    return (v == 15 || v == 30 || v == 60) ? v : 30;
  }

  set androidLightweightDelaySec(int v) => _set(
    'android.lightweightDelay',
    (v == 15 || v == 30 || v == 60) ? v : 30,
  );

  // ---- subscriptions (F-PRO-2)
  bool get autoUpdate => _get('sub.autoUpdate', true);
  set autoUpdate(bool v) => _set('sub.autoUpdate', v);

  /// docs/M3.2.md R8: after a manual update, 'ask' | 'keep' | 'discard' the user's node edits.
  String get patchPolicy => _get('sub.patchPolicy', 'ask');
  set patchPolicy(String v) => _set('sub.patchPolicy', v);

  // ---- WebDAV encrypted cloud sync (never exported in diagnostics; password excluded from backups)
  String get webdavUrl => _get('webdav.url', '');
  set webdavUrl(String v) => _set('webdav.url', v.trim());
  String get webdavUser => _get('webdav.user', '');
  set webdavUser(String v) => _set('webdav.user', v.trim());
  String get webdavPass => _get('webdav.pass', '');
  set webdavPass(String v) => _set('webdav.pass', v);
  String get webdavPath => _get('webdav.path', 'Acra/backup.mimoxbak');
  set webdavPath(String v) =>
      _set('webdav.path', v.trim().isEmpty ? 'Acra/backup.mimoxbak' : v.trim());
  bool get webdavAllowHttp => _get('webdav.allowHttp', false);
  set webdavAllowHttp(bool v) => _set('webdav.allowHttp', v);
  int get webdavLastSync => _get('webdav.lastSync', 0);
  set webdavLastSync(int v) => _set('webdav.lastSync', v);
}
