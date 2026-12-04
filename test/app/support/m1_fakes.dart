// Shared fakes for the M1 fault-injection tests. Nothing here talks to the
// OS: no real core, no system proxy, no MimoX service.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show OrderingTerm;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/clash_profile.dart' show tryLoadYamlMap;
import 'package:mimox/domain/generator.dart' show selectKey;
import 'package:shared_preferences/shared_preferences.dart';

/// Which test profile a config is (its nodes are named `<tag>-...`).
String? tagOf(String yaml) {
  for (final t in ['A', 'B', 'C']) {
    if (yaml.contains('$t-node') || yaml.contains('$t-1')) return t;
  }
  return null;
}

/// A profile with one node.
String simpleProfile(String tag) => '''
proxies:
  - {name: $tag-node, type: socks5, server: 127.0.0.1, port: 9}
proxy-groups:
  - {name: Proxy, type: select, proxies: [$tag-node]}
rules:
  - MATCH,Proxy
''';

/// A profile whose groups can be set to a node, a group and a built-in.
String richProfile(String tag) => '''
proxies:
  - {name: $tag-1, type: socks5, server: 127.0.0.1, port: 9}
  - {name: $tag-2, type: socks5, server: 127.0.0.1, port: 10}
proxy-groups:
  - {name: Proxy, type: select, proxies: [$tag-1, $tag-2, Auto, DIRECT]}
  - {name: Auto, type: url-test, proxies: [$tag-1, $tag-2], url: 'http://127.0.0.1:9/gen', interval: 300}
  - {name: Media, type: select, proxies: [Proxy, Auto, DIRECT]}
  - {name: Final, type: select, proxies: [DIRECT, REJECT, Proxy]}
rules:
  - MATCH,Proxy
''';

/// A controller that keeps per-group selections for the config the core
/// currently runs, as mihomo does: a load starts from `x-mimox-select` (or
/// the first member), PUT selects, DELETE unpins.
class FakeMihomo {
  FakeMihomo._(this.server);
  final HttpServer server;
  int get port => server.port;

  final _groups = <String, Map<String, Object?>>{};

  /// Groups whose PUT is refused.
  final rejectSelect = <String>{};

  /// GET /proxies fails (the controller times out or errors).
  bool failGroups = false;

  /// Delay test results by proxy name; any other proxy times out.
  final delayMs = <String, int>{};

  /// Optional `/proxies` history entries per proxy name, emitted by `GET /proxies`.
  final proxyHistory = <String, List<Map<String, Object?>>>{};

  /// Optional hook invoked before serving `GET /proxies` (lets a test hold an
  /// in-flight `/proxies` request across a deployment change).
  Future<void> Function()? onBeforeProxies;

  /// Answers the delay tests instead of [delayMs] (null: timeout); a test
  /// holds one by not completing it yet.
  Future<int?> Function(String name)? onDelay;

  /// Every delay request as asked: the proxy or group, the test URL and the
  /// timeout (ms).
  final delayAsks = <({String name, String? url, String? timeout})>[];

  /// GET /proxies never answers (until [release]); /version still does.
  bool hangGroups = false;
  final _hung = Completer<void>();
  void release() {
    if (!_hung.isCompleted) _hung.complete();
  }

  /// Runs after each load: lets a test change what the core reports
  /// (a group missing, another type, a member gone).
  void Function(FakeMihomo m)? afterLoad;

  void removeGroup(String name) {
    _groups.remove(name);
    _order.remove(name);
  }

  void retype(String name, String type) => _groups[name]!['type'] = type;

  void removeMember(String group, String member) {
    final g = _groups[group]!;
    g['all'] = [for (final x in g['all'] as List) if (x != member) x];
    if (g['now'] == member) g['now'] = (g['all'] as List).firstOrNull;
  }
  final _order = <String>[];

  static Future<FakeMihomo> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final m = FakeMihomo._(server);
    server.listen(m._handle);
    return m;
  }

  /// The core loaded [yaml].
  void load(String yaml) {
    _groups.clear();
    _order.clear();
    final m = tryLoadYamlMap(yaml) ?? const {};
    final sel = m[selectKey] is Map ? Map<String, Object?>.from(m[selectKey] as Map) : const <String, Object?>{};
    for (final g in (m['proxy-groups'] as List? ?? const [])) {
      if (g is! Map) continue;
      final name = '${g['name']}';
      final members = [for (final x in (g['proxies'] as List? ?? const [])) '$x'];
      final type = switch ('${g['type']}') {
        'url-test' => 'URLTest',
        'fallback' => 'Fallback',
        'load-balance' => 'LoadBalance',
        _ => 'Selector',
      };
      final want = sel[name];
      _groups[name] = {
        'name': name,
        'type': type,
        'all': members,
        'now': type == 'Selector' && want != null && members.contains('$want') ? '$want' : (members.isEmpty ? null : members.first),
        'fixed': '',
      };
      _order.add(name);
    }
    afterLoad?.call(this);
  }

  /// Selects inside the core without the app (another controller client).
  Future<void> selectDirect(String group, String member) async => _groups[group]!['now'] = member;

  /// group → (now, fixed) as the controller reports them.
  Map<String, (String?, String?)> get state => {
        for (final e in _groups.entries)
          e.key: (e.value['now'] as String?, (e.value['fixed'] as String).isEmpty ? null : e.value['fixed'] as String),
      };

  Future<void> _handle(HttpRequest req) async {
    final path = Uri.decodeComponent(req.uri.path);
    req.response.headers.contentType = ContentType.json;
    if (path == '/version') {
      req.response.write(jsonEncode({'version': 'fake'}));
    } else if (path == '/proxies' && req.method == 'GET' && hangGroups) {
      await _hung.future;
      req.response.statusCode = 503;
    } else if (path == '/proxies' && req.method == 'GET' && failGroups) {
      req.response.statusCode = 500;
      req.response.write(jsonEncode({'message': 'injected: controller failed to list groups'}));
    } else if (path == '/proxies' && req.method == 'GET') {
      if (onBeforeProxies != null) await onBeforeProxies!();
      req.response.write(jsonEncode({
        'proxies': {
          for (final e in proxyHistory.entries)
            if (!_groups.containsKey(e.key))
              e.key: {'name': e.key, 'type': 'Shadowsocks', 'history': e.value},
          ..._groups,
          'GLOBAL': {'name': 'GLOBAL', 'type': 'Selector', 'all': _order, 'now': _order.firstOrNull},
        },
      }));
    } else if (path.startsWith('/group/') && path.endsWith('/delay')) {
      // Each member answered as by its own test; timeouts are left out.
      final name = path.substring('/group/'.length, path.length - '/delay'.length);
      delayAsks.add((name: name, url: req.uri.queryParameters['url'], timeout: req.uri.queryParameters['timeout']));
      final out = <String, int>{};
      for (final m in (_groups[name]?['all'] as List? ?? const [])) {
        final d = onDelay == null ? delayMs['$m'] : await onDelay!('$m');
        if (d != null) out['$m'] = d;
      }
      req.response.write(jsonEncode(out));
    } else if (path.startsWith('/proxies/') && path.endsWith('/delay')) {
      final name = path.substring('/proxies/'.length, path.length - '/delay'.length);
      delayAsks.add((name: name, url: req.uri.queryParameters['url'], timeout: req.uri.queryParameters['timeout']));
      final d = onDelay == null ? delayMs[name] : await onDelay!(name);
      req.response.statusCode = d == null ? 504 : 200;
      req.response.write(jsonEncode(d == null ? {'message': 'timeout'} : {'delay': d}));
    } else if (path.startsWith('/proxies/')) {
      final g = _groups[path.substring('/proxies/'.length)];
      if (g == null) {
        req.response.statusCode = 404;
      } else if (req.method == 'PUT') {
        final name = '${(jsonDecode(await utf8.decoder.bind(req).join()) as Map)['name']}';
        if (!(g['all'] as List).contains(name) || rejectSelect.contains(g['name'])) {
          req.response.statusCode = 400;
          req.response.write(jsonEncode({'message': 'not a member'}));
        } else {
          g['now'] = name;
          if (g['type'] != 'Selector') g['fixed'] = name;
          req.response.statusCode = 204;
        }
      } else if (req.method == 'DELETE') {
        g['fixed'] = '';
        req.response.statusCode = 204;
      }
    } else if (path == '/connections') {
      req.response.write(jsonEncode({'uploadTotal': 0, 'downloadTotal': 0, 'connections': []}));
    } else {
      req.response.statusCode = 404;
    }
    await req.response.close();
  }
}

/// A core whose results are chosen per profile tag. Every start / reload
/// target is recorded in order.
class ScriptedCore extends CoreController {
  ScriptedCore(this.mihomo);
  final FakeMihomo mihomo;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool _running = false;

  String? loaded;
  final targets = <String>[];

  /// Reload error by tag.
  final reloadErrors = <String, String>{};

  /// Tags whose reload takes effect in the core and then throws (the side
  /// effect happened, the bridge call failed).
  final reloadThrowsAfterLoad = <String>{};

  /// Tags whose controller never answers after loading.
  final unhealthy = <String>{};

  /// Optional hook invoked at the start of [endpoint] with the loaded tag
  /// (lets a test pause while `DeployPhase.loaded` is active, before health
  /// check fails or succeeds).
  Future<void> Function(String? tag)? beforeEndpoint;

  /// Tag whose controller answers the health check but then fails (the
  /// next endpoint lookup after the load throws): a step after the commit fails.
  String? unhealthyAfterCommit;
  int _endpointCalls = 0;

  /// System proxy (desktop) as the fake keeps it.
  bool proxySupported = false;

  /// The core's receipt: MimoX values may be in the system proxy.
  bool receipt = false;

  /// The next Set writes part of the values (a receipt is left) and fails.
  bool setFailsHalfway = false;

  /// The next n releases fail (the registry refused, the process died).
  int releaseFailures = 0;

  /// What the next release reports while a receipt exists.
  SysProxyRelease releaseResult = SysProxyRelease.restored;

  /// When set, the release's output as `mimox-core sysproxy restore`
  /// prints it, read through [SysProxyRelease.parse] like DesktopCore does.
  String? releaseOutput;

  @override
  bool get supportsSystemProxy => proxySupported;

  @override
  Future<void> setSystemProxy(bool enabled, {int port = 7890}) async {
    targets.add('proxy:set');
    if (!receipt) _osBefore = osServer;
    receipt = true;
    _mimoxServer = '127.0.0.1:$port';
    if (setFailsHalfway) {
      setFailsHalfway = false;
      throw const FileSystemException('injected: registry write failed after ProxyEnable');
    }
    osServer = _mimoxServer;
  }

  /// The OS system proxy server the fake shows (null: no proxy on).
  String? osServer;

  /// What the OS had when MimoX first set it (put back on release).
  String? _osBefore;
  String? _mimoxServer;

  /// Reads of the OS system proxy (they never write).
  int observeCalls = 0;

  /// Reading the OS system proxy fails.
  bool observeFails = false;

  @override
  Future<SysProxyObservation?> observeSystemProxy() async {
    if (!proxySupported) return null;
    observeCalls++;
    if (observeFails) throw const FileSystemException('injected: registry read denied');
    final on = osServer != null;
    final owner = !receipt
        ? (on ? SysProxyOwner.external : SysProxyOwner.none)
        : osServer == _mimoxServer
            ? SysProxyOwner.mimox
            : SysProxyOwner.external;
    return SysProxyObservation(on: on, owner: owner, server: osServer ?? '');
  }

  /// What the startup check of a receipt left by a crash reports.
  SysProxyRelease stale = SysProxyRelease.nothing;

  /// Repairs asked of the core (true: restore original, false: keep).
  final repairs = <bool>[];

  /// The next repair fails with this.
  Object? repairError;

  /// What a repair reports; by default restored / kept_external.
  SysProxyRelease? repairResult;

  @override
  Future<SysProxyRelease> repairSystemProxy({required bool restoreOriginal}) async {
    repairs.add(restoreOriginal);
    targets.add(restoreOriginal ? 'proxy:repair:original' : 'proxy:repair:keep');
    if (repairError case final e?) {
      repairError = null;
      throw e;
    }
    final r = repairResult ?? SysProxyRelease(restoreOriginal ? 'restored' : 'kept_external');
    if (!r.needsDecision) receipt = false;
    // Only "restore original" writes; "keep" leaves the OS as it is.
    if (restoreOriginal && r.outcome == 'restored') osServer = _osBefore;
    return r;
  }

  @override
  Future<SysProxyRelease> restoreStaleSystemProxy() async => stale;

  @override
  Future<SysProxyRelease> releaseSystemProxy() async {
    targets.add('proxy:release');
    if (releaseFailures > 0) {
      releaseFailures--;
      throw const FileSystemException('injected: registry access denied');
    }
    if (releaseOutput case final out?) {
      final r = SysProxyRelease.parse(out);
      if (!r.needsDecision) receipt = false;
      return r;
    }
    if (!receipt) return SysProxyRelease.nothing;
    final r = releaseResult;
    if (!r.needsDecision) receipt = false;
    // Restored: MimoX's values go back to what the OS had before.
    if (r.outcome == 'restored' && osServer == _mimoxServer) osServer = _osBefore;
    return r;
  }
  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => _running;

  void _load(String yaml) {
    _endpointCalls = 0;
    loaded = yaml;
    mihomo.load(yaml);
  }

  @override
  Future<bool> start(StartRequest req) async {
    targets.add('start:${tagOf(req.configYaml)}');
    _load(req.configYaml);
    _running = true;
    scheduleMicrotask(() => _ctrl.add(const CoreStatus(CoreState.running)));
    return true;
  }

  @override
  Future<void> stop() async {
    targets.add('stop');
    _running = false;
    loaded = null;
    _ctrl.add(CoreStatus.idle);
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async {
    final tag = tagOf(configYaml) ?? '?';
    targets.add('reload:$tag');
    final err = reloadErrors[tag];
    if (err != null) return err;
    _load(configYaml);
    if (reloadThrowsAfterLoad.contains(tag)) throw const SocketException('bridge pipe closed after reload');
    return null;
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};

  @override
  Future<ControllerEndpoint?> endpoint() async {
    if (!_running) return null;
    final tag = tagOf(loaded ?? '');
    if (beforeEndpoint != null) await beforeEndpoint!(tag);
    if (unhealthy.contains(tag)) return null;
    if (tag != null && tag == unhealthyAfterCommit && ++_endpointCalls >= 2) {
      unhealthyAfterCommit = null; // once: a restored deployment of the same tag answers
      throw StateError('controller of $tag went away after the commit');
    }
    return TcpEndpoint('127.0.0.1', mihomo.port, 'test-secret');
  }

  @override
  void dispose() => _ctrl.close();
}

/// The MimoX service as the tests need it: installed, nothing started.
class FakeTun extends TunService {
  FakeTun();
  TunStatus current = const TunStatus(installed: true, version: TunStatus.wantVersion);

  /// Stopping fails and the capture keeps running.
  bool stopFails = false;

  @override
  Future<TunStatus> status() async => current;
  @override
  Future<TunStatus> stop({Duration? budget}) async {
    if (stopFails) throw const SocketException('service did not answer');
    return current = const TunStatus(installed: true, version: TunStatus.wantVersion);
  }

  @override
  Future<TunStatus> stopProxify({Duration? budget}) => stop(budget: budget);

  /// [status], read the way the host records it (no process is started).
  @override
  Future<CaptureRead> captureState({Duration budget = const Duration(seconds: 5)}) async {
    try {
      final t = await status();
      return CaptureRead(t.proxify ? 'proxify' : (t.running ? 'tun' : 'off'), 'fake status');
    } catch (e) {
      return CaptureRead.unknown('fake: $e');
    }
  }
}

class M1Fixture {
  M1Fixture(this.state, this.core, this.mihomo, this.ids);
  final AppState state;
  final ScriptedCore core;
  final FakeMihomo mihomo;
  final Map<String, int> ids;
}

/// AppState on an in-memory database, a scripted core, a fake controller
/// and a local port standing in for the app's proxy port.
Future<M1Fixture> openM1({
  Map<String, String Function(String tag)> profiles = const {},
  Map<String, Object> prefs = const {},
  ScriptedCore Function(FakeMihomo)? makeCore,
  bool? sessionHostSupported,
}) async {
  // The test binding answers every HTTP request with 400 otherwise.
  HttpOverrides.global = null;
  final mihomo = await FakeMihomo.start();
  addTearDown(() {
    mihomo.release();
    return mihomo.server.close(force: true);
  });
  final proxyPort = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  proxyPort.listen((s) => s.destroy());
  addTearDown(proxyPort.close);
  final dir = await Directory.systemTemp.createTemp('mimox-m1-');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
  SharedPreferences.setMockInitialValues({'update.onConnect': false, 'desktop.sysProxy': false, ...prefs});
  final core = (makeCore ?? ScriptedCore.new)(mihomo);
  final state = await AppState.openForTest(
    db: AppDb(NativeDatabase.memory()),
    core: core,
    prefs: await SharedPreferences.getInstance(),
    dataDir: dir,
    sessionHostSupported: sessionHostSupported,
  );
  state.tunService = FakeTun();
  state.settings.mixedPort = proxyPort.port;
  // The host's last write and the session lock end before the folder goes.
  addTearDown(() {
    state.dispose();
    return state.closed;
  });
  final ids = <String, int>{};
  for (final e in (profiles.isEmpty ? {'A': simpleProfile, 'B': simpleProfile} : profiles).entries) {
    ids[e.key] = await state.repo.createLocalProfile(e.key, e.value(e.key));
  }
  return M1Fixture(state, core, mihomo, ids);
}

/// `applied_configs.status` of every row, oldest first, as (profile tag, status).
Future<List<(String, String)>> appliedRows(M1Fixture f) async {
  final byId = {for (final e in f.ids.entries) e.value: e.key};
  final rows = await (f.state.db.select(f.state.db.appliedConfigs)..orderBy([(c) => OrderingTerm.asc(c.id)])).get();
  return [for (final r in rows) (byId[r.profileId] ?? '?', r.status)];
}
