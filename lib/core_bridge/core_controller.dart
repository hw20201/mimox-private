import 'dart:convert';
import 'dart:io';

import 'android_core.dart';
import 'desktop_core.dart';
import 'mihomo_api.dart';

enum CoreState { idle, starting, running, stopping, error }

class CoreStatus {
  const CoreStatus(this.state, {this.error});
  final CoreState state;
  final String? error;

  static const idle = CoreStatus(CoreState.idle);
}

/// Per-app routing (SPEC §6.1). Android only.
enum AppMode { all, deny, allow }

class StartRequest {
  const StartRequest({
    required this.configYaml,
    this.appMode = AppMode.all,
    this.apps = const [],
    this.mtu = 1500,
    this.ipv6 = true,
    this.allowBypass = false,
    this.bypassLan = false,
    this.httpProxyPort = 0,
  });
  final int mtu;
  final bool ipv6;

  /// Android VPN options (设置 → VPN): apps may bind around the VPN; private
  /// ranges stay outside it; the VPN carries an HTTP proxy (0 = none).
  final bool allowBypass, bypassLan;
  final int httpProxyPort;
  final String configYaml;
  final AppMode appMode;
  final List<String> apps;
}

class InstalledApp {
  const InstalledApp(this.package, this.label, this.system);
  final String package;
  final String label;
  final bool system;
}

/// Lifecycle bridge to the core (SPEC §2 "内核桥接层"). Runtime data goes
/// through [MihomoApi] on every platform; only start/stop differ.
abstract class CoreController {
  static CoreController create() {
    if (Platform.isAndroid) return AndroidCore();
    if (Platform.isWindows) return DesktopCore();
    throw UnsupportedError('Platform not supported yet (SPEC M5)');
  }

  Stream<CoreStatus> get status;

  /// Returns false when the user declined the VPN permission.
  Future<bool> start(StartRequest req);

  Future<void> stop();

  /// Checks a config with the real mihomo parser (SPEC §3.9 ⑧). Error text or null.
  Future<String?> validate(String configYaml);

  /// Hot-reloads a running core through the managed layer (SPEC §3.9 ⑨).
  /// Error text or null. On failure the previous config keeps running.
  Future<String?> reload(String configYaml);

  bool get isRunning;

  /// A core was asked to stop and its exit is not seen yet: it may still
  /// run (and hold its ports). Never "off" while true.
  bool get exitUnconfirmed => false;

  /// Tools request (core/tools/call.go): script override, backup seal/open.
  /// Returns the decoded response; `error` is set on failure.
  Future<Map<String, Object?>> call(Map<String, Object?> request);

  /// Null while the core is not running.
  Future<ControllerEndpoint?> endpoint();

  Future<List<InstalledApp>> listApps() async => const [];

  bool get supportsPerApp => false;

  bool get supportsSystemProxy => false;

  Future<void> setSystemProxy(bool enabled, {int port = 7890}) async {}

  /// Gives the system proxy back (runtime contract R3): only values that
  /// still hold MimoX's own settings are restored; another program's
  /// changes are kept, and a mix is reported as a conflict without writing.
  Future<SysProxyRelease> releaseSystemProxy() async {
    await setSystemProxy(false);
    return SysProxyRelease.restored;
  }

  /// Settles a [SysProxyRelease.conflict] at the user's explicit request:
  /// [restoreOriginal] puts every value back to what it was before MimoX,
  /// otherwise the current settings stay and MimoX forgets its takeover.
  Future<SysProxyRelease> repairSystemProxy({required bool restoreOriginal}) async => SysProxyRelease.nothing;

  /// Puts back a system proxy a crashed run left behind (SPEC §6.2), from
  /// the persistent receipt.
  Future<SysProxyRelease> restoreStaleSystemProxy() async => SysProxyRelease.nothing;

  /// Reads the OS system proxy as it is now and who owns it according to
  /// the receipt, without writing anything. Null where the platform has no
  /// system proxy to observe. A read that fails is
  /// [SysProxyObservation.unreadable], never "off".
  Future<SysProxyObservation?> observeSystemProxy() async => null;

  void dispose() {}
}

/// Who the values in the OS system proxy belong to.
enum SysProxyOwner {
  /// No proxy and no PAC script are on.
  none,

  /// The receipt proves the values are MimoX's.
  mimox,

  /// Another program's (or the user's own) settings; MimoX holds nothing.
  external,

  /// MimoX's values and another program's together.
  mixed,

  /// Cannot be told (unreadable, or a receipt that cannot be used).
  unknown,
}

/// The OS system proxy as observed (`mimox-core sysproxy observe`): what
/// is on in the OS, apart from what MimoX holds (runtime contract §3:
/// `systemProxy.observed` is MimoX's own takeover).
class SysProxyObservation {
  const SysProxyObservation({required this.on, required this.owner, this.server = '', this.pacUrl = '', this.error});

  /// The read failed: the state is unknown.
  const SysProxyObservation.unreadable(String this.error)
      : on = null,
        owner = SysProxyOwner.unknown,
        server = '',
        pacUrl = '';

  /// A proxy server or PAC script is on; null when it could not be read.
  final bool? on;
  final SysProxyOwner owner;
  final String server;
  final String pacUrl;

  /// Why it could not be read.
  final String? error;

  /// What the OS points at, for display.
  String get target => pacUrl.isNotEmpty ? pacUrl : server;

  factory SysProxyObservation.fromJson(Map<String, Object?> j) {
    final s = j['settings'] is Map ? Map<String, Object?>.from(j['settings'] as Map) : const <String, Object?>{};
    final enabled = s['enabled'] == true;
    final server = '${s['server'] ?? ''}';
    final pac = '${s['pac_url'] ?? ''}';
    final on = enabled || pac.isNotEmpty;
    final own = j['ownership'] is Map ? Map<String, Object?>.from(j['ownership'] as Map) : null;
    int count(String k) => (own?[k] as List?)?.length ?? 0;
    final owner = switch (j) {
      _ when j['receipt_error'] != null => SysProxyOwner.unknown,
      _ when j['receipt'] != true || own == null => on ? SysProxyOwner.external : SysProxyOwner.none,
      _ when count('unknown') > 0 => SysProxyOwner.unknown,
      _ when count('ours') > 0 && count('external') > 0 => SysProxyOwner.mixed,
      _ when count('ours') > 0 || (j['applied'] == true && count('external') == 0) => SysProxyOwner.mimox,
      _ => on ? SysProxyOwner.external : SysProxyOwner.none,
    };
    return SysProxyObservation(
        on: on, owner: owner, server: enabled ? server : '', pacUrl: pac, error: j['receipt_error'] as String?);
  }
}

/// Outcome of giving the system proxy back (`mimox-core sysproxy restore`).
class SysProxyRelease {
  const SysProxyRelease(this.outcome,
      {this.ours = const [], this.external = const [], this.unknown = const [], this.reason = ''});

  static const nothing = SysProxyRelease('nothing');
  static const restored = SysProxyRelease('restored');

  /// nothing | restored | original | kept_external | conflict | unknown_owner
  /// | unresolved
  final String outcome;

  /// Registry values still holding MimoX's settings.
  final List<String> ours;

  /// Registry values another program (or the user) changed.
  final List<String> external;

  /// Registry values an old-format backup, or an unfinished takeover,
  /// cannot attribute to anyone.
  final List<String> unknown;

  /// Why the takeover is unresolved (as the core reports it).
  final String reason;

  bool get conflict => outcome == 'conflict';
  bool get unknownOwner => outcome == 'unknown_owner';
  bool get keptExternal => outcome == 'kept_external';

  /// A takeover that never completed (killed, or stopped and unable to take
  /// everything back): its receipt proves nothing, so the core restored
  /// nothing and kept it for the user's decision.
  bool get unresolved => outcome == 'unresolved';

  /// Nothing was written and only the user can settle it (repair).
  bool get needsDecision => conflict || unknownOwner || unresolved;

  static const _outcomes = {'nothing', 'restored', 'original', 'kept_external', 'conflict', 'unknown_owner', 'unresolved'};

  /// The receipt in the output of `mimox-core sysproxy restore|repair`
  /// (its JSON line), read once here. Output with no receipt, or one
  /// without a known outcome, proves nothing: [FormatException], never a
  /// default outcome.
  factory SysProxyRelease.parse(String output) {
    final line = const LineSplitter().convert(output).map((l) => l.trim()).where((l) => l.startsWith('{')).firstOrNull;
    if (line == null) throw FormatException('no system proxy receipt in the core output', output);
    final j = jsonDecode(line);
    final outcome = j is Map ? j['outcome'] : null;
    if (j is! Map || outcome is! String || !_outcomes.contains(outcome)) {
      throw FormatException('system proxy receipt without a known outcome', line);
    }
    List<String> names(Object? v) => [for (final f in (v is List ? v : const [])) '$f'];
    return SysProxyRelease(outcome,
        ours: names(j['ours']),
        external: names(j['external']),
        unknown: names(j['unknown']),
        reason: '${j['reason'] ?? ''}');
  }
}

/// Script override through the core sandbox (SPEC §3.11).
extension CoreScripts on CoreController {
  Future<({Map<String, Object?>? config, List<String> logs, String? error})> runScript(
      String js, Map<String, Object?> config, String profileName) async {
    final r = await call({'method': 'script', 'script': js, 'config': config, 'profileName': profileName});
    final cfg = r['config'];
    return (
      config: cfg is Map ? Map<String, Object?>.from(cfg) : null,
      logs: [for (final l in (r['logs'] as List? ?? const [])) '$l'],
      error: r['error'] as String?,
    );
  }

  /// Encrypts / decrypts a file with a passphrase (SPEC F-SET-8). Error text or null.
  Future<String?> seal(String inPath, String outPath, String passphrase, {bool open = false}) async {
    final r = await call({'method': open ? 'open' : 'seal', 'in': inPath, 'out': outPath, 'passphrase': passphrase});
    return r['error'] as String?;
  }
}

Map<String, Object?> decodeCallResponse(String text) => Map<String, Object?>.from(jsonDecode(text) as Map);
