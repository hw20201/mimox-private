import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../domain/deep_link.dart';

/// Receives `clash://` and `mimox://` deep links and single-instance window
/// activation signals from the native runners (SPEC F-IMP-7).
class DeepLinks {
  DeepLinks._();

  static final DeepLinks instance = DeepLinks._();

  static const _channel = MethodChannel('mimox/app');

  final _links = StreamController<DeepLinkImport>.broadcast();
  DeepLinkImport? _pending;
  Future<void> Function()? _onActivate;
  bool _initialized = false;

  /// Stream of incoming deep links (after any pending cold-start link).
  Stream<DeepLinkImport> get stream => _links.stream;

  /// Takes a buffered link that arrived before the UI subscribed.
  DeepLinkImport? takePending() {
    final p = _pending;
    _pending = null;
    return p;
  }

  /// Wires the native `mimox/app` channel and inspects [args] (desktop cold
  /// start). Safe to call once during startup.
  Future<void> init({
    List<String> args = const [],
    Future<void> Function()? onActivate,
  }) async {
    _onActivate = onActivate;
    for (final a in args) {
      if (isDeepLinkUrl(a)) {
        _dispatchRaw(a);
        break;
      }
    }
    if (_initialized) return;
    _initialized = true;
    if (!Platform.isAndroid && !Platform.isWindows) return;

    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'activate':
          await _onActivate?.call();
        case 'deepLink':
          await _onActivate?.call();
          final raw = call.arguments;
          if (raw is String) _dispatchRaw(raw);
      }
    });

    try {
      final initial = await _channel.invokeMethod<String>('takeInitialLink');
      if (initial != null && initial.isNotEmpty) {
        _dispatchRaw(initial);
      }
    } on MissingPluginException {
      // Tests or platforms without the native runner channel.
    } catch (_) {
      // Never block app startup on an invalid platform link.
    }
  }

  void _dispatchRaw(String raw) {
    final parsed = parseDeepLink(raw);
    if (parsed == null) return;
    if (_links.hasListener) {
      _links.add(parsed);
    } else {
      _pending = parsed;
    }
  }
}
