import 'dart:convert';
import 'dart:io';

import '../app/runtime_facts.dart';
import 'android_core.dart';
import 'desktop_core.dart';
import 'mihomo_api.dart';

enum CoreState { idle, starting, running, stopping, error, unknown }

/// Explicit core lifecycle classification separating uninitialized/unknown from
/// confirmed stopped (F4-01).
enum CoreLifecycleState {
  uninitialized,
  confirmedStopped,
  starting,
  running,
  revoked,
  unknown,
}

class CoreStatus {
  const CoreStatus(
    this.state, {
    this.error,
    this.revoked = false,
    this.instanceId,
    this.generation,
    this.deploymentId,
    this.configHash,
    this.initialized = true,
  });
  final CoreState state;
  final String? error;

  /// True when the platform revoked VPN permission or the `:core` host died
  /// unexpectedly, requiring immediate SessionCoordinator generation fencing (P1-03).
  final bool revoked;
  final String? instanceId;
  final int? generation;
  final String? deploymentId;
  final String? configHash;
  final bool initialized;

  static const idle = CoreStatus(CoreState.idle);
  static const unknown = CoreStatus(CoreState.unknown, initialized: false);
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
    this.deploymentId,
    this.configHash,
    this.leaseId,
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
  final String? deploymentId;
  final String? configHash;
  final String? leaseId;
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

  /// Explicit lifecycle state distinguishing uninitialized/unknown from
  /// confirmed stopped (F4-01).
  CoreLifecycleState get lifecycleState =>
      isRunning ? CoreLifecycleState.running : CoreLifecycleState.confirmedStopped;

  /// Unique identity of the currently running core process/service instance,
  /// or null when idle or unavailable (P1-01 / P1-03 / P1-05).
  String? get instanceId => null;

  /// Authoritative host generation observed from the core service (F4-01).
  int get hostGeneration => 0;

  /// Active deployment identity reported by the running core (F4-01 / F4-07).
  String? get activeDeploymentId => null;

  /// Active config SHA-256 reported by the running core (F4-01 / F4-07).
  String? get activeConfigHash => null;

  /// Actively queries and initializes the core's authoritative runtime state
  /// BEFORE startup recovery makes any decision (F4-01).
  /// Never returns [CoreState.idle] when the core state is unknown or unbound.
  Future<CoreStatus> initializeState({Duration timeout = const Duration(seconds: 5)}) async {
    return isRunning
        ? CoreStatus(
            CoreState.running,
            instanceId: instanceId,
            generation: hostGeneration,
            deploymentId: activeDeploymentId,
            configHash: activeConfigHash,
          )
        : CoreStatus.idle;
  }

  /// Synchronizes the running core's advertised deployment identity, config
  /// digest, and optional lease ID on start, reload, or rollback — even when
  /// desktop TUN/proxify is disabled (F4-07).
  Future<void> syncDeploymentIdentity({
    required String deploymentId,
    required String configHash,
    String? leaseId,
  }) async {}

  /// Verifies that the currently running core instance is healthy and matches
  /// the expected identity, deployment ID, config digest, and generation
  /// (AUD-01 / AUD-06 / F4-07).
  Future<({bool healthy, String? error})> verifyHealth({
    String? expectedInstanceId,
    String? expectedDeploymentId,
    String? expectedConfigHash,
    int? expectedGeneration,
  }) async {
    if (!isRunning) return (healthy: false, error: 'core is not running');
    if (expectedInstanceId != null && expectedInstanceId.isNotEmpty) {
      if (instanceId == null || instanceId != expectedInstanceId) {
        return (healthy: false, error: 'core instance mismatch (expected $expectedInstanceId, got $instanceId)');
      }
    }
    if (expectedDeploymentId != null && expectedDeploymentId.isNotEmpty && activeDeploymentId != null) {
      if (activeDeploymentId != expectedDeploymentId) {
        return (
          healthy: false,
          error: 'core deployment mismatch (expected $expectedDeploymentId, got $activeDeploymentId)',
        );
      }
    }
    if (expectedConfigHash != null && expectedConfigHash.isNotEmpty && activeConfigHash != null) {
      if (activeConfigHash != expectedConfigHash) {
        return (healthy: false, error: 'core config hash mismatch');
      }
    }
    if (expectedGeneration != null && expectedGeneration > 0 && hostGeneration > 0 && hostGeneration < expectedGeneration) {
      return (healthy: false, error: 'core generation stale ($hostGeneration < $expectedGeneration)');
    }
    return (healthy: true, error: null);
  }

  /// Tools request (core/tools/call.go): script override, backup seal/open.
  /// Returns the decoded response; `error` is set on failure.
  Future<Map<String, Object?>> call(Map<String, Object?> request);

  /// Null while the core is not running.
  Future<ControllerEndpoint?> endpoint();

  Future<List<InstalledApp>> listApps() async => const [];

  bool get supportsPerApp => false;

  bool get supportsSystemProxy => false;

  Future<void> setSystemProxy(bool enabled, {int port = 7890}) async {}

  /// Detailed system proxy mutation returning ownership/conflict report (R3).
  Future<SystemProxyResult> setSystemProxyDetailed(bool enabled, {int port = 7890, bool force = false}) async {
    await setSystemProxy(enabled, port: port);
    return enabled ? SystemProxyResult.applied : SystemProxyResult.noop;
  }

  /// Puts back a system proxy a crashed run left behind (SPEC §6.2).
  Future<void> restoreStaleSystemProxy() async {}

  /// Startup reconciliation of any leftover system proxy receipt (R3).
  Future<SystemProxyResult> restoreStaleSystemProxyDetailed({bool force = false}) async {
    await restoreStaleSystemProxy();
    return SystemProxyResult.noop;
  }

  /// Read-only inspection of current OS system proxy ownership state (P1-01 / P1-02).
  Future<SystemProxyResult> inspectSystemProxy() async => SystemProxyResult.noop;

  void dispose() {}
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
