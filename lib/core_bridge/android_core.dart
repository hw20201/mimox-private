import 'dart:convert';

import 'package:flutter/services.dart';

import 'core_controller.dart';
import 'mihomo_api.dart';

/// Talks to MainActivity.kt, which forwards to CoreVpnService in `:core`.
class AndroidCore extends CoreController {
  static const _method = MethodChannel('mimox/core');
  static const _events = EventChannel('mimox/core/state');

  /// Latest `:core` instance id and generation observed over the state stream (R6).
  String? hostInstanceId;
  int hostGeneration = 0;

  late final Stream<CoreStatus> _status = _events.receiveBroadcastStream().map((e) {
    final m = Map<String, dynamic>.from(e as Map);
    final state = switch (m['state']) {
      'STARTING' => CoreState.starting,
      'RUNNING' => CoreState.running,
      'STOPPING' => CoreState.stopping,
      'ERROR' => CoreState.error,
      _ => CoreState.idle,
    };
    hostInstanceId = m['instanceId'] as String?;
    hostGeneration = (m['generation'] as num?)?.toInt() ?? hostGeneration;
    final revoked = m['revoked'] == true;
    _running = state == CoreState.running && !revoked;
    return CoreStatus(
      state,
      error: m['error'] as String?,
      revoked: revoked,
      instanceId: hostInstanceId,
      generation: hostGeneration,
    );
  }).asBroadcastStream();

  bool _running = false;

  @override
  Stream<CoreStatus> get status => _status;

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
