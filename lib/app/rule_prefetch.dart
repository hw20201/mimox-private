import 'dart:async';
import 'dart:io';

import 'app_state.dart';
import 'demo.dart';

/// mihomo's home directory, where relative provider paths resolve.
Directory mihomoHome(AppState s) {
  if (Platform.isWindows) {
    final base = demoMode
        ? '${Directory.systemTemp.path}${Platform.pathSeparator}mimox-demo-core'
        : (Platform.environment['APPDATA'] ?? Directory.systemTemp.path);
    return Directory('$base${Platform.pathSeparator}MimoX${Platform.pathSeparator}mihomo');
  }
  return Directory('${s.dataDir.path}/mihomo'); // Android: CoreProtocol.homeDir
}

/// SPEC §3.8 / §3.8.2: fetch missing http rule sets once before the first
/// start, so the first connection already has them. Runs while the core is
/// stopped, so it goes direct. Failures are ignored: mihomo retries itself.
/// While connected, [viaProxy] routes the download through the running core
/// (desktop); on Android the app's own traffic already goes through the VPN.
Future<void> prefetchRuleSets(AppState s, {String? viaProxy}) async {
  final p = s.active;
  if (p == null) return;
  final home = mihomoHome(s);
  final input = await s.repo.buildGenInput(p.id);
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..findProxy = (_) => viaProxy == null ? 'DIRECT' : 'PROXY $viaProxy';
  final jobs = input.ruleProviders.values
      .where((spec) => spec['type'] == 'http' && spec['url'] is String && spec['path'] is String).iterator;
  var stopped = false;
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  Future<void> worker() async {
    while (!stopped && DateTime.now().isBefore(deadline) && jobs.moveNext()) {
      await _fetch(client, home, jobs.current);
    }
  }
  try {
    await Future.wait([for (var i = 0; i < 4; i++) worker()])
        .timeout(const Duration(seconds: 20), onTimeout: () => const []);
  } finally {
    stopped = true;
    client.close(force: true);
  }
}

Future<void> _fetch(HttpClient client, Directory home, Map<String, Object?> spec) async {
  final rel = (spec['path'] as String).replaceFirst(RegExp(r'^\./'), '');
  if (rel.contains('..') || rel.startsWith('/') || rel.contains(':')) return;
  final f = File('${home.path}/$rel');
  if (await f.exists()) return;
  try {
    final req = await client.getUrl(Uri.parse(spec['url'] as String));
    final resp = await req.close().timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      return;
    }
    final bytes = await resp.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.part');
    await tmp.writeAsBytes(bytes);
    await tmp.rename(f.path);
  } catch (_) {
    // mihomo downloads it on its own later
  }
}
