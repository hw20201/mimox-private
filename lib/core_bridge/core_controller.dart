import 'dart:convert';
import 'dart:io';

import 'backup_seal.dart';

import 'android_core.dart';
import 'desktop_core.dart';
import 'mihomo_api.dart';
import 'script_bridge.dart';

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
    this.congestion = 'cubic',
    this.traceId,
  });
  final int mtu;
  final String congestion;
  final bool ipv6;

  /// Android VPN options (设置 → VPN): apps may bind around the VPN; private
  /// ranges stay outside it; the VPN carries an HTTP proxy (0 = none).
  final bool allowBypass, bypassLan;
  final int httpProxyPort;
  final String configYaml;
  final AppMode appMode;
  final List<String> apps;

  /// Diagnostics correlation id for the connect timing trace (never part of
  /// the config or a behavior decision).
  final String? traceId;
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

  /// [traceId] only labels the diagnostics timing trace.
  Future<void> stop({String? traceId});

  /// Checks a config with the real mihomo parser (SPEC §3.9 ⑧). Error text or null.
  Future<String?> validate(String configYaml);

  /// Hot-reloads a running core through the managed layer (SPEC §3.9 ⑨).
  /// Error text or null. On failure the previous config keeps running.
  Future<String?> reload(String configYaml);

  bool get isRunning;

  /// Latest host receipt, including pending lifecycle states. Hosts with async
  /// stop must expose STOPPING until cleanup finishes; it is not a stop receipt.
  CoreStatus get currentStatus => CoreStatus(isRunning ? CoreState.running : CoreState.idle);

  /// Tools request (core/tools/call.go): script override, backup seal/open.
  /// Returns the decoded response; `error` is set on failure.
  Future<Map<String, Object?>> call(Map<String, Object?> request);

  /// JSON-RPC to an embedded core (Concord on Android). Returns the result
  /// object, or `{'error': …}` when the call failed. Platforms whose core is a
  /// separate process with its own controller answer through [endpoint] instead.
  Future<Map<String, Object?>> rpc(String method, [Map<String, Object?> params = const {}]) async =>
      {'error': 'rpc is not supported on this platform'};

  /// Null while the core is not running.
  Future<ControllerEndpoint?> endpoint();

  Future<List<InstalledApp>> listApps() async => const [];

  bool get supportsPerApp => false;

  bool get supportsSystemProxy => false;

  Future<void> setSystemProxy(bool enabled, {int port = 7890}) async {}

  /// Puts back a system proxy a crashed run left behind (SPEC §6.2).
  Future<void> restoreStaleSystemProxy() async {}

  /// True when the core is an embedded engine instead of the Go core: it has
  /// no Xray plugin (SPEC §6.4), no JS override sandbox (SPEC §3.11) and no
  /// offline proxy tests (they build proxies without a running core).
  Future<bool> isEmbedded() async => false;

  void dispose() {}
}

/// Script override through the core sandbox (SPEC §3.11).
extension CoreScripts on CoreController {
  Future<({Map<String, Object?>? config, List<String> logs, String? error})> runScript(
      String js, Map<String, Object?> config, String profileName) async {
    // The script sandbox ships next to the app (rust/mimox_script), so it works
    // with any core; the core's own engine is the fallback for builds without it.
    final bridge = ScriptBridge.instance;
    if (bridge != null) return ScriptBridge.run(js, config, profileName);
    final r = await call({'method': 'script', 'script': js, 'config': config, 'profileName': profileName});
    final cfg = r['config'];
    return (
      config: cfg is Map ? Map<String, Object?>.from(cfg) : null,
      logs: [for (final l in (r['logs'] as List? ?? const [])) '$l'],
      error: r['error'] as String?,
    );
  }

  /// Encrypts / decrypts a file with a passphrase (SPEC F-SET-8). Error text or null.
  ///
  /// Done in Dart with [BackupSeal] (the same format the Go core wrote), so it
  /// works with any core, the embedded Concord one included.
  Future<String?> seal(String inPath, String outPath, String passphrase, {bool open = false}) async {
    try {
      final data = await File(inPath).readAsBytes();
      final out = open ? BackupSeal.open(data, passphrase) : BackupSeal.seal(data, passphrase);
      await File(outPath).writeAsBytes(out, flush: true);
      return null;
    } on FormatException catch (e) {
      return e.message;
    } catch (e) {
      return '$e';
    }
  }
}

Map<String, Object?> decodeCallResponse(String text) => Map<String, Object?>.from(jsonDecode(text) as Map);
