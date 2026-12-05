import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

/// The override-script sandbox (SPEC §3.11) as its own native library.
///
/// It is built from `rust/mimox_script` and shipped next to the app instead of
/// living inside the core, so a core update never touches it. The Go core used
/// goja for the same job; this is QuickJS with the same sandbox: `console.*`
/// only, one second, 16 MB of output.
typedef ScriptOutcome = ({Map<String, Object?>? config, List<String> logs, String? error});

typedef _EvalNative = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _Eval = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _Free = void Function(Pointer<Utf8>);

class ScriptBridge {
  ScriptBridge._(this._eval, this._free);

  final _Eval _eval;
  final _Free _free;

  static ScriptBridge? _instance;
  static bool _tried = false;

  /// The bridge, or null when this build has no `libmimox_script`.
  static ScriptBridge? get instance {
    if (!_tried) {
      _tried = true;
      _instance = _load();
    }
    return _instance;
  }

  static ScriptBridge? _load() {
    for (final name in _candidates) {
      try {
        final lib = DynamicLibrary.open(name);
        return ScriptBridge._(
          lib.lookupFunction<_EvalNative, _Eval>('mimox_script_eval'),
          lib.lookupFunction<_FreeNative, _Free>('mimox_script_free'),
        );
      } catch (_) {
        // Next candidate: the library is optional, the core may still run scripts.
      }
    }
    return null;
  }

  static Iterable<String> get _candidates sync* {
    final override = Platform.environment['MIMOX_SCRIPT_LIB'];
    if (override != null && override.isNotEmpty) yield override;
    if (Platform.isAndroid) {
      yield 'libmimox_script.so';
    } else if (Platform.isWindows) {
      yield 'mimox_script.dll';
    } else if (Platform.isMacOS) {
      yield 'libmimox_script.dylib';
    } else {
      yield 'libmimox_script.so';
    }
  }

  /// Runs `main(config, profileName)` off the UI isolate (the script may take
  /// up to a second).
  static Future<ScriptOutcome> run(String script, Map<String, Object?> config, String profileName) {
    final json = jsonEncode(config);
    return Isolate.run(() => instance!._evalSync(script, json, profileName));
  }

  ScriptOutcome _evalSync(String script, String config, String profile) {
    final s = script.toNativeUtf8();
    final c = config.toNativeUtf8();
    final p = profile.toNativeUtf8();
    try {
      final out = _eval(s, c, p);
      if (out == nullptr) return (config: null, logs: const <String>[], error: 'script failed');
      try {
        final m = jsonDecode(out.toDartString());
        if (m is! Map) return (config: null, logs: const <String>[], error: 'script failed');
        final cfg = m['config'];
        return (
          config: cfg is String ? (jsonDecode(cfg) as Map).cast<String, Object?>() : null,
          logs: [for (final l in (m['logs'] as List? ?? const [])) '$l'],
          error: m['error'] as String?,
        );
      } finally {
        _free(out);
      }
    } finally {
      malloc.free(s);
      malloc.free(c);
      malloc.free(p);
    }
  }
}
