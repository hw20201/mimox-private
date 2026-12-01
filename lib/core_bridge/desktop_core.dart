import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../app/demo.dart';
import '../app/runtime_facts.dart';
import 'core_controller.dart';
import 'mihomo_api.dart';

/// Windows (M0 probe): runs `mimox-core.exe run` as a child process and talks
/// to it over loopback TCP + secret (SPEC §6.2). System proxy goes through
/// `mimox-core sysproxy`, which keeps a backup so it can always be restored.
class DesktopCore extends CoreController {
  final _status = StreamController<CoreStatus>.broadcast();
  CoreStatus _last = CoreStatus.idle;
  Process? _proc;
  TcpEndpoint? _endpoint;
  String? _instanceId;
  String? _healthAddr;
  String? _activeDeploymentId;
  String? _activeConfigHash;
  String? _activeLeaseId;

  /// Authenticated loopback health address advertised by `mimox-core` (P1-05).
  String? get healthAddr => _healthAddr;

  /// Bearer secret protecting [healthAddr] (P1-05).
  String? get healthSecret => _endpoint?.secret;

  @override
  String? get activeDeploymentId => _activeDeploymentId;

  @override
  String? get activeConfigHash => _activeConfigHash;

  String? get activeLeaseId => _activeLeaseId;

  /// Updates the active deployment ID, config digest, and optional session lease
  /// advertised on `/health` (P1-05 / AUD-06 / F4-07).
  void updateHealthMetadata({required String deploymentId, required String configHash, String? leaseId}) {
    _activeDeploymentId = deploymentId;
    _activeConfigHash = configHash;
    if (leaseId != null && leaseId.isNotEmpty) {
      _activeLeaseId = leaseId;
    }
    final p = _proc;
    if (p == null) return;
    if (leaseId != null && leaseId.isNotEmpty) {
      p.stdin.writeln('META $deploymentId $configHash $leaseId');
    } else {
      p.stdin.writeln('META $deploymentId $configHash');
    }
  }

  @override
  Future<void> syncDeploymentIdentity({
    required String deploymentId,
    required String configHash,
    String? leaseId,
  }) async {
    updateHealthMetadata(deploymentId: deploymentId, configHash: configHash, leaseId: leaseId);
  }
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
    _status.add(s);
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
    await stop();
    _emit(const CoreStatus(CoreState.starting));
    try {
      final dir = await _dataDir();
      final sep = Platform.pathSeparator;
      final home = Directory('${dir.path}${sep}mihomo');
      await home.create(recursive: true);
      final cfg = File('${dir.path}${sep}config.yaml');
      await cfg.writeAsString(req.configYaml);

      final secret = _randomSecret();
      final instId = 'desktop-${DateTime.now().millisecondsSinceEpoch}-${secret.substring(0, 8)}';
      final proc = await Process.start(_coreExe(), [
        'run',
        '-home',
        home.path,
        '-config',
        cfg.path,
        '-controller',
        '127.0.0.1:0',
        '-secret',
        secret,
        '-instance-id',
        instId,
        if (req.deploymentId != null && req.deploymentId!.isNotEmpty) ...['-deployment-id', req.deploymentId!],
        if (req.leaseId != null && req.leaseId!.isNotEmpty) ...['-lease-id', req.leaseId!],
      ]);
      _proc = proc;
      _healthAddr = null;
      _activeDeploymentId = req.deploymentId;
      _activeConfigHash = req.configHash;
      _activeLeaseId = req.leaseId;

      final ready = Completer<String>();
      final stderrTail = <String>[];
      proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (!ready.isCompleted) {
          if (line.startsWith('HEALTH ')) {
            final parts = line.substring(7).trim().split(RegExp(r'\s+'));
            if (parts.isNotEmpty) _healthAddr = parts[0];
            if (parts.length >= 2) _instanceId = parts[1];
            return;
          }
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
      });
      proc.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        stderrTail.add(line);
        if (stderrTail.length > 20) stderrTail.removeAt(0);
      });
      unawaited(proc.exitCode.then((code) {
        if (!identical(_proc, proc)) return;
        _proc = null;
        _endpoint = null;
        _instanceId = null;
        _healthAddr = null;
        _activeDeploymentId = null;
        _activeConfigHash = null;
        _activeLeaseId = null;
        if (!ready.isCompleted) ready.completeError('core exited with code $code');
        // Reloads still waiting belong to this process: answer them now, so
        // the next process's first reply is not taken by one of them
        // (review 0.7.5 #9).
        for (final c in _replies.values) {
          if (!c.isCompleted) c.complete('core exited');
        }
        _replies.clear();
        _emit(code == 0 ? CoreStatus.idle : CoreStatus(CoreState.error, error: 'core exited with code $code'));
      }));

      final addr = await ready.future.timeout(const Duration(seconds: 15));
      if (_healthAddr == null || _healthAddr!.isEmpty) {
        // AUD-06: never accept a core that failed to advertise its authenticated health endpoint!
        throw StateError('core started without authenticated health endpoint');
      }
      final i = addr.lastIndexOf(':');
      _endpoint = TcpEndpoint(addr.substring(0, i), int.parse(addr.substring(i + 1)), secret);
      _instanceId ??= instId;
      _emit(const CoreStatus(CoreState.running));
      return true;
    } catch (e) {
      _proc?.kill();
      _proc = null;
      _instanceId = null;
      _healthAddr = null;
      _emit(CoreStatus(CoreState.error, error: '$e'));
      return true;
    }
  }

  @override
  Future<void> stop() async {
    final p = _proc;
    if (p == null) return;
    _emit(const CoreStatus(CoreState.stopping));
    _proc = null;
    _endpoint = null;
    _instanceId = null;
    _healthAddr = null;
    for (final c in _replies.values) {
      if (!c.isCompleted) c.complete('core stopped');
    }
    _replies.clear();
    // Closing stdin is the graceful stop signal (see cmd/mimox-core).
    await p.stdin.close();
    final code = await p.exitCode.timeout(const Duration(seconds: 5), onTimeout: () {
      p.kill();
      return -1;
    });
    _emit(code == 0 || code == -1 ? CoreStatus.idle : CoreStatus(CoreState.error, error: 'exit $code'));
  }

  @override
  Future<ControllerEndpoint?> endpoint() async => _endpoint;

  @override
  bool get isRunning => _proc != null && _endpoint != null;

  @override
  String? get instanceId => _instanceId;

  @override
  Future<({bool healthy, String? error})> verifyHealth({
    String? expectedInstanceId,
    String? expectedDeploymentId,
    String? expectedConfigHash,
    int? expectedGeneration,
  }) async {
    if (!isRunning) return (healthy: false, error: 'desktop core is not running');
    final addr = _healthAddr;
    final secret = _endpoint?.secret;
    if (addr == null || addr.isEmpty || secret == null || secret.isEmpty) {
      return (healthy: false, error: 'core health endpoint unavailable');
    }
    return verifyHealthEndpoint(
      healthAddr: addr,
      secret: secret,
      expectedInstanceId: expectedInstanceId,
      expectedDeploymentId: expectedDeploymentId,
      expectedConfigHash: expectedConfigHash,
    );
  }

  /// Queries a `mimox-core` loopback `/health` endpoint with bearer auth and
  /// strictly validates app, ok/running, instance_id, deployment_id,
  /// config_hash, and optional lease_id (AUD-06 / F4-07).
  static Future<({bool healthy, String? error})> verifyHealthEndpoint({
    required String healthAddr,
    required String secret,
    String? expectedInstanceId,
    String? expectedDeploymentId,
    String? expectedConfigHash,
    String? expectedLeaseId,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final uri = Uri.parse('http://$healthAddr/health');
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 2));
      req.headers.set('Authorization', 'Bearer $secret');
      final resp = await req.close().timeout(const Duration(seconds: 2));
      final body = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 2));
      if (resp.statusCode != 200) {
        return (healthy: false, error: 'core health HTTP ${resp.statusCode}');
      }
      final raw = jsonDecode(body);
      if (raw is! Map) return (healthy: false, error: 'invalid health JSON');
      if (raw['app'] != 'mimox-core') return (healthy: false, error: 'unexpected health app ${raw['app']}');
      if (raw['ok'] != true || raw['running'] != true) {
        return (healthy: false, error: '${raw['error'] ?? 'core reported unhealthy'}');
      }
      final gotInst = raw['instance_id'] as String?;
      final gotDep = raw['deployment_id'] as String?;
      final gotHash = raw['config_hash'] as String?;
      final gotLease = raw['lease_id'] as String?;
      if (expectedInstanceId != null && expectedInstanceId.isNotEmpty) {
        if (gotInst == null || gotInst.isEmpty || gotInst != expectedInstanceId) {
          return (healthy: false, error: 'health instance mismatch ($gotInst != $expectedInstanceId)');
        }
      }
      if (expectedDeploymentId != null && expectedDeploymentId.isNotEmpty) {
        if (gotDep == null || gotDep.isEmpty || gotDep != expectedDeploymentId) {
          return (healthy: false, error: 'health deployment mismatch ($gotDep != $expectedDeploymentId)');
        }
      }
      if (expectedConfigHash != null && expectedConfigHash.isNotEmpty) {
        if (gotHash == null || gotHash.isEmpty || gotHash != expectedConfigHash) {
          return (healthy: false, error: 'health config hash mismatch ($gotHash != $expectedConfigHash)');
        }
      }
      if (expectedLeaseId != null && expectedLeaseId.isNotEmpty) {
        if (gotLease == null || gotLease.isEmpty || gotLease != expectedLeaseId) {
          return (healthy: false, error: 'health lease mismatch ($gotLease != $expectedLeaseId)');
        }
      }
      return (healthy: true, error: null);
    } catch (e) {
      return (healthy: false, error: 'core health check failed: $e');
    } finally {
      client.close(force: true);
    }
  }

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
    final res = await setSystemProxyDetailed(enabled, port: port);
    if (!res.ok) {
      throw Exception(res.error ?? 'sysproxy ${res.status} (${res.classification})');
    }
  }

  @override
  Future<SystemProxyResult> setSystemProxyDetailed(bool enabled, {int port = 7890, bool force = false}) async {
    if (demoMode) return SystemProxyResult.noop; // the demo never touches the system proxy
    final dir = await _dataDir();
    final backup = '${dir.path}${Platform.pathSeparator}sysproxy.backup.json';
    if (enabled) {
      final args = [
        'sysproxy',
        'set',
        '-json',
        if (force) '-force',
        '-server',
        '127.0.0.1:$port',
        '-backup',
        backup,
      ];
      final r = await Process.run(
        _coreExe(),
        args,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      final out = '${r.stdout}'.trim().split('\n').where((l) => l.trim().startsWith('{')).lastOrNull;
      if (out != null) {
        try {
          return SystemProxyResult.fromJson(Map<String, Object?>.from(jsonDecode(out) as Map));
        } catch (_) {}
      }
      if (r.exitCode != 0) {
        return SystemProxyResult(
          status: 'error',
          classification: 'unknown',
          error: 'sysproxy failed: ${r.stdout}${r.stderr}'.trim(),
        );
      }
      return SystemProxyResult.applied;
    }
    final args = ['sysproxy', 'restore', '-json', if (force) '-force', '-backup', backup];
    final r = await Process.run(_coreExe(), args, stdoutEncoding: utf8, stderrEncoding: utf8);
    final out = '${r.stdout}'.trim().split('\n').where((l) => l.trim().startsWith('{')).lastOrNull;
    if (out != null) {
      try {
        return SystemProxyResult.fromJson(Map<String, Object?>.from(jsonDecode(out) as Map));
      } catch (_) {}
    }
    if (r.exitCode != 0) {
      return SystemProxyResult(
        status: 'error',
        classification: 'unknown',
        error: 'sysproxy failed: ${r.stdout}${r.stderr}'.trim(),
      );
    }
    return SystemProxyResult.noop;
  }

  /// Crash recovery (SPEC §6.2, R3): inspect and reconcile any receipt left
  /// behind by a crashed run without overwriting external edits.
  @override
  Future<void> restoreStaleSystemProxy() async {
    await restoreStaleSystemProxyDetailed();
  }

  @override
  Future<SystemProxyResult> restoreStaleSystemProxyDetailed({bool force = false}) =>
      setSystemProxyDetailed(false, force: force);

  @override
  Future<SystemProxyResult> inspectSystemProxy() async {
    if (demoMode) return SystemProxyResult.noop;
    final dir = await _dataDir();
    final backup = '${dir.path}${Platform.pathSeparator}sysproxy.backup.json';
    final r = await Process.run(
      _coreExe(),
      ['sysproxy', 'inspect', '-backup', backup],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final out = '${r.stdout}'.trim().split('\n').where((l) => l.trim().startsWith('{')).lastOrNull;
    if (out != null) {
      try {
        return SystemProxyResult.fromJson(Map<String, Object?>.from(jsonDecode(out) as Map));
      } catch (_) {}
    }
    if (r.exitCode != 0) {
      return SystemProxyResult(
        status: 'unknown',
        classification: 'unknown',
        error: 'sysproxy inspect failed: ${r.stdout}${r.stderr}'.trim(),
      );
    }
    return SystemProxyResult.noop;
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
