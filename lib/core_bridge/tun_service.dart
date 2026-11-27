import 'dart:convert';
import 'dart:io';

import '../l10n/l10n.dart';
import 'desktop_core.dart';

/// What `mimox-svc` reports (core/svc Response).
class TunStatus {
  const TunStatus({required this.installed, this.running = false, this.proxify = false, this.stats = const {}, this.rules = 0, this.error, this.stopped});
  final bool installed;
  final bool running;

  /// The process proxy without TUN (M6a) is running, with its counters.
  final bool proxify;
  final Map<String, int> stats;
  final int rules;
  final String? error;

  /// Why the service stopped the TUN by itself (the core stopped answering).
  final String? stopped;

  static const notInstalled = TunStatus(installed: false);
}

/// One per-program rule as the service takes it (core/svc Rule).
class TunRule {
  const TunRule(this.kind, this.pattern, this.action, {this.port});
  final String kind, pattern, action;
  final int? port;
  Map<String, Object?> toJson() => {'kind': kind, 'pattern': pattern, 'action': action, 'port': ?port};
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
    final r = await Process.run(DesktopCore.coreExe(), ['svc', jsonEncode(req)]);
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
          stats: {for (final e in ((j['stats'] as Map?) ?? const {}).entries) '${e.key}': (e.value as num).toInt()},
          rules: (j['rules'] as num?)?.toInt() ?? 0,
          error: j['ok'] == true ? null : j['error'] as String?,
          stopped: j['stopped'] as String?,
        );

  Future<TunStatus> status() async => _status(await _call({'cmd': 'status'}));

  Future<TunStatus> start({
    required int corePort,
    required String user,
    required String pass,
    required List<TunRule> rules,
    String stack = 'mixed',
    bool ipv6 = false,
    bool proxify = false,
  }) async =>
      _status(await _call({
        // M6a: the same parameters run the process proxy without TUN.
        'cmd': proxify ? 'proxify' : 'start',
        'tun': {
          'core_port': corePort,
          'user': user,
          'pass': pass,
          'rules': [for (final r in rules) r.toJson()],
          'stack': stack,
          'ipv6': ipv6,
        },
      }));

  Future<TunStatus> stop() async => _status(await _call({'cmd': 'stop'}));

  Future<TunStatus> stopProxify() async => _status(await _call({'cmd': 'proxify_stop'}));

  /// Runs `mimox-svc install` elevated: Windows shows its UAC prompt and the
  /// user approves it. Returns an error text, or null when installed.
  Future<String?> install() async {
    final sid = (await Process.run(DesktopCore.coreExe(), ['whoami'])).stdout.toString().trim();
    if (!sid.startsWith('S-1-5-21-')) return tr('无法读取当前用户：{0}', [sid]);
    return _elevated(['install', '-user', sid]);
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
    final r = await Process.run(DesktopCore.coreExe(), ['procs']);
    final j = jsonDecode('${r.stdout}'.trim()) as List;
    return [
      for (final p in j)
        if (p is Map) (name: '${p['name']}', path: (p['path'] as String?)?.isEmpty ?? true ? null : p['path'] as String),
    ];
  }
}
