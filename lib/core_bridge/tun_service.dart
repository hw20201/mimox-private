import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../app/updater.dart' show compareVersions;
import '../app/version.dart';
import '../l10n/l10n.dart';
import 'desktop_core.dart';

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
    this.rulesHash,
    this.stack,
    this.ipv6 = false,
    this.error,
    this.stopped,
    this.engine,
    this.ndis = false,
    this.owner,
    this.leaseId,
    this.deploymentId,
    this.coreInstanceId,
    this.configHash,
    this.generation = 0,
    this.capabilities = const [],
  });
  final bool installed;
  final bool running;

  /// The process proxy without TUN (M6a) is running, with its counters.
  final bool proxify;

  /// The TUN runs as the process proxy: programs without a rule go direct.
  final bool only;

  /// The service's protocol version (5: baseline; 6: leases & conflict arbitration).
  final int version;

  /// The MimoX build version embedded in the installed service binary
  /// (null/empty on services built before 0.7.8).
  final String? build;

  /// Engine of the running process proxy ('ndis').
  final String? engine;

  /// The Windows Packet Filter driver answers the service (version 4).
  final bool ndis;

  /// M4 / R7: confirmed owner SID, session lease id, bound deployment id, and
  /// service capabilities (only populated by v6+; never fabricated for v5!).
  final String? owner;
  final String? leaseId;
  final String? deploymentId;
  final String? coreInstanceId;
  final String? configHash;
  final int generation;
  final List<String> capabilities;
  final String? rulesHash;
  final String? stack;
  final bool ipv6;

  /// Whether this service protocol can prove deployment/session lease ownership.
  /// Legacy v5 services return false (R7 / runtime-contract §2 & §4).
  bool get ownershipProvable => version >= 6 && capabilities.contains('lease');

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
  Map<String, Object?> toJson() => {
        'kind': kind,
        'pattern': pattern,
        'action': action,
        if (port != null && port! > 0) 'port': port,
        if (children) 'children': true,
      };
}

/// Computes the canonical SHA-256 hex digest of [rules], byte-for-byte
/// identical to `svc.HashRules` in `core/svc/server.go` (AUD-01).
String? hashTunRules(List<TunRule> rules) {
  if (rules.isEmpty) return null;
  final canonical = [for (final r in rules) r.toJson()];
  return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
}

/// The desktop TUN (SPEC §6.5.6, M5): a restricted Windows service
/// (`mimox-svc`) runs the TUN in front of the user's own core. The app talks
/// to it through `mimox-core svc` (named pipe, allowed for this user only);
/// installing it needs one administrator approval (UAC), which the user
/// gives in Windows' own prompt.
class TunService {
  const TunService();

  static bool get supported => Platform.isWindows;

  static String _svcExe() {
    final dir = File(DesktopCore.coreExe()).parent.path;
    return '$dir${Platform.pathSeparator}mimox-svc.exe';
  }

  Future<Map<String, Object?>?> _call(Map<String, Object?> req) async {
    final r = await Process.run(DesktopCore.coreExe(), ['svc', jsonEncode(req)], stdoutEncoding: utf8);
    final out = '${r.stdout}'.trim().split('\n').last.trim();
    if (r.exitCode == 3) return null; // not installed / not running
    if (!out.startsWith('{')) throw StateError(out.replaceFirst(RegExp(r'^ERROR '), ''));
    return Map<String, Object?>.from(jsonDecode(out) as Map);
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
          rulesHash: (j['rules_hash'] as String?)?.isEmpty ?? true ? null : j['rules_hash'] as String,
          stack: (j['stack'] as String?)?.isEmpty ?? true ? null : j['stack'] as String,
          ipv6: j['ipv6'] == true,
          error: j['ok'] == true ? null : j['error'] as String?,
          stopped: j['stopped'] as String?,
          engine: j['engine'] as String?,
          ndis: j['ndis'] == true,
          owner: (j['owner'] as String?)?.isEmpty ?? true ? null : j['owner'] as String,
          leaseId: (j['lease_id'] as String?)?.isEmpty ?? true ? null : j['lease_id'] as String,
          deploymentId: (j['deployment_id'] as String?)?.isEmpty ?? true ? null : j['deployment_id'] as String,
          coreInstanceId: (j['core_instance_id'] as String?)?.isEmpty ?? true ? null : j['core_instance_id'] as String,
          configHash: (j['config_hash'] as String?)?.isEmpty ?? true ? null : j['config_hash'] as String,
          generation: (j['generation'] as num?)?.toInt() ?? 0,
          capabilities: [for (final c in (j['capabilities'] as List?) ?? const []) '$c'],
        );

  Future<TunStatus> status() async => _status(await _call({'cmd': 'status'}));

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
    String? owner,
    String? leaseId,
    String? deploymentId,
    int? generation,
    String? healthAddr,
    String? healthSecret,
    String? coreInstanceId,
    String? configHash,
    int? leaseTtlSec,
  }) async =>
      _status(await _call({
        // M6a: the same parameters run the process proxy without TUN.
        'cmd': proxify ? 'proxify' : 'start',
        if (healthAddr != null || coreInstanceId != null) 'protocol_version': 6,
        'owner': ?owner,
        'lease_id': ?leaseId,
        'deployment_id': ?deploymentId,
        'generation': ?generation,
        'health_addr': ?healthAddr,
        'health_secret': ?healthSecret,
        'core_instance_id': ?coreInstanceId,
        'config_hash': ?configHash,
        'lease_ttl_sec': ?leaseTtlSec,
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

  Future<TunStatus> renew({
    String? owner,
    String? leaseId,
    String? deploymentId,
    int? generation,
    String? coreInstanceId,
    String? configHash,
    int leaseTtlSec = 60,
  }) async =>
      _status(await _call({
        'cmd': 'renew',
        'owner': ?owner,
        'lease_id': ?leaseId,
        'deployment_id': ?deploymentId,
        'generation': ?generation,
        'core_instance_id': ?coreInstanceId,
        'config_hash': ?configHash,
        'lease_ttl_sec': leaseTtlSec,
      }));

  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async => _status(await _call({
        'cmd': 'stop',
        'owner': ?owner,
        'lease_id': ?leaseId,
        'generation': ?generation,
      }));

  Future<TunStatus> stopProxify({String? owner, String? leaseId, int? generation}) async => _status(await _call({
        'cmd': 'proxify_stop',
        'owner': ?owner,
        'lease_id': ?leaseId,
        'generation': ?generation,
      }));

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
