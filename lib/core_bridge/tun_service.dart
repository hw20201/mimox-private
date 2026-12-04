import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';


import 'package:flutter/foundation.dart' show visibleForTesting;

import '../app/updater.dart' show compareVersions;
import '../app/version.dart';
import '../l10n/l10n.dart';
import 'desktop_core.dart';

/// The service's device capture as the session host read it back
/// (M4-WIN-01): `off`, `tun`, `proxify` or `unknown`, and what that was
/// decided on (the decoded reply, or why there was none).
class CaptureRead {
  const CaptureRead(this.state, this.evidence);
  const CaptureRead.unknown(this.evidence) : state = 'unknown';
  final String state;
  final String evidence;
}

/// What `mimox-svc` reports (core/svc Response).
class TunStatus {
  const TunStatus({
    required this.installed,
    this.running = false,
    this.proxify = false,
    this.only = false,
    this.version = 0,
    this.build,
    this.stats = const {},
    this.rules = 0,
    this.error,
    this.stopped,
    this.engine,
    this.ndis = false,
  });
  final bool installed;
  final bool running;

  /// The process proxy without TUN (M6a) is running, with its counters.
  final bool proxify;

  /// The TUN runs as the process proxy: programs without a rule go direct.
  final bool only;

  /// The service's protocol version (2: [only]; 3: rules with children;
  /// 4: the Windows Packet Filter engine; 5: process proxy connections,
  /// new adapters taken over, a full NAT drops instead of passing).
  final int version;

  /// The MimoX build version embedded in the installed service binary
  /// (null/empty on services built before 0.7.8).
  final String? build;

  /// Engine of the running process proxy ('ndis').
  final String? engine;

  /// The Windows Packet Filter driver answers the service (version 4).
  final bool ndis;

  /// This app needs at least this service protocol version; older protocols
  /// or older service builds are reinstalled from the app's folder.
  static const wantVersion = 5;

  /// True when the installed service has an older protocol version or was
  /// built from an older MimoX release than [expectedBuild].
  bool isOutdated({String expectedBuild = appVersion}) {
    if (!installed) return false;
    if (version < wantVersion) return true;
    final b = build?.trim();
    if (b == null || b.isEmpty) return true;
    return compareVersions(b, expectedBuild) < 0;
  }

  bool get outdated => isOutdated();
  final Map<String, int> stats;
  final int rules;
  final String? error;

  /// Why the service stopped the TUN by itself (the core stopped answering).
  final String? stopped;

  static const notInstalled = TunStatus(installed: false);
}

/// One connection through the service's TUN (core/svc Conn).
class SvcConn {
  SvcConn.fromJson(Map j)
      : process = '${j['process'] ?? ''}',
        path = '${j['path'] ?? ''}',
        host = '${j['host'] ?? ''}',
        network = '${j['network'] ?? ''}',
        rule = '${j['rule'] ?? ''}',
        payload = '${j['payload'] ?? ''}',
        target = '${j['target'] ?? ''}',
        up = (j['up'] as num?)?.toInt() ?? 0,
        down = (j['down'] as num?)?.toInt() ?? 0;
  final String process, path, host, network, rule, payload, target;
  final int up, down;
}

/// An installed program or game (`mimox-core apps`): a rule for it covers
/// every program in its folder.
class InstalledProgram {
  const InstalledProgram({
    required this.name,
    required this.dir,
    this.publisher,
    this.exe,
    this.icon,
    this.game = false,
    this.source = 'installed',
  });
  final String name, dir;
  final String? publisher, exe;
  final Uint8List? icon;
  final bool game;
  final String source;
}

/// A running program (`mimox-core procs -icons`).
class RunningProgram {
  const RunningProgram({required this.name, this.path, this.icon});
  final String name;
  final String? path;
  final Uint8List? icon;
}

Uint8List? _png(Object? b64) {
  if (b64 is! String || b64.isEmpty) return null;
  try {
    return base64Decode(b64);
  } catch (_) {
    return null;
  }
}

/// One per-program rule as the service takes it (core/svc Rule).
class TunRule {
  const TunRule(this.kind, this.pattern, this.action, {this.port, this.children = false});
  final String kind, pattern, action;
  final int? port;

  /// Programs it starts follow the same rule (service version 3).
  final bool children;
  Map<String, Object?> toJson() => {'kind': kind, 'pattern': pattern, 'action': action, 'port': ?port, if (children) 'children': true};
}

/// The desktop TUN (SPEC §6.5.6, M5): a restricted Windows service
/// (`mimox-svc`) runs the TUN in front of the user's own core. The app talks
/// to it through `mimox-core svc` (named pipe, allowed for this user only);
/// installing it needs one administrator approval (UAC), which the user
/// gives in Windows' own prompt.
class TunService {
  const TunService({this.startProcess = Process.start});

  /// Starts `mimox-core` for [captureState]; replaced in tests.
  final Future<Process> Function(String exe, List<String> args) startProcess;

  static bool get supported => Platform.isWindows;

  static String _svcExe() {
    final dir = File(DesktopCore.coreExe()).parent.path;
    return '$dir${Platform.pathSeparator}mimox-svc.exe';
  }

  /// One `mimox-core svc` call. With [budget] (the host's capture writes,
  /// M4-WIN-02) the whole call has that deadline ([_runWithin]); past it
  /// the call throws [TimeoutException], and whether the service acted is
  /// not known. What it throws never carries the request's credentials
  /// ([_redact]).
  Future<Map<String, Object?>?> _call(Map<String, Object?> req, {Duration? budget}) async {
    final args = ['svc', jsonEncode(req)];
    final int code;
    final String text;
    try {
      if (budget == null) {
        final r = await Process.run(DesktopCore.coreExe(), args, stdoutEncoding: utf8);
        (code, text) = (r.exitCode, '${r.stdout}');
      } else {
        (code, text) = await _runWithin(args, budget);
      }
    } on TimeoutException {
      rethrow;
    } catch (e) {
      // A ProcessException prints the command line, the request with it.
      final cause = e is _NotStarted ? e.cause : e;
      final what = cause is ProcessException ? cause.message : '$cause';
      throw StateError(_redact('mimox-core svc ${req['cmd']}: ${e is _NotStarted ? 'not started: ' : ''}$what', req));
    }
    final out = text.trim().split('\n').last.trim();
    if (code == 3) return null; // not installed / not running
    if (!out.startsWith('{')) throw StateError(_redact(out.replaceFirst(RegExp(r'^ERROR '), ''), req));
    return Map<String, Object?>.from(jsonDecode(out) as Map);
  }

  /// [text] without the credentials of [req] (the core's proxy user and
  /// password the service is given).
  static String _redact(String text, Map<String, Object?> req) {
    final tun = req['tun'];
    if (tun is! Map) return text;
    for (final k in ['pass', 'user']) {
      final v = tun[k];
      if (v is String && v.isNotEmpty) text = text.replaceAll(v, '***');
    }
    return text;
  }

  /// Runs `mimox-core` with [args] under one deadline: starting it, its
  /// exit and reading its output share [budget]. A process still running at
  /// four fifths of it is killed and reaped within the rest; one that starts
  /// after that is killed and reaped when it does. Past the deadline it
  /// throws [TimeoutException]; a start that fails throws [_NotStarted].
  Future<(int, String)> _runWithin(List<String> args, Duration budget) async {
    final clock = Stopwatch()..start();
    final killAt = budget - budget ~/ 5;
    Duration until(Duration end) => end - clock.elapsed > Duration.zero ? end - clock.elapsed : Duration.zero;

    final starting = startProcess(DesktopCore.coreExe(), args);
    final Process p;
    try {
      p = await starting.timeout(until(killAt));
    } on TimeoutException {
      unawaited(starting.then((late) async {
        late.kill();
        await late.exitCode;
      }, onError: (_) {}));
      throw TimeoutException('not started within ${budget.inMilliseconds} ms');
    } catch (e) {
      throw _NotStarted(e);
    }
    final out = p.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
    unawaited(p.stderr.drain<void>().catchError((_) {}));
    try {
      final code = await p.exitCode.timeout(until(killAt));
      return (code, await out.timeout(until(killAt)));
    } on TimeoutException {
      p.kill();
      final reaped = await p.exitCode.then((_) => true).timeout(until(budget), onTimeout: () => false);
      throw TimeoutException('no answer within ${budget.inMilliseconds} ms${reaped ? '' : '; not reaped'}');
    }
  }

  TunStatus _status(Map<String, Object?>? j) => j == null
      ? TunStatus.notInstalled
      : TunStatus(
          installed: true,
          running: j['running'] == true,
          proxify: j['proxify'] == true,
          only: j['only'] == true,
          version: int.tryParse('${j['version'] ?? 0}') ?? 0,
          build: j['build'] as String?,
          stats: {for (final e in ((j['stats'] as Map?) ?? const {}).entries) '${e.key}': (e.value as num).toInt()},
          rules: (j['rules'] as num?)?.toInt() ?? 0,
          error: j['ok'] == true ? null : j['error'] as String?,
          stopped: j['stopped'] as String?,
          engine: j['engine'] as String?,
          ndis: j['ndis'] == true,
        );

  Future<TunStatus> status() async => _status(await _call({'cmd': 'status'}));

  /// The device capture as the service reports it, for the session host's
  /// read-back (M4-WIN-01), with the evidence it was decided on. Only a
  /// status reply, or a reply that the service's pipe does not exist, says
  /// off; anything else that is not a status (a timeout, a refused pipe, a
  /// core too old to tell those apart, an error, a reply that is not a
  /// status) is unknown. Never written anywhere else: whether the app stops
  /// a capture still goes by [TunStatus] of its own writes.
  ///
  /// Starting `mimox-core svc`, its exit and reading its output share
  /// [budget]; a process still running at four fifths of it is killed and
  /// reaped within the rest. A start that ends after the budget kills the
  /// process it started.
  Future<CaptureRead> captureState({Duration budget = const Duration(seconds: 5)}) async {
    try {
      final (code, out) = await _runWithin(['svc', jsonEncode({'cmd': 'status'})], budget);
      return decodeCapture(code, out);
    } on TimeoutException catch (e) {
      return CaptureRead.unknown(e.message ?? 'no answer within ${budget.inMilliseconds} ms');
    } catch (e) {
      return CaptureRead.unknown(_short('$e'));
    }
  }

  /// The decoding boundary of `mimox-core svc` status: the exit [code] and
  /// the last line it printed, as a capture and its evidence.
  @visibleForTesting
  static CaptureRead decodeCapture(int code, String output) {
    final line = output.trim().split('\n').last.trim();
    final Object? j;
    try {
      j = jsonDecode(line);
    } catch (_) {
      return CaptureRead.unknown(_short('exit $code, not a reply: $line'));
    }
    if (j is! Map) return CaptureRead.unknown(_short('exit $code, not a reply: $line'));
    if (code == 3) {
      return j['absent'] == true
          ? const CaptureRead('off', 'exit 3: the service pipe does not exist')
          : CaptureRead.unknown(_short('exit 3: ${j['error'] ?? 'unreachable, reason not given'}'));
    }
    if (code != 0) return CaptureRead.unknown(_short('exit $code: ${j['error'] ?? line}'));
    final running = j['running'];
    // The service leaves proxify out when it is off (older ones never send
    // it); sent, it must be a bool like running.
    final proxify = j.containsKey('proxify') ? j['proxify'] : false;
    if (running is! bool || proxify is! bool) return CaptureRead.unknown(_short('exit 0, not a status: $line'));
    final state = proxify ? 'proxify' : (running ? 'tun' : 'off');
    return CaptureRead(state, 'status: running=$running proxify=$proxify version=${j['version']}');
  }

  static String _short(String s) {
    final one = s.replaceAll(RegExp(r'\s+'), ' ');
    return one.length <= 160 ? one : '${one.substring(0, 157)}...';
  }

  /// Connections through the TUN with the program that made each (service
  /// version 3; older ones return none).
  Future<List<SvcConn>> conns() async {
    final j = await _call({'cmd': 'conns'});
    return [
      for (final c in (j?['conns'] as List?) ?? const [])
        if (c is Map) SvcConn.fromJson(c),
    ];
  }

  Future<TunStatus> start({
    required int corePort,
    required String user,
    required String pass,
    required List<TunRule> rules,
    String stack = 'mixed',
    bool ipv6 = false,
    bool proxify = false,
    bool only = false,
    Duration? budget,
  }) async =>
      _status(await _call(budget: budget, {
        // M6a: the same parameters run the process proxy without TUN.
        'cmd': proxify ? 'proxify' : 'start',
        'tun': {
          'core_port': corePort,
          'user': user,
          'pass': pass,
          'rules': [for (final r in rules) r.toJson()],
          'stack': stack,
          'ipv6': ipv6,
          if (only) 'only': true,
          if (proxify) 'engine': 'ndis',
        },
      }));

  Future<TunStatus> stop({Duration? budget}) async => _status(await _call({'cmd': 'stop'}, budget: budget));

  Future<TunStatus> stopProxify({Duration? budget}) async =>
      _status(await _call({'cmd': 'proxify_stop'}, budget: budget));

  /// Runs `mimox-svc install` elevated: Windows shows its UAC prompt and the
  /// user approves it. Returns an error text, or null when installed.
  Future<String?> install() async {
    final sid = (await Process.run(DesktopCore.coreExe(), ['whoami'])).stdout.toString().trim();
    if (!sid.startsWith('S-1-5-21-')) return tr('无法读取当前用户：{0}', [sid]);
    return _elevated(['install', '-user', sid]);
  }

  /// Windows Packet Filter (the NDIS driver the process proxy runs on;
  /// ProxiFyre uses it too) is installed: its service "ndisrd" exists.
  /// MimoX does not ship the driver (its licence does not allow that): it
  /// downloads the vendor's own installer for the user and runs it.
  static Future<bool> ndisInstalled() async {
    try {
      final r = await Process.run('sc', ['query', 'ndisrd']);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Removes Windows Packet Filter with its own uninstaller (msiexec asks
  /// for administrator approval). Returns an error text, or null when gone.
  Future<String?> uninstallNdis() async {
    final q = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r"Get-ItemProperty HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\* -ErrorAction SilentlyContinue | "
          r"Where-Object { $_.DisplayName -like 'Windows Packet Filter*' } | ForEach-Object { $_.PSChildName }",
    ]);
    final codes = [
      for (final l in '${q.stdout}'.split(RegExp(r'\s+')))
        if (RegExp(r'^\{[0-9A-Fa-f-]{36}\}$').hasMatch(l.trim())) l.trim(),
    ];
    if (codes.isEmpty) return await ndisInstalled() ? tr('没有找到 Windows Packet Filter 的卸载信息') : null;
    for (final c in codes) {
      final r = await Process.run('msiexec', ['/x', c, '/passive', '/norestart']);
      if (r.exitCode == 1602) return tr('卸载被取消');
      if (r.exitCode != 0 && r.exitCode != 3010 && r.exitCode != 1641) return tr('卸载没有完成（代码 {0}）', [r.exitCode]);
    }
    return await ndisInstalled() ? tr('卸载需要重启电脑后才能完成') : null;
  }

  /// The driver's official releases, for the user.
  static const ndisUrl = 'https://github.com/wiresock/ndisapi/releases';
  static const _ndisApi = 'https://api.github.com/repos/wiresock/ndisapi/releases/latest';

  /// Known-good installer when the release list cannot be read.
  static const _ndisFallback = 'https://github.com/wiresock/ndisapi/releases/download/v3.6.2/Windows.Packet.Filter.3.6.2.1.x64.msi';

  static String get _arch {
    final a = (Platform.environment['PROCESSOR_ARCHITEW6432'] ?? Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '').toUpperCase();
    return a == 'ARM64' ? 'ARM64' : 'x64';
  }

  /// Downloads the latest official installer (through MimoX's own port when
  /// it is connected: GitHub may not be reachable directly), checks its
  /// signature and runs it; the installer asks for administrator rights
  /// itself. Returns an error text, or null when the driver is installed.
  Future<String?> downloadAndInstallNdis({int? proxyPort, void Function(double)? onProgress}) async {
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = 'MimoX';
    if (proxyPort != null) c.findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort; DIRECT';
    final dir = await Directory.systemTemp.createTemp('mimox-ndis');
    try {
      var url = _ndisFallback;
      try {
        final res = await (await c.getUrl(Uri.parse(_ndisApi))).close().timeout(const Duration(seconds: 20));
        if (res.statusCode == 200) {
          final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map;
          for (final a in (j['assets'] as List? ?? const [])) {
            final n = '${(a as Map)['name']}';
            if (n.toLowerCase().endsWith('.${_arch.toLowerCase()}.msi')) {
              url = '${a['browser_download_url']}';
              break;
            }
          }
        }
      } catch (_) {}
      final uri = Uri.parse(url);
      if (uri.scheme != 'https' ||
          !(uri.host == 'github.com' || uri.host.endsWith('.githubusercontent.com'))) {
        return tr('下载失败：意外的下载地址');
      }
      final rawName = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : 'ndis.msi';
      final safeName = rawName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final msi = File('${dir.path}${Platform.pathSeparator}${safeName.endsWith('.msi') ? safeName : '$safeName.msi'}');
      final res = await (await c.getUrl(uri)).close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) return tr('下载失败：HTTP {0}', [res.statusCode]);
      final sink = msi.openWrite();
      var got = 0;
      try {
        await for (final b in res.timeout(const Duration(seconds: 60))) {
          sink.add(b);
          got += b.length;
          if (res.contentLength > 0) onProgress?.call(got / res.contentLength);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      onProgress?.call(1);
      // Only a correctly signed installer is run.
      final path = msi.path.replaceAll("'", "''");
      final sig = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "(Get-AuthenticodeSignature -LiteralPath '$path').Status",
      ]);
      final status = '${sig.stdout}'.trim();
      if (status != 'Valid') return tr('安装包的数字签名无效（{0}），没有运行', [status]);
      // The vendor's own installer, with its own window (licence, UAC).
      final r = await Process.run('msiexec', ['/i', msi.path]);
      if (r.exitCode == 1602) return tr('安装被取消');
      if (r.exitCode == 3010 || r.exitCode == 1641) {
        return await ndisInstalled() ? null : tr('驱动已安装，需要重启电脑后才能使用');
      }
      if (r.exitCode != 0) return tr('安装程序没有完成（代码 {0}）', [r.exitCode]);
      return await ndisInstalled() ? null : tr('安装程序结束了，但没有找到驱动');
    } catch (e) {
      return tr('下载失败：{0}', ['$e']);
    } finally {
      c.close(force: true);
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Installed programs and games for the app picker.
  Future<List<InstalledProgram>> apps() async {
    final r = await Process.run(DesktopCore.coreExe(), ['apps'], stdoutEncoding: utf8);
    final j = jsonDecode('${r.stdout}'.trim()) as List;
    return [
      for (final a in j)
        if (a is Map)
          InstalledProgram(
            name: '${a['name']}',
            dir: '${a['dir']}',
            publisher: a['publisher'] as String?,
            exe: a['exe'] as String?,
            icon: _png(a['icon']),
            game: a['game'] == true,
            source: '${a['source'] ?? 'installed'}',
          ),
    ];
  }

  /// Running programs with their icons, for the app picker.
  Future<List<RunningProgram>> running() async {
    final r = await Process.run(DesktopCore.coreExe(), ['procs', '-icons'], stdoutEncoding: utf8);
    final j = jsonDecode('${r.stdout}'.trim()) as List;
    return [
      for (final p in j)
        if (p is Map)
          RunningProgram(
            name: '${p['name']}',
            path: (p['path'] as String?)?.isEmpty ?? true ? null : p['path'] as String,
            icon: _png(p['icon']),
          ),
    ];
  }

  Future<String?> uninstall() => _elevated(['uninstall']);

  Future<String?> _elevated(List<String> args) async {
    final exe = _svcExe();
    if (!File(exe).existsSync()) return tr('找不到 {0}', [exe]);
    String q(String s) => "'${s.replaceAll("'", "''")}'";
    final r = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      // -Wait: return after the elevated process ends. A declined UAC prompt
      // throws, which ends up in stderr.
      'try { \$p = Start-Process -FilePath ${q(exe)} -ArgumentList ${args.map(q).join(',')} -Verb RunAs -Wait -PassThru -WindowStyle Hidden; exit \$p.ExitCode } catch { Write-Error \$_; exit 5 }',
    ]);
    if (r.exitCode == 0) return null;
    if (r.exitCode == 5) return tr('没有获得管理员授权');
    return '${r.stderr}'.trim().isEmpty ? tr('退出码 {0}', [r.exitCode]) : '${r.stderr}'.trim();
  }

  /// Running programs for the process picker.
  Future<List<({String name, String? path})>> processes() async {
    final r = await Process.run(DesktopCore.coreExe(), ['procs'], stdoutEncoding: utf8);
    final j = jsonDecode('${r.stdout}'.trim()) as List;
    return [
      for (final p in j)
        if (p is Map) (name: '${p['name']}', path: (p['path'] as String?)?.isEmpty ?? true ? null : p['path'] as String),
    ];
  }
}

/// `mimox-core` did not start ([TunService._runWithin]).
class _NotStarted implements Exception {
  _NotStarted(this.cause);
  final Object cause;

  @override
  String toString() => 'not started: $cause';
}
