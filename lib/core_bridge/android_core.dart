import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'core_controller.dart';
import 'mihomo_api.dart';

/// Talks to MainActivity.kt, which forwards to CoreVpnService in `:core`.
class AndroidCore extends CoreController {
  static const _method = MethodChannel('mimox/core');
  static const _events = EventChannel('mimox/core/state');

  /// Latest `:core` instance id, generation, and deployment identity observed
  /// from an authoritative initial snapshot or state stream (R6 / F4-01).
  String? hostInstanceId;
  int _hostGeneration = 0;
  String? hostDeploymentId;
  String? hostConfigHash;
  CoreLifecycleState _lifecycleState = CoreLifecycleState.uninitialized;
  CoreStatus _latestStatus = CoreStatus.unknown;
  bool _running = false;

  /// Applies an incoming native state map while enforcing monotonic generation
  /// ordering so out-of-order EventChannel packets never clobber a newer state
  /// or initial snapshot (F4-01-C). Returns null when an obsolete event is dropped.
  CoreStatus? _applyStateMap(Map<String, dynamic> m, {required bool isSnapshot}) {
    final rawState = m['state'] as String?;
    final initialized = m['initialized'] != false;
    final incomingInstance = m['instanceId'] as String?;
    final incomingGen = (m['generation'] as num?)?.toInt();
    final revoked = m['revoked'] == true;
    final error = m['error'] as String?;
    final depId = m['deploymentId'] as String?;
    final cfgHash = m['configHash'] as String?;

    if (!initialized || rawState == null || rawState == 'UNKNOWN') {
      if (isSnapshot || _lifecycleState == CoreLifecycleState.uninitialized) {
        _lifecycleState = CoreLifecycleState.unknown;
        _running = false;
        _latestStatus = CoreStatus(
          CoreState.unknown,
          error: error ?? 'core state unknown',
          initialized: false,
        );
        return _latestStatus;
      }
      return null;
    }

    // F4-01-C: Out-of-order generation guard.
    if (incomingGen != null && _hostGeneration > 0) {
      final sameInstance = incomingInstance == null ||
          hostInstanceId == null ||
          incomingInstance == hostInstanceId;
      if (sameInstance && incomingGen < _hostGeneration) {
        return null;
      }
    }

    final state = switch (rawState) {
      'STARTING' => CoreState.starting,
      'RUNNING' => CoreState.running,
      'STOPPING' => CoreState.stopping,
      'ERROR' => CoreState.error,
      'IDLE' => CoreState.idle,
      _ => CoreState.unknown,
    };
    if (state == CoreState.unknown) {
      _lifecycleState = CoreLifecycleState.unknown;
      _running = false;
      _latestStatus = CoreStatus(CoreState.unknown, error: error ?? 'unrecognized state: $rawState', initialized: false);
      return _latestStatus;
    }

    if (incomingInstance != null && incomingInstance.isNotEmpty) {
      hostInstanceId = incomingInstance;
    }
    if (incomingGen != null) {
      _hostGeneration = incomingGen;
    }
    if (state == CoreState.running && !revoked) {
      hostDeploymentId = isSnapshot ? depId : (depId ?? hostDeploymentId);
      hostConfigHash = isSnapshot ? cfgHash : (cfgHash ?? hostConfigHash);
    } else if (state == CoreState.idle || revoked) {
      hostDeploymentId = null;
      hostConfigHash = null;
    }

    _running = state == CoreState.running && !revoked;
    _lifecycleState = revoked
        ? CoreLifecycleState.revoked
        : switch (state) {
            CoreState.running => CoreLifecycleState.running,
            CoreState.starting => CoreLifecycleState.starting,
            CoreState.idle => CoreLifecycleState.confirmedStopped,
            CoreState.stopping => CoreLifecycleState.unknown,
            CoreState.error => CoreLifecycleState.confirmedStopped,
            CoreState.unknown => CoreLifecycleState.unknown,
          };

    _latestStatus = CoreStatus(
      state,
      error: error,
      revoked: revoked,
      instanceId: hostInstanceId,
      generation: _hostGeneration,
      deploymentId: hostDeploymentId,
      configHash: hostConfigHash,
      initialized: true,
    );
    return _latestStatus;
  }

  late final Stream<CoreStatus> _status = _events
      .receiveBroadcastStream()
      .map((e) => _applyStateMap(Map<String, dynamic>.from(e as Map), isSnapshot: false))
      .where((s) => s != null)
      .cast<CoreStatus>()
      .asBroadcastStream();

  @override
  Stream<CoreStatus> get status => _status;

  @override
  CoreLifecycleState get lifecycleState => _lifecycleState;

  @override
  int get hostGeneration => _hostGeneration;

  @override
  String? get activeDeploymentId => hostDeploymentId;

  @override
  String? get activeConfigHash => hostConfigHash;

  CoreStatus get latestStatus => _latestStatus;

  /// Explicitly queries the native `:core` service for an authoritative initial
  /// state snapshot before startup recovery makes any decision (F4-01).
  /// Timeouts, unbound services, or channel failures return [CoreState.unknown]
  /// and are NEVER interpreted as confirmed [CoreState.idle].
  @override
  Future<CoreStatus> initializeState({Duration timeout = const Duration(seconds: 5)}) async {
    try {
      final raw = await _method
          .invokeMapMethod<String, dynamic>('getInitialState', {'timeoutMs': timeout.inMilliseconds})
          .timeout(timeout);
      if (raw == null) {
        _lifecycleState = CoreLifecycleState.unknown;
        _running = false;
        _latestStatus = const CoreStatus(
          CoreState.unknown,
          error: 'native initial core state returned null',
          initialized: false,
        );
        return _latestStatus;
      }
      final applied = _applyStateMap(Map<String, dynamic>.from(raw), isSnapshot: true);
      return applied ?? _latestStatus;
    } on TimeoutException {
      _lifecycleState = CoreLifecycleState.unknown;
      _running = false;
      _latestStatus = const CoreStatus(
        CoreState.unknown,
        error: 'initial core state query timed out',
        initialized: false,
      );
      return _latestStatus;
    } on PlatformException catch (e) {
      _lifecycleState = CoreLifecycleState.unknown;
      _running = false;
      _latestStatus = CoreStatus(
        CoreState.unknown,
        error: 'initial core state query failed: ${e.message ?? e.code}',
        initialized: false,
      );
      return _latestStatus;
    } on MissingPluginException catch (e) {
      _lifecycleState = CoreLifecycleState.unknown;
      _running = false;
      _latestStatus = CoreStatus(
        CoreState.unknown,
        error: 'initial core state channel unavailable: $e',
        initialized: false,
      );
      return _latestStatus;
    }
  }

  @override
  Future<bool> start(StartRequest req) async {
    final ok = await _method.invokeMethod<bool>('start', {
      'config': req.configYaml,
      'appMode': req.appMode.name.toUpperCase(),
      'apps': req.apps,
      'mtu': req.mtu,
      'ipv6': req.ipv6,
      'allowBypass': req.allowBypass,
      'bypassLan': req.bypassLan,
      'httpPort': req.httpProxyPort,
      if (req.deploymentId != null) 'deploymentId': req.deploymentId,
      if (req.configHash != null) 'configHash': req.configHash,
    });
    return ok ?? false;
  }

  @override
  Future<void> stop() async {
    final err = await _method.invokeMethod<Object?>('stop');
    if (err is String && err.isNotEmpty) {
      throw StateError('Android core stop failed: $err');
    }
    _running = false;
    _lifecycleState = CoreLifecycleState.confirmedStopped;
    hostDeploymentId = null;
    hostConfigHash = null;
  }

  @override
  Future<String?> validate(String configYaml) =>
      _method.invokeMethod<String>('validate', {'config': configYaml});

  @override
  Future<String?> reload(String configYaml) => _method.invokeMethod<String>('reload', {'config': configYaml});

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async {
    try {
      final text = await _method.invokeMethod<String>('call', {'request': jsonEncode(request)});
      return decodeCallResponse(text ?? '{"error":"no response"}');
    } on PlatformException catch (e) {
      return {'error': e.message ?? e.code};
    }
  }

  @override
  Future<void> syncDeploymentIdentity({
    required String deploymentId,
    required String configHash,
    String? leaseId,
  }) async {
    if (!_running) return;
    try {
      final err = await _method.invokeMethod<Object?>('updateDeploymentIdentity', {
        'deploymentId': deploymentId,
        'configHash': configHash,
      });
      if (err == null) {
        hostDeploymentId = deploymentId;
        hostConfigHash = configHash;
      }
    } on MissingPluginException {
      // Test or older stub without updateDeploymentIdentity channel method.
    }
  }

  /// Actively queries `:core` over [initializeState] and strictly verifies
  /// running state, instanceId, deploymentId, configHash, and generation (F4-07).
  /// Never returns healthy when any requested identity field is missing or mismatched.
  @override
  Future<({bool healthy, String? error})> verifyHealth({
    String? expectedInstanceId,
    String? expectedDeploymentId,
    String? expectedConfigHash,
    int? expectedGeneration,
  }) async {
    final st = await initializeState(timeout: const Duration(seconds: 3));
    if (!st.initialized || st.state != CoreState.running || st.revoked) {
      return (
        healthy: false,
        error: st.error ?? 'android core not confirmed running (state=${st.state.name}, revoked=${st.revoked})',
      );
    }
    if (expectedInstanceId != null && expectedInstanceId.isNotEmpty) {
      if (st.instanceId == null || st.instanceId!.isEmpty || st.instanceId != expectedInstanceId) {
        return (
          healthy: false,
          error: 'android core instance mismatch (expected $expectedInstanceId, got ${st.instanceId})',
        );
      }
    }
    if (expectedDeploymentId != null && expectedDeploymentId.isNotEmpty) {
      if (st.deploymentId == null || st.deploymentId!.isEmpty || st.deploymentId != expectedDeploymentId) {
        return (
          healthy: false,
          error: 'android core deployment mismatch (expected $expectedDeploymentId, got ${st.deploymentId})',
        );
      }
    }
    if (expectedConfigHash != null && expectedConfigHash.isNotEmpty) {
      if (st.configHash == null || st.configHash!.isEmpty || st.configHash != expectedConfigHash) {
        return (
          healthy: false,
          error: 'android core config hash mismatch (expected $expectedConfigHash, got ${st.configHash})',
        );
      }
    }
    if (expectedGeneration != null && expectedGeneration > 0) {
      if (st.generation == null || st.generation! < expectedGeneration) {
        return (
          healthy: false,
          error: 'android core generation stale (expected >= $expectedGeneration, got ${st.generation})',
        );
      }
    }
    return (healthy: true, error: null);
  }

  @override
  bool get isRunning => _running;

  @override
  String? get instanceId => hostInstanceId;

  @override
  Future<ControllerEndpoint?> endpoint() async {
    if (!_running) return null;
    final m = await _method.invokeMapMethod<String, dynamic>('controller');
    final path = m?['unixSocket'] as String?;
    return path == null ? null : UnixEndpoint(path);
  }

  @override
  bool get supportsPerApp => true;

  /// Invalidates cached native VPN config/options so tile/boot never start a
  /// stale pre-restore snapshot. Fail-closed (AUD-03): throws if deletion or
  /// verification fails.
  Future<void> clearSnapshot() async {
    final ok = await _method.invokeMethod<bool>('clearSnapshot');
    if (ok == false) {
      throw StateError('Android snapshot clear returned false');
    }
  }

  /// Activates or releases the cross-process restore barrier on Android so
  /// BootReceiver, CoreTileService, notification card, and ACTION_START stay
  /// blocked during backup restore (R6 / DATA-07 / AUD-03). Fail-closed: throws
  /// on write/clear/verification failure!
  Future<void> setRestoreBarrier(bool active) async {
    final ok = await _method.invokeMethod<bool>('setRestoreBarrier', {'active': active});
    if (ok == false) {
      throw StateError('Android restore barrier update ($active) returned false');
    }
  }

  /// The notification card's ◀ ▶ cycle through [nodes] of [group] (null:
  /// no buttons). Read by the VPN process, so it works with the app closed.
  Future<void> setCard(
    String? group,
    List<String> nodes, {
    int profileId = -1,
    int version = 0,
    List<int> nodeIds = const [],
  }) =>
      _method.invokeMethod('setCard', {
        'profileId': profileId,
        'version': version,
        'group': group,
        'nodes': nodes,
        'nodeIds': nodeIds,
      }).catchError((_) => null);

  /// Notification card style: `'native'` (standard control card without
  /// hijacking the media player), `'media'` (MediaStyle player slot), or
  /// `'plain'` (minimal speed-only notification).
  Future<String> cardMode() async => await _method.invokeMethod<String>('cardMode') ?? 'native';
  Future<void> setCardMode(String mode) => _method.invokeMethod('setCardMode', {'mode': mode});

  /// Opens the system notification channel settings for MimoX's control card
  /// so users on HyperOS / ColorOS / OriginOS / HarmonyOS can disable folding.
  Future<bool> openNotificationSettings() async =>
      await _method.invokeMethod<bool>('openNotificationSettings') ?? false;

  /// Legacy alias kept for compatibility.
  Future<bool> mediaCard() async => await _method.invokeMethod<bool>('mediaCard') ?? false;
  Future<void> setMediaCard(bool on) => _method.invokeMethod('setMediaCard', {'on': on});

  /// Reads the pending notification-card pick without deleting it yet.
  Future<({int profileId, int version, String group, String node, int? nodeId, int seq})?> peekCardPick() async {
    final m = await _method.invokeMapMethod<String, Object?>('peekCardPick').catchError((_) => null);
    final g = m?['group'], n = m?['node'];
    if (g is! String || n is! String || g.isEmpty || n.isEmpty) return null;
    final pid = (m?['profileId'] as num?)?.toInt() ?? -1;
    final ver = (m?['version'] as num?)?.toInt() ?? 0;
    final nid = (m?['nodeId'] as num?)?.toInt();
    final seq = (m?['seq'] as num?)?.toInt() ?? 0;
    return (profileId: pid, version: ver, group: g, node: n, nodeId: nid, seq: seq);
  }

  /// Clears a processed notification-card pick (matching [seq], or any pick
  /// when [seq] is null after a newer in-app selection).
  Future<void> ackCardPick(int? seq) =>
      _method.invokeMethod('ackCardPick', {'seq': seq}).catchError((_) => null);

  /// 开机自动连接 (a flag the boot receiver reads).
  Future<bool> bootConnect() async => await _method.invokeMethod<bool>('bootConnect') ?? false;
  Future<void> setBootConnect(bool on) => _method.invokeMethod('setBootConnect', {'on': on});

  /// Asks Android 13+ to add the MimoX switch tile to quick settings: "added",
  /// "already", "declined" or "manual" (older Android, or a vendor system that
  /// ignores the request).
  Future<String> requestTile() async => await _method.invokeMethod<String>('requestTile') ?? 'manual';

  /// Asks Android 13+ to add the node-switcher tile ("切换节点") to quick settings.
  Future<String> requestNodeTile() async => await _method.invokeMethod<String>('requestNodeTile') ?? 'manual';

  /// Whether the tiles were added (each tile says so once it shows), the
  /// vendor family (xiaomi | oppo | vivo | huawei | samsung | other) and the SDK.
  Future<({bool added, bool nodeAdded, String brand, int sdk})> tileInfo() async {
    final m = await _method.invokeMapMethod<String, Object?>('tileInfo') ?? const {};
    return (
      added: m['added'] == true,
      nodeAdded: m['nodeAdded'] == true,
      brand: (m['brand'] as String?) ?? 'other',
      sdk: (m['sdk'] as int?) ?? 0,
    );
  }

  /// The vendor's auto-start page (or the app's settings page).
  Future<bool> openAutostart() async => await _method.invokeMethod<bool>('openAutostart') ?? false;

  /// The system VPN settings (always-on VPN, block connections without VPN).
  Future<void> openVpnSettings() => _method.invokeMethod('vpnSettings');

  /// Android lightweight mode: cleanly unbinds and exits the Flutter UI
  /// process while keeping the foreground VPN service running in `:core`.
  Future<bool> exitUiKeepCore() async =>
      await _method.invokeMethod<bool>('exitUiKeepCore').catchError((_) => false) ?? false;

  final _icons = <String, Future<Uint8List?>>{};

  /// An app's icon (PNG), cached.
  Future<Uint8List?> appIcon(String package) =>
      _icons[package] ??= _method.invokeMethod<Uint8List>('appIcon', {'package': package}).catchError((_) => null);

  @override
  Future<List<InstalledApp>> listApps() async {
    final list = await _method.invokeListMethod<Map>('listApps') ?? const [];
    return [
      for (final m in list)
        InstalledApp(m['package'] as String, m['label'] as String, m['system'] as bool),
    ];
  }
}
