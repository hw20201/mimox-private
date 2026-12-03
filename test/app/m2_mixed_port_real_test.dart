// M2-4 regression: real mimox-core + controlled port-occupying child process.
// Proves mixed-port ownership belongs to the current deployment (neither
// controller /version, configured port, nor TCP connect alone suffices).
// Covers external occupancy, normal listening by this program, and rollback to A.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/desktop_core.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/domain/generator.dart';

import '../support/desktop_core_binary.dart';

/// Real DesktopCore pointed at [coreBinary], with system proxy disabled so the
/// test never touches OS proxy settings.
class _RealCore extends DesktopCore {
  _RealCore({required this.bin, required this.dataDir})
      : super(
          dir: () async => dataDir,
          startProcess: (_, args) => Process.start(bin, args),
        );

  final String bin;
  final Directory dataDir;

  @override
  bool get supportsSystemProxy => false;

  @override
  Future<String?> validate(String configYaml) async {
    final home = Directory('${dataDir.path}${Platform.pathSeparator}mihomo');
    await home.create(recursive: true);
    final f = File('${dataDir.path}${Platform.pathSeparator}val-${DateTime.now().microsecondsSinceEpoch}.yaml');
    await f.writeAsString(configYaml);
    try {
      final r = await Process.run(
        bin,
        ['validate', '-home', home.path, '-config', f.path],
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
}

/// Spawns a separate controlled OS child process (a second mimox-core instance)
/// listening on a free loopback port, so the port accepts real TCP, HTTP
/// CONNECT, and SOCKS5 traffic — proving our check distinguishes the current
/// deployment's core from any external proxy process.
Future<({Process proc, int port})> _startPortOccupant(Directory dir, String bin) async {
  final port = await _freePort();
  final sep = Platform.pathSeparator;
  final home = Directory('${dir.path}${sep}occupant-home');
  await home.create(recursive: true);
  final cfg = File('${dir.path}${sep}occupant.yaml');
  await cfg.writeAsString('mixed-port: $port\nmode: rule\nrules:\n  - MATCH,DIRECT\n');
  final proc = await Process.start(bin, [
    'run',
    '-home',
    home.path,
    '-config',
    cfg.path,
    '-controller',
    '127.0.0.1:0',
    '-secret',
    'occupant-secret',
  ]);
  final ready = Completer<void>();
  proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    if (!ready.isCompleted && line.startsWith('READY ')) ready.complete();
    if (!ready.isCompleted && line.startsWith('ERROR ')) ready.completeError(line);
  });
  final errLines = <String>[];
  proc.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(errLines.add);
  unawaited(proc.exitCode.then((code) {
    if (!ready.isCompleted) ready.completeError('occupant exited ($code): ${errLines.join('\n')}');
  }));
  await ready.future.timeout(const Duration(seconds: 15));
  return (proc: proc, port: port);
}

Future<int> _freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

String _profile(String tag) => '''
proxies:
  - {name: $tag-node, type: socks5, server: 127.0.0.1, port: 9}
proxy-groups:
  - {name: Proxy, type: select, proxies: [DIRECT, $tag-node]}
rules:
  - MATCH,DIRECT
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('M2-4 real core: external occupancy rejected, normal listening passes, and rollback to A preserves A', () async {
    HttpOverrides.global = null;
    final dir = await Directory.systemTemp.createTemp('mimox-m2-mixed-');
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    final occupant = await _startPortOccupant(dir, coreBinary.absolute.path);
    addTearDown(() async {
      try {
        await occupant.proc.stdin.close();
      } catch (_) {}
      occupant.proc.kill();
      await occupant.proc.exitCode.timeout(const Duration(seconds: 3), onTimeout: () => -1);
    });

    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProfileRepo(db, dir);
    final core = _RealCore(bin: coreBinary.absolute.path, dataDir: dir);
    addTearDown(() async {
      await core.stop().catchError((_) {});
      core.dispose();
    });
    final applier = ConfigApplier(repo, core, dir)..shadowPlans = false;

    final idA = await repo.createLocalProfile('A', _profile('A'));
    final idB = await repo.createLocalProfile('B', _profile('B'));

    // Keep the test strictly offline: disable mihomo DNS fallback-filter GeoIP
    // so validate/start never attempts to download geoip.metadb from the internet.
    ManagedSettings managed(int port, {bool allowLan = false, String? user, String? pass}) => ManagedSettings(
          mixedPort: port,
          allowLan: allowLan,
          lanUser: user,
          lanPassword: pass,
          dns: const {'enable': false},
          dnsForce: true,
        );

    // 1. Cold start on externally occupied mixed-port must fail with localPortUnavailable (mihomo).
    final failCold = await applier.apply(
      idA,
      managed: managed(occupant.port),
      startRequest: (yaml) => StartRequest(configYaml: yaml),
    );
    expect(failCold.ok, isFalse, reason: 'external process owns port ${occupant.port}');
    expect(failCold.issues, isNotEmpty, reason: 'layer=${failCold.layer} error=${failCold.error}');
    expect(failCold.issues.single.code, EngineIssueCode.localPortUnavailable);
    expect(failCold.issues.single.backend, Backend.mihomo);
    expect(failCold.issues.single.resource, '127.0.0.1:${occupant.port}');
    expect(core.isRunning, isFalse);
    expect(applier.serving, isNull);

    // 2. Normal cold start on a free mixed-port succeeds and our core owns it.
    final portA = await _freePort();
    final okA = await applier.apply(
      idA,
      managed: managed(portA),
      startRequest: (yaml) => StartRequest(configYaml: yaml),
    );
    expect(okA.ok, isTrue, reason: '${okA.error}');
    expect(core.isRunning, isTrue);
    expect(applier.serving?.profileId, idA);
    expect(applier.serving?.mixedPort, portA);
    final rowA = applier.serving!.rowId;

    // Prove real traffic passes through our core's mixed-port listener to a local HTTP server.
    final echo = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(echo.close);
    echo.listen((req) async {
      req.response.write('hello-from-A');
      await req.response.close();
    });
    final client = HttpClient()..findProxy = (_) => 'PROXY 127.0.0.1:$portA';
    addTearDown(() => client.close(force: true));
    final resp1 = await (await client.getUrl(Uri.parse('http://127.0.0.1:${echo.port}/ok'))).close();
    expect(await resp1.transform(utf8.decoder).join(), 'hello-from-A');

    // 3. Switch to B targeting externally occupied port fails and rolls back to A on portA.
    final failB = await applier.apply(
      idB,
      managed: managed(occupant.port),
    );
    expect(failB.ok, isFalse, reason: 'B targets externally occupied port ${occupant.port}');
    expect(failB.issues.single.code, EngineIssueCode.localPortUnavailable);
    expect(failB.issues.single.backend, Backend.mihomo);
    expect(failB.issues.single.resource, '127.0.0.1:${occupant.port}');
    expect(failB.recovery?.restored, isTrue, reason: 'A must be restored after B fails');
    expect(applier.serving?.rowId, rowA);
    expect(applier.serving?.mixedPort, portA);
    expect(applier.lastAttempt?.phase, DeployPhase.rolledBack);

    // Prove A is still serving real HTTP proxy traffic on portA after rollback.
    final resp2 = await (await client.getUrl(Uri.parse('http://127.0.0.1:${echo.port}/after-rollback'))).close();
    expect(await resp2.transform(utf8.decoder).join(), 'hello-from-A');

    // 4. Auth config switching on reload (no-auth -> alice:s1 -> bob:s2 -> no-auth)
    // must keep mihomo's single ApplyConfig entry point and enforce new auth immediately.
    Future<int> proxyStatus(int port, {String? basicCred}) async {
      final sock = await Socket.connect(InternetAddress.loopbackIPv4, port);
      try {
        final buf = StringBuffer('CONNECT :0 HTTP/1.1\r\nHost: :0\r\n');
        if (basicCred != null) {
          buf.write('Proxy-Authorization: Basic ${base64Encode(utf8.encode(basicCred))}\r\n');
        }
        buf.write('\r\n');
        sock.write(buf.toString());
        await sock.flush();
        final line = await sock.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).first;
        return int.parse(line.split(' ')[1]);
      } finally {
        sock.destroy();
      }
    }

    final okAuth1 = await applier.apply(idA, managed: managed(portA, allowLan: true, user: 'alice', pass: 's1'));
    expect(okAuth1.ok, isTrue, reason: '${okAuth1.error}');
    expect(await proxyStatus(portA), 407);
    expect(await proxyStatus(portA, basicCred: 'alice:wrong'), 403);
    expect(await proxyStatus(portA, basicCred: 'alice:s1'), 200);

    final okAuth2 = await applier.apply(idA, managed: managed(portA, allowLan: true, user: 'bob', pass: 's2'));
    expect(okAuth2.ok, isTrue, reason: '${okAuth2.error}');
    expect(await proxyStatus(portA, basicCred: 'alice:s1'), 403);
    expect(await proxyStatus(portA, basicCred: 'bob:s2'), 200);

    final okAuthOff = await applier.apply(idA, managed: managed(portA));
    expect(okAuthOff.ok, isTrue, reason: '${okAuthOff.error}');
    expect(await proxyStatus(portA), 200);
    final resp3 = await (await client.getUrl(Uri.parse('http://127.0.0.1:${echo.port}/after-auth-off'))).close();
    expect(await resp3.transform(utf8.decoder).join(), 'hello-from-A');
  }, skip: coreSkip, timeout: const Timeout(Duration(seconds: 60)));
}
