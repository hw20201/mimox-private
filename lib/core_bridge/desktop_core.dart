import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../app/demo.dart';
import '../l10n/l10n.dart';
import 'core_controller.dart';
import 'mihomo_api.dart';

/// Windows (M0 probe): runs `mimox-core.exe run` as a child process and talks
/// to it over loopback TCP + secret (SPEC §6.2). System proxy goes through
/// `mimox-core sysproxy`, which keeps a backup so it can always be restored.
class DesktopCore extends CoreController {
  /// [startProcess], [dir] and the waits are for tests: a fake process,
  /// a temporary data directory, short waits.
  DesktopCore({
    Future<Process> Function(String exe, List<String> args)? startProcess,
    Future<Directory> Function()? dir,
    this.exitWait = const Duration(seconds: 5),
    this.killWait = const Duration(seconds: 3),
  })  : _startProcess = startProcess ?? Process.start,
        _dir = dir ?? _dataDir;

  final Future<Process> Function(String exe, List<String> args) _startProcess;
  final Future<Directory> Function() _dir;

  /// How long a graceful stop (stdin closed) may take before the kill, and
  /// how long the kill may take to show the exit.
  final Duration exitWait, killWait;

  final _status = StreamController<CoreStatus>.broadcast();
  CoreStatus _last = CoreStatus.idle;

  /// The core process, held until its exit is seen: a stop that could not
  /// see it keeps the handle, so a retry ends the same process and its late
  /// exit still counts as the evidence.
  Process? _proc;

  /// [_proc] was asked to end and its exit is not seen yet.
  bool _ending = false;

  /// A wait for [_proc]'s exit gave up: it may still run.
  bool _unconfirmed = false;
  TcpEndpoint? _endpoint;
  // Replies to stdin commands ("RELOADED" / "ERROR ..."), in order.
  /// Reloads waiting for their reply, by request id (review 0.7.5 #9).
  final _replies = <int, Completer<String?>>{};
  var _nextReload = 0;

  @override
  Stream<CoreStatus> get status async* {
    yield _last;
    yield* _status.stream;
  }

  void _emit(CoreStatus s) {
    _last = s;
    // A process killed by dispose exits after the stream closed.
    if (!_status.isClosed) _status.add(s);
  }

  static Future<Directory> dataDir() => _dataDir();

  static Future<Directory> _dataDir() async {
    // The demo keeps its core files apart from the user's own MimoX.
    final base = demoMode ? '${Directory.systemTemp.path}${Platform.pathSeparator}mimox-demo-core' : (Platform.environment['APPDATA'] ?? Directory.systemTemp.path);
    final d = Directory('$base${Platform.pathSeparator}MimoX');
    await d.create(recursive: true);
    return d;
  }

  /// Next to the app executable when bundled; MIMOX_CORE overrides for dev.
  static String coreExe() => _coreExe();

  static String _coreExe() {
    final env = Platform.environment['MIMOX_CORE'];
    if (env != null && env.isNotEmpty) return env;
    final dir = File(Platform.resolvedExecutable).parent.path;
    return '$dir${Platform.pathSeparator}mimox-core.exe';
  }

  static String _randomSecret() {
    final r = Random.secure();
    return List.generate(24, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  @override
  Future<bool> start(StartRequest req) async {
    // A process whose exit is not confirmed may still hold the ports: it is
    // ended first, and nothing new starts while it may run (this throws).
    await stop();
    _emit(const CoreStatus(CoreState.starting));
    try {
      final dir = await _dir();
      final sep = Platform.pathSeparator;
      final home = Directory('${dir.path}${sep}mihomo');
      await home.create(recursive: true);
      final cfg = File('${dir.path}${sep}config.yaml');
      await cfg.writeAsString(req.configYaml);

      final secret = _randomSecret();
      final proc = await _startProcess(_coreExe(), [
        'run', '-home', home.path, '-config', cfg.path, '-controller', '127.0.0.1:0', '-secret', secret,
      ]);
      _proc = proc;

      final ready = Completer<String>();
      final stdoutDone = Completer<void>();
      final stderrTail = <String>[];
      proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
        (line) {
          if (!ready.isCompleted) {
            if (line.startsWith('READY ')) ready.complete(line.substring(6).trim());
            if (line.startsWith('ERROR ')) ready.completeError(line.substring(6));
            return;
          }
          // "RELOADED#<id>" / "ERROR#<id> <msg>": only that request.
          final ok = RegExp(r'^RELOADED#(\d+)$').firstMatch(line);
          final bad = RegExp(r'^ERROR#(\d+) ?(.*)$').firstMatch(line);
          final id = int.tryParse((ok ?? bad)?.group(1) ?? '');
          if (id == null) return;
          _replies.remove(id)?.complete(bad?.group(2));
        },
        onDone: () {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
        onError: (_) {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
      );
      proc.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        stderrTail.add(line);
        if (stderrTail.length > 20) stderrTail.removeAt(0);
      });
      var started = false;
      // The one place the handle is let go: the process is seen to exit.
      unawaited(proc.exitCode.then((code) async {
        if (!started && !ready.isCompleted) {
          // Wait briefly for stdout to flush a final `ERROR ...` line written
          // right before exit so structured failure codes are not lost.
          await stdoutDone.future.timeout(const Duration(milliseconds: 200), onTimeout: () {});
        }
        if (!identical(_proc, proc)) return;
        final asked = _ending;
        _proc = null;
        _ending = false;
        _unconfirmed = false;
        _endpoint = null;
        if (!ready.isCompleted) ready.completeError('core exited with code $code');
        // Reloads still waiting belong to this process: answer them now, so
        // the next process's first reply is not taken by one of them
        // (review 0.7.5 #9).
        for (final c in _replies.values) {
          if (!c.isCompleted) c.complete('core exited');
        }
        _replies.clear();
        if (started) {
          // Asked to end (a stop, a kill): stopped as asked, whatever the code.
          _emit(code == 0 || asked ? CoreStatus.idle : CoreStatus(CoreState.error, error: 'core exited with code $code'));
        } else if (asked) {
          // READY failed and _end killed the process; exit is now confirmed.
          _emit(CoreStatus.idle);
        }
        // Otherwise the process exited before READY: start()'s catch block
        // emits CoreStatus(CoreState.error, error: why) with the structured
        // ERROR line instead of racing with a generic exit-code error.
      }));

      final addr = await ready.future.timeout(const Duration(seconds: 15));
      if (!identical(_proc, proc)) throw StateError('core exited before ready');
      started = true;
      final i = addr.lastIndexOf(':');
      _endpoint = TcpEndpoint(addr.substring(0, i), int.parse(addr.substring(i + 1)), secret);
      _emit(const CoreStatus(CoreState.running));
      return true;
    } catch (e) {
      final why = '$e';
      // Not READY: while the process is still held, report stopping (with the
      // start failure reason) until the same exit listener sees it exit.
      if (_proc case final p?) {
        _endpoint = null;
        _emit(CoreStatus(CoreState.stopping, error: why));
        try {
          await _end(p, graceful: false);
        } catch (_) {
          // Reported by _end; the handle stays for the next stop.
        }
      } else {
        _emit(CoreStatus(CoreState.error, error: why));
      }
      return true;
    }
  }

  @override
  Future<void> stop() async {
    final p = _proc;
    if (p == null) return;
    final retry = _ending;
    // Actively waiting for the same process to exit again: _end sets
    // _unconfirmed back to true if this wait also times out.
    _unconfirmed = false;
    _emit(const CoreStatus(CoreState.stopping));
    if (!retry) {
      _endpoint = null;
      for (final c in _replies.values) {
        if (!c.isCompleted) c.complete('core stopped');
      }
      _replies.clear();
    }
    // Closing stdin is the graceful stop signal (see cmd/mimox-core); a
    // retry goes straight to the kill.
    await _end(p, graceful: !retry);
  }

  /// Ends [p] and waits to see it exit (the exit listener in [start] then
  /// lets the handle go and reports idle). Throws while the exit is not
  /// seen; [p] stays held, so the next [stop] or [start] tries again.
  Future<void> _end(Process p, {required bool graceful}) async {
    _ending = true;
    if (graceful) {
      try {
        await p.stdin.close();
      } catch (_) {
        // A closed pipe: the kill below decides.
      }
      if (await _exitSeen(p, exitWait)) return;
    }
    p.kill();
    if (await _exitSeen(p, killWait)) return;
    _unconfirmed = true;
    final why = tr('内核没有确认退出');
    _emit(CoreStatus(CoreState.error, error: why));
    throw StateError(why);
  }

  static Future<bool> _exitSeen(Process p, Duration wait) =>
      p.exitCode.then((_) => true).timeout(wait, onTimeout: () => false);

  @override
  Future<ControllerEndpoint?> endpoint() async => _endpoint;

  @override
  bool get isRunning => _proc != null && _endpoint != null;

  @override
  bool get exitUnconfirmed => _proc != null && _unconfirmed;

  var _candSeq = 0;

  Future<File> _candidate(String yaml) async {
    final f = File('${(await _dataDir()).path}${Platform.pathSeparator}candidate-${++_candSeq}.yaml');
    await f.writeAsString(yaml);
    return f;
  }

  @override
  Future<String?> validate(String configYaml) async {
    final dir = await _dataDir();
    final f = await _candidate(configYaml);
    try {
      final r = await Process.run(
        _coreExe(),
        ['validate', '-home', '${dir.path}${Platform.pathSeparator}mihomo', '-config', f.path],
        stdoutEncoding: utf8,
      );
      final out = '${r.stdout}'.trim();
      return out == 'OK' ? null : out.replaceFirst(RegExp(r'^ERROR '), '');
    } finally {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) => desktopCall(_coreExe(), request);

  @override
  Future<String?> reload(String configYaml) async {
    final p = _proc;
    if (p == null) return 'core is not running';
    final f = await _candidate(configYaml);
    try {
      final c = Completer<String?>();
      final id = ++_nextReload;
      _replies[id] = c;
      p.stdin.writeln('RELOAD#$id ${f.path}');
      final err = await c.future.timeout(const Duration(seconds: 15), onTimeout: () {
        // Forgotten: its late reply (by id) is then ignored.
        _replies.remove(id);
        return 'core did not answer the reload';
      });
      if (err == null) {
        await f.copy('${(await _dataDir()).path}${Platform.pathSeparator}config.yaml');
      }
      return err;
    } finally {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  @override
  bool get supportsSystemProxy => true;

  @override
  Future<void> setSystemProxy(bool enabled, {int port = 7890}) async {
    if (demoMode) return; // the demo never touches the system proxy
    final dir = await _dataDir();
    final backup = '${dir.path}${Platform.pathSeparator}sysproxy.backup.json';
    final args = enabled
        ? ['sysproxy', 'set', '-server', '127.0.0.1:$port', '-backup', backup]
        : ['sysproxy', 'restore', '-backup', backup];
    final r = await Process.run(_coreExe(), args);
    if (r.exitCode != 0) {
      throw Exception('sysproxy failed: ${r.stdout}${r.stderr}'.trim());
    }
  }

  @override
  Future<SysProxyRelease> releaseSystemProxy() => _sysproxyResult(['restore']);

  @override
  Future<SysProxyRelease> repairSystemProxy({required bool restoreOriginal}) =>
      _sysproxyResult(['repair', '-mode', restoreOriginal ? 'original' : 'keep']);

  /// Crash recovery (SPEC §6.2): a receipt left behind means the last run
  /// did not give the system proxy back.
  @override
  Future<SysProxyRelease> restoreStaleSystemProxy() => releaseSystemProxy();

  @override
  Future<SysProxyObservation?> observeSystemProxy() async {
    if (demoMode) return null;
    final dir = await _dataDir();
    final backup = '${dir.path}${Platform.pathSeparator}sysproxy.backup.json';
    final r = await Process.run(_coreExe(), ['sysproxy', 'observe', '-backup', backup]);
    if (r.exitCode != 0) return SysProxyObservation.unreadable('${r.stdout}${r.stderr}'.trim());
    for (final line in const LineSplitter().convert('${r.stdout}')) {
      final t = line.trim();
      if (t.startsWith('{')) return SysProxyObservation.fromJson(Map<String, Object?>.from(jsonDecode(t) as Map));
    }
    return const SysProxyObservation.unreadable('no observation in the output');
  }

  Future<SysProxyRelease> _sysproxyResult(List<String> cmd) async {
    if (demoMode) return SysProxyRelease.nothing;
    final dir = await _dataDir();
    final backup = '${dir.path}${Platform.pathSeparator}sysproxy.backup.json';
    final r = await Process.run(_coreExe(), ['sysproxy', ...cmd, '-backup', backup]);
    if (r.exitCode != 0) {
      throw Exception('sysproxy failed: ${r.stdout}${r.stderr}'.trim());
    }
    return SysProxyRelease.parse('${r.stdout}');
  }

  @override
  void dispose() {
    _proc?.kill();
    _status.close();
  }
}

/// Runs `mimox-core call` with request / response files (also used by tests).
Future<Map<String, Object?>> desktopCall(String coreExe, Map<String, Object?> request) async {
  final dir = await Directory.systemTemp.createTemp('mimox-call');
  try {
    final sep = Platform.pathSeparator;
    final inF = File('${dir.path}${sep}in.json');
    final outF = File('${dir.path}${sep}out.json');
    await inF.writeAsString(jsonEncode(request));
    final r = await Process.run(coreExe, ['call', '-in', inF.path, '-out', outF.path]);
    if (!await outF.exists()) return {'error': '${r.stdout}${r.stderr}'.trim()};
    return decodeCallResponse(await outF.readAsString());
  } finally {
    await dir.delete(recursive: true);
  }
}
