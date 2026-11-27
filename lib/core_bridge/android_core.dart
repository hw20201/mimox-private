import 'dart:convert';

import 'package:flutter/services.dart';

import 'core_controller.dart';
import 'mihomo_api.dart';

/// Talks to MainActivity.kt, which forwards to CoreVpnService in `:core`.
class AndroidCore extends CoreController {
  static const _method = MethodChannel('mimox/core');
  static const _events = EventChannel('mimox/core/state');

  late final Stream<CoreStatus> _status = _events.receiveBroadcastStream().map((e) {
    final m = Map<String, dynamic>.from(e as Map);
    final state = switch (m['state']) {
      'STARTING' => CoreState.starting,
      'RUNNING' => CoreState.running,
      'STOPPING' => CoreState.stopping,
      'ERROR' => CoreState.error,
      _ => CoreState.idle,
    };
    _running = state == CoreState.running;
    return CoreStatus(state, error: m['error'] as String?);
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
    });
    return ok ?? false;
  }

  @override
  Future<void> stop() => _method.invokeMethod('stop');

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
  Future<ControllerEndpoint?> endpoint() async {
    if (!_running) return null;
    final m = await _method.invokeMapMethod<String, dynamic>('controller');
    final path = m?['unixSocket'] as String?;
    return path == null ? null : UnixEndpoint(path);
  }

  @override
  bool get supportsPerApp => true;

  @override
  Future<List<InstalledApp>> listApps() async {
    final list = await _method.invokeListMethod<Map>('listApps') ?? const [];
    return [
      for (final m in list)
        InstalledApp(m['package'] as String, m['label'] as String, m['system'] as bool),
    ];
  }
}
