import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show BooleanExpressionOperators, OrderingTerm, Value;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:drift/native.dart';

import '../core_bridge/android_core.dart';
import 'demo.dart';
import '../core_bridge/core_controller.dart';
import '../core_bridge/mihomo_api.dart';
import '../core_bridge/tun_service.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import '../data/process_rules_repo.dart';
import '../data/profile_repo.dart';
import '../domain/engine_policy.dart';
import '../domain/borrow.dart';
import '../domain/clash_profile.dart' show tryLoadYamlMap;
import '../domain/engine_capability.dart';
import '../domain/generator.dart';
import '../domain/import_analyzer.dart';
import '../domain/member_ref.dart';
import '../domain/share_link.dart';
import '../domain/tun_plan.dart';
import '../domain/xray.dart';
import '../domain/overrides.dart';
import '../domain/yaml_writer.dart';
import 'auto_engine.dart';
import 'backup.dart';
import 'diagnostics.dart';
import 'dns_guard.dart';
import 'tun_ports.dart';
import 'updater.dart' show lastWindowsUpdateFailure;
import 'update_controller.dart';
import 'config_applier.dart';
import 'geodata.dart';
import 'rule_prefetch.dart';
import 'runtime_facts.dart';
import 'session_host.dart';
import 'settings.dart';
import '../l10n/l10n.dart';

/// What a delay test measured on, and how ([AppState._measuring]).
typedef _Measured = ({MihomoApi api, Deployment? at, int seq, String url, int timeoutMs});

/// App-wide state, exposed to the UI through Riverpod (`appStateProvider`).
class AppState extends ChangeNotifier {
  AppState._(this.db, this.repo, this.core, this.applier, this.settings, this.dataDir);

  static Future<AppState> open() async {
    // --demo (app/demo.dart): a temporary folder and an in-memory database,
    // never the user's own.
    final dir = demoMode ? await Directory.systemTemp.createTemp('mimox-demo') : await getApplicationSupportDirectory();
    final db = AppDb(demoMode ? NativeDatabase.memory() : driftDatabase(name: 'mimox'));
    final core = CoreController.create();
    final repo = ProfileRepo(db, dir, validator: core.validate);
    final settings = AppSettings(await SharedPreferences.getInstance());
    final s = AppState._(db, repo, core, ConfigApplier(repo, core, dir), settings, dir);
    await ensureGeodata(mihomoHome(s));
    await s._init();
    return s;
  }

  @visibleForTesting
  static Future<AppState> openForTest({
    required AppDb db,
    required CoreController core,
    required SharedPreferences prefs,
    required Directory dataDir,
    bool? sessionHostSupported,
  }) async {
    final repo = ProfileRepo(db, dataDir, validator: core.validate);
    final settings = AppSettings(prefs);
    final s = AppState._(db, repo, core, ConfigApplier(repo, core, dataDir), settings, dataDir);
    // `--dart-define=MIMOX_M3_HOST=true` runs a suite with the session host
    // owning the session (M3-WIN-01), as the switch in settings would.
    if (const bool.fromEnvironment('MIMOX_M3_HOST')) {
      s.sessionHostSupportedOverride = true;
      await settings.prefs.setBool('session.host', true);
    }
    // With `MIMOX_M4_CAPTURE=true` too, its capture writes are recorded
    // (M4-WIN-02).
    if (const bool.fromEnvironment('MIMOX_M4_CAPTURE')) await settings.prefs.setBool('session.hostCapture', true);
    // Tests own the session only when they ask (as on CI): two states on one
    // folder, or a folder deleted after dispose, then stay possible.
    s.sessionHostSupportedOverride = sessionHostSupported ?? s.sessionHostSupportedOverride ?? false;
    await s._init(checkUpdateNotice: false);
    return s;
  }

  final AppDb db;
  final ProfileRepo repo;
  final CoreController core;
  final ConfigApplier applier;
  final AppSettings settings;
  final Directory dataDir;

  List<Profile> profiles = const [];
  int? libraryId;
  Profile? active;

  CoreStatus status = CoreStatus.idle;

  /// Last failure, with the SPEC §3.9 layer it came from.
  String? lastError;
  List<String> lastWarnings = const [];

  /// Result of the last successful generation (name ↔ node id mapping).
  GenResult? gen;
  MihomoApi? api;
  List<ProxyGroup> groups = const [];
  Map<String, int> delays = {};

  /// Provenance of each live [delays] sample: the deployment row, node
  /// identity, and backend it was actually measured on (M2-2).
  final Map<String, ({int? deploymentRowId, int? nodeId, NodeConfigKey? configKey, Backend? backend})> _delayMeta = {};
  final testing = <String>{};
  Traffic traffic = const Traffic(0, 0);

  /// Last 60 samples for the rate chart (F-MON-1).
  final trafficHistory = <Traffic>[];

  /// Node rows of the running config, by generated name (stale / remark / ids).
  Map<String, Node> nodeByName = {};
  StreamSubscription<Traffic>? _trafficSub;
  StreamSubscription<LogLine>? _logSub;
  Timer? _statsTimer;
  Timer? _lightweightTimer;

  /// True while the Flutter UI is hidden/paused in the background.
  /// Live traffic/log/stats streams are paused so the OS can freeze the UI
  /// process with zero CPU wakeups.
  bool uiBackground = false;

  /// Test hooks for Android lightweight background mode.
  @visibleForTesting
  Duration? lightweightDelayOverride;
  @visibleForTesting
  Future<bool> Function()? onLightweightExit;
  @visibleForTesting
  bool get liveStreamsActive => _trafficSub != null || _logSub != null || _statsTimer != null;

  /// Recent core log lines (ring buffer, max 500) for F-SET-10 diagnostics.
  final recentLogs = <LogLine>[];
  static const _maxRecentLogs = 500;

  /// Session totals and live connections (docs/M3.2.md R3).
  NetStats stats = NetStats.zero;
  StreamSubscription<CoreStatus>? _statusSub;
  Timer? _autoUpdate;

  bool busy = false;

  bool get running => status.state == CoreState.running;

  Future<void> _init({bool checkUpdateNotice = true}) async {
    // M3-WIN-01: one window writes the session, on the old path or through
    // the host. Taken before the startup recovery: a second window must not
    // restore what the first one set.
    if (sessionHostSupported) {
      try {
        _lock = await SessionLock.acquire(dataDir);
      } catch (e) {
        sessionHostForeign = e is AlreadyOwned ? e.detail : '$e';
        lastError = _foreignMessage;
      }
    }
    // A backup left behind means the last run crashed with the proxy set.
    if (sessionHostForeign == null) {
      try {
        _onProxyRelease(await core.restoreStaleSystemProxy());
      } catch (e) {
        lastError = tr('系统代理：{0}', ['$e']);
        // A receipt may be left (unreadable, or the registry refused): not off.
        if (core.supportsSystemProxy) _sysProxyUnsure = tr('系统代理没有确认恢复：{0}', ['$e']);
      }
    }
    // No receipt does not mean no system proxy: read what the OS has.
    await _observeSystemProxyNow();
    libraryId = await repo.libraryId();
    await refreshProfiles();
    if (active == null && libraryId != null) {
      await repo.setActive(libraryId!);
      await refreshProfiles();
    }
    _statusSub = core.status.listen(_onStatus);
    // Windows: say so when the last in-app update did not go through (the
    // old version is running again).
    if (checkUpdateNotice && Platform.isWindows && !demoMode) {
      unawaited(() async {
        try {
          final dir = Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}updates');
          final why = await lastWindowsUpdateFailure(dir);
          if (why == null) return;
          await Future<void>.delayed(const Duration(seconds: 3));
          _notices.add(tr('上次更新没有完成（{0}）。可以再点一次更新，或到 GitHub 下载安装包。', [why]));
        } catch (_) {}
      }());
    }
    // M3-WIN-01, off by default: the session host takes the session over.
    if (settings.sessionHost && _lock != null) await enableSessionHost();
    if (checkUpdateNotice) {
      _autoUpdate = Timer.periodic(const Duration(minutes: 15), (_) => runAutoUpdate());
      unawaited(Future<void>.delayed(const Duration(seconds: 5), runAutoUpdate));
    }
  }

  Future<void> refreshProfiles() async {
    profiles = await (db.select(db.profiles)..orderBy([(p) => OrderingTerm.asc(p.sortOrder), (p) => OrderingTerm.asc(p.id)])).get();
    active = profiles.where((p) => p.isActive).firstOrNull;
    final solo = active?.kind == 'library' ? active?.soloNode : null;
    final soloRow = solo == null ? null : await repo.node(solo);
    soloName = soloRow == null ? null : (soloRow.remark ?? soloRow.upstreamName);
    dataRevision++;
    notifyListeners();
    if (api == null) unawaited(loadOfflineGroups());
  }

  void _onStatus(CoreStatus s) {
    status = s;
    // A failure the app already reported in full (with what it led to) is
    // not replaced by the bare status that arrives after it.
    if (s.state == CoreState.error && s.error != null && !(lastError?.contains(s.error!) ?? false)) {
      lastError = s.error;
    }
    if (s.state == CoreState.running && api == null && !busy) {
      // Started without this UI: the quick settings tile, at boot, or the
      // UI process was restarted after lightweight mode while `:core` kept
      // running. Rebuild the in-memory node map and attach without reloading
      // mihomo so active connections and tile/card picks stay intact.
      connectedSince ??= DateTime.now();
      unawaited(_attachRunning());
    }
    if (s.state != CoreState.running) {
      if (!core.isRunning) {
        applier.forgetServing();
        lastRecovery = null;
      }
      _detach();
      // The core died or stopped: never leave the system proxy or TUN pointing at it.
      if (!core.isRunning) {
        if (_sysProxyTouched || _sysProxyUnsure != null) {
          unawaited(_releaseNow('coreExited', () => _syncSystemProxy(release: true)));
        }
        if (tunStatus.running || tunStatus.proxify) unawaited(_releaseNow('coreExited', _stopTun));
      }
    }
    notifyListeners();
  }

  /// Called by [AppLifecycleListener] when the app enters/leaves background.
  void setUiBackground(bool background) {
    if (uiBackground == background) return;
    uiBackground = background;
    if (background) {
      unawaited(_stopLiveStreams());
      _scheduleLightweightExit();
      notifyListeners();
    } else {
      _cancelLightweightExit();
      final a = api;
      if (running && a != null) {
        _startLiveStreams(a);
        unawaited(refreshGroups().catchError((_) {}));
      }
      notifyListeners();
    }
  }

  int _lightweightHoldCount = 0;

  /// Defers Android lightweight background exit while an external system
  /// activity (file picker, gallery picker, save dialog) is open.
  Future<T> suspendLightweight<T>(Future<T> Function() action) async {
    _lightweightHoldCount++;
    _cancelLightweightExit();
    try {
      return await action();
    } finally {
      _lightweightHoldCount--;
      if (_lightweightHoldCount == 0 && uiBackground) {
        _scheduleLightweightExit();
      }
    }
  }

  void _cancelLightweightExit() {
    _lightweightTimer?.cancel();
    _lightweightTimer = null;
  }

  void _scheduleLightweightExit() {
    _cancelLightweightExit();
    if (!uiBackground ||
        !settings.androidLightweight ||
        !running ||
        demoMode ||
        _lightweightHoldCount > 0) {
      return;
    }
    final c = core;
    final exitFn = onLightweightExit ??
        (Platform.isAndroid && c is AndroidCore ? c.exitUiKeepCore : null);
    if (exitFn == null) return;
    final delay = lightweightDelayOverride ?? Duration(seconds: settings.androidLightweightDelaySec);
    _lightweightTimer = Timer(delay, () async {
      _lightweightTimer = null;
      if (!uiBackground || !settings.androidLightweight || !running || demoMode) return;
      if (busy || testing.isNotEmpty || _lightweightHoldCount > 0) {
        _scheduleLightweightExit();
        return;
      }
      await exitFn();
    });
  }

  // ---------------------------------------------------------------- system proxy (desktop)

  /// Port the system proxy currently points at; null when MimoX has not set it.
  int? _sysProxyPort;
  bool get systemProxyActive => _sysProxyPort != null;
  bool get supportsSystemProxy => core.supportsSystemProxy;

  /// System proxy writes, one at a time: the receipt in the core has a
  /// single writer (runtime contract §4), so two releases never race.
  Future<void> _sysProxyTail = Future<void>.value();

  Future<T> _sysProxySerial<T>(Future<T> Function() body) {
    final run = _sysProxyTail.then((_) => body());
    _sysProxyTail = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// Makes the OS setting match "connected and the switch is on" (F-RUN-3).
  /// [release] gives the proxy back even when MimoX does not think it holds
  /// it: a Set that failed halfway can leave a receipt (and values) behind.
  Future<void> _syncSystemProxy({bool release = false}) => _sysProxySerial(() async {
        if (!core.supportsSystemProxy) return;
        final want = core.isRunning && settings.systemProxy ? settings.mixedPort : null;
        if (want == _sysProxyPort && _sysProxyUnsure == null && !(release && want == null)) return;
        if (want == null) {
          await _releaseSystemProxyNow();
        } else {
          try {
            _sysProxyTouched = true;
            await core.setSystemProxy(true, port: want);
            // Setting adopts another program's values as the ones to restore.
            sysProxyConflict = null;
            _sysProxyPort = want;
            _sysProxyProblem = null;
            _sysProxyUnsure = null;
          } catch (e) {
            lastError = tr('系统代理：{0}', ['$e']);
            _sysProxyProblem = lastError;
            _notices.add(lastError!);
            // Part of it may have been written: take back whatever the
            // receipt proves is MimoX's. Until that is confirmed the
            // state is unknown, not off.
            _sysProxyPort = null;
            _sysProxyUnsure = lastError;
            await _releaseSystemProxyNow(keepProblem: true);
          }
        }
        await _observeSystemProxyNow();
        notifyListeners();
      });

  /// Gives the system proxy back through the core's receipt. Failing to
  /// do so is reported as unknown, never as off.
  Future<void> _releaseSystemProxyNow({bool keepProblem = false}) async {
    try {
      // A receipt that proves nothing throws (SysProxyRelease.parse): the
      // hold below is dropped only on a receipt.
      _onProxyRelease(await core.releaseSystemProxy());
      _sysProxyPort = null;
      _sysProxyUnsure = null;
      _sysProxyTouched = false;
      if (!keepProblem) _sysProxyProblem = null;
    } catch (e) {
      final why = tr('系统代理没有确认恢复：{0}', ['$e']);
      _sysProxyUnsure = why;
      lastError = why;
      _notices.add(why);
    }
  }

  /// Releases the system proxy before the core stops (disconnect, exit,
  /// restoring a backup), whatever [_sysProxyPort] says.
  Future<void> _releaseSystemProxy() => _sysProxySerial(() async {
        if (!core.supportsSystemProxy) return;
        await _releaseSystemProxyNow();
        await _observeSystemProxyNow();
        notifyListeners();
      });

  /// The OS system proxy as last read (whoever set it); see
  /// [RuntimeFacts.osSystemProxy].
  SysProxyObservation? sysProxyObserved;

  /// Reads the OS system proxy (never writes). A failure is recorded as
  /// unreadable, never as off.
  Future<void> _observeSystemProxyNow() async {
    if (!core.supportsSystemProxy) return;
    try {
      sysProxyObserved = await core.observeSystemProxy();
    } catch (e) {
      sysProxyObserved = SysProxyObservation.unreadable('$e');
    }
  }

  /// Reads the OS system proxy again (the home page, a periodic check).
  Future<void> refreshSystemProxyObservation() => _sysProxySerial(() async {
        await _observeSystemProxyNow();
        notifyListeners();
      });

  /// Why the last system proxy change did not go through (runtime facts).
  String? _sysProxyProblem;

  /// A Set was started since the last confirmed release: MimoX values may
  /// be in the system proxy even without [_sysProxyPort].
  bool _sysProxyTouched = false;

  /// Set when MimoX cannot prove whether its system proxy values are
  /// still in place (a Set or a release that failed): the reason.
  String? _sysProxyUnsure;

  /// The system proxy needs the user's decision: MimoX values and another
  /// program's are mixed, or an old backup cannot prove ownership.
  /// Nothing was written (R3).
  SysProxyRelease? sysProxyConflict;

  void _onProxyRelease(SysProxyRelease r) {
    sysProxyConflict = r.needsDecision ? r : null;
    if (r.conflict) {
      _notices.add(tr('系统代理有一部分被其他程序改过，MimoX 没有改动它。请在首页选择恢复原来的设置，或保留现在的设置'));
    } else if (r.unknownOwner) {
      _notices.add(tr('旧版 MimoX 留下的系统代理备份无法证明现在的设置是谁写的，MimoX 没有改动它。请在首页选择恢复备份里的设置，或保留现在的设置'));
    } else if (r.unresolved) {
      _notices.add(tr('MimoX 上次设置系统代理没有完成，无法确认现在的设置是谁写的，MimoX 没有改动它。请在首页选择恢复原来的设置，或保留现在的设置'));
    } else if (r.keptExternal) {
      _notices.add(tr('系统代理已被其他程序修改，MimoX 保留了它的设置'));
    }
  }

  /// Settles [sysProxyConflict] (the user's explicit choice).
  Future<void> repairSystemProxy({required bool restoreOriginal}) => _guard(() => _sysProxySerial(() async {
        final r = await core.repairSystemProxy(restoreOriginal: restoreOriginal);
        sysProxyConflict = r.needsDecision ? r : null;
        if (!r.needsDecision) _sysProxyUnsure = null;
        if (r.conflict) lastError = tr('系统代理在恢复时又被其他程序修改了，请再试一次');
        await _observeSystemProxyNow();
      }));

  /// The switch in settings, written in the session's queue: by whichever
  /// of the old path and the host owns the session at its turn.
  Future<void> setSystemProxy(bool on) async {
    if (sessionHostForeign != null) return _report(StateError(_foreignMessage));
    settings.systemProxy = on;
    await _guard(_syncSystemProxy, label: 'systemProxySwitch');
  }

  /// App exit: what runs now ends first and nothing queued starts; then the
  /// system proxy is restored and the core stopped, by whichever of the old
  /// path and the host writes the session. A window that does not own the
  /// session leaves it alone. Asked again (quit clicked again while the
  /// first waits), it answers with the first.
  Future<void> shutdown() => _shutdown ??= _shutdownOnce();
  Future<void>? _shutdown;

  Future<void> _shutdownOnce() async {
    if (sessionHostForeign != null) return;
    _closing = true;
    Future<void> release() async {
      await _stopTun();
      await _releaseSystemProxy();
      // Exit goes on even if the core did not confirm that it stopped.
      if (core.isRunning || core.exitUnconfirmed) await core.stop().catchError((Object e) => lastError = '$e');
    }

    // A hand-back already being recorded ends first; when it gave the
    // session back, the old path releases.
    if (_host case final h? when !h.gone) {
      if (await h.close(last: release)) return;
    }
    await _guardTail;
    await _underLock(release);
  }

  /// Set by [shutdown]: no write starts any more.
  var _closing = false;

  void _report(Object e) {
    lastError = e is StateError ? e.message : '$e';
    notifyListeners();
  }

  // ---------------------------------------------------------------- run

  Future<void> _guardTail = Future<void>.value();
  var _guardDepth = 0;

  /// One write of the session, after the ones before it: in the old path's
  /// queue, or in the session host's loop while the host owns the session
  /// (M3-WIN-01), never in both.
  Future<void> _guard(Future<void> Function() body, {String label = 'app'}) =>
      _route(body, (h) => h.runInternal(label, () => _guarded(body)).catchError(_report));

  /// Runs [body] on the old path, or [hosted] while the host owns the
  /// session. Decided when it is its turn: a write queued on the old path
  /// before the host took over goes to the host. Nothing starts once the
  /// app quits or this state is disposed.
  Future<void> _route(Future<void> Function() body, Future<void> Function(SessionHost) hosted) {
    if (_closing || _disposed) return Future<void>.value();
    if (_handingBack case final h?) return h.then((_) => _route(body, hosted));
    if (_host case final h? when h.accepting) return hosted(h);
    if (sessionHostForeign != null) return _guarded(() async => throw StateError(_foreignMessage));
    final run = _guardTail.then((_) => switch (_host) {
          _ when _closing || _disposed => null,
          final h? when h.accepting => hosted(h),
          _ => _guarded(() => _underLock(body)),
        });
    _guardTail = run.catchError((_) {});
    return run;
  }

  Future<void> _guarded(Future<void> Function() body) async {
    _guardDepth++;
    busy = true;
    lastError = null;
    notifyListeners();
    try {
      await body();
    } catch (e) {
      lastError = e is StateError ? e.message : '$e';
    } finally {
      _guardDepth--;
      busy = _guardDepth > 0;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------- session host (M3-WIN-01)

  /// The single session host, while it owns the session; null on the old path.
  SessionHost? get sessionHost => _host;
  SessionHost? _host;

  /// Set while the host gives the session back: writes wait for the old path.
  Future<void>? _handingBack;

  /// The session's lock (Windows): held while this window owns the session.
  SessionLock? _lock;

  /// Another MimoX window owns this data directory's session: this one
  /// writes nothing, the startup recovery included (AlreadyOwned).
  String? sessionHostForeign;
  String get _foreignMessage => tr('另一个 MimoX 窗口正在管理连接，这个窗口不会改动连接：{0}', [sessionHostForeign ?? '']);

  /// The host's handoff of the last enable / disable.
  HandoffRecord? lastHandoff;

  /// Tests: pretend the host is (not) supported here. Off by default: the
  /// first slice is the Windows ordinary proxy.
  @visibleForTesting
  bool? sessionHostSupportedOverride;

  bool get sessionHostSupported => sessionHostSupportedOverride ?? (Platform.isWindows && !demoMode);

  /// This UI as a client of the host.
  final _clientId = 'ui-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
  var _requestSeq = 0;
  Future<void> _submitTail = Future<void>.value();

  /// Hands the session to the host: after the old path's queue has run
  /// out, the host takes the lock, recovers its journal and reads the
  /// resources back. False (and [lastError]) when it could not.
  Future<bool> enableSessionHost() async {
    if (_handingBack case final b?) await b;
    if (_host case final h? when h.accepting) return true;
    final lock = _lock;
    if (lock == null) {
      if (sessionHostForeign != null) _report(StateError(_foreignMessage));
      return false;
    }
    final done = Completer<bool>();
    // In the old queue: nothing of the old path runs while the host opens.
    // Whether a host already serves is decided at this turn: an enable
    // queued behind another one uses the host that one opened.
    final run = _guardTail.then((_) async {
      if (_host case final h? when h.accepting) return done.complete(true);
      if (_closing || _disposed) return done.complete(false);
      final opening = Completer<void>();
      _opening = opening.future;
      try {
        // The old path's releases already running end before the host reads
        // back; their errors are their callers' (they wait, not report).
        await Future.wait([for (final r in _oldPathReleases) r.then((_) {}, onError: (_) {})]);
        final h = await SessionHost.open(dataDir, _HostExecutor(this), lock: lock);
        // The app quit or was disposed while the host opened: it is not
        // installed; it gives the session back when it still can write.
        if (_closing || _disposed) {
          try {
            await h.handBack();
          } catch (_) {
            await h.close();
          }
          return done.complete(false);
        }
        _host = h..recordCapture = settings.sessionHostCapture;
        lastHandoff = h.handoffs.last;
        done.complete(true);
      } catch (e) {
        lastError = tr('单一宿主没有启用：{0}', ['$e']);
        done.complete(false);
      } finally {
        // Releases that waited go to the host when it was installed.
        _opening = null;
        opening.complete();
      }
      notifyListeners();
    });
    _guardTail = run.catchError((_) {});
    return done.future;
  }

  /// Gives the session back to the old path: the host stops taking writes,
  /// finishes what it accepted, reads the resources back and records it.
  /// When it cannot, the host keeps the session (null, and [lastError]).
  Future<HandoffRecord?> disableSessionHost() async {
    final h = _host;
    if (h == null || !h.accepting) return null;
    final back = Completer<void>();
    _handingBack = back.future;
    try {
      final rec = lastHandoff = await h.handBack();
      _host = null;
      return rec;
    } catch (e) {
      lastError = tr('单一宿主没有交回，仍由它管理连接：{0}', ['$e']);
      return null;
    } finally {
      _handingBack = null;
      back.complete();
      notifyListeners();
    }
  }

  /// The switch in settings: applied now, and kept as it then is.
  Future<void> setSessionHost(bool on) async {
    if (sessionHostForeign != null) return _report(StateError(_foreignMessage));
    if (on) {
      await enableSessionHost();
    } else {
      await disableSessionHost();
    }
    settings.sessionHost = _host?.accepting ?? false;
  }

  /// The M4-WIN-02 switch: takes effect from the host's next write.
  void setSessionHostCapture(bool on) {
    settings.sessionHostCapture = on;
    _host?.recordCapture = on;
    notifyListeners();
  }

  /// A user command through the host: submitted, then awaited to its end.
  /// Refused because the host is giving the session back, it runs on the
  /// old path afterwards (the click is not lost).
  ///
  /// This window's clicks are submitted one after another, in click order,
  /// each against the generation it reads just before: the window shows the
  /// current state, so a click overtaken by one of the app's own writes is
  /// submitted again as a new request (clients outside the window keep the
  /// generation they read).
  Future<void> _submit(
    SessionHost h,
    HostCommand c,
    Map<String, Object?> payload,
    Future<void> Function() body,
    int epoch,
  ) async {
    final submitted = _submitTail.then((_) async {
      if (epoch != _dataEpoch) return null;
      SubmitReply reply;
      var tries = 0;
      do {
        final s = h.inspect();
        reply = await h.submit(Envelope(
          clientId: _clientId,
          requestId: '${++_requestSeq}',
          catalogEpoch: s.catalogEpoch,
          expectedGeneration: s.generation,
          command: c.wire,
          payload: payload,
        ));
      } while (reply is Rejected && reply.code == RejectCode.staleGeneration && ++tries < 3);
      return reply;
    });
    _submitTail = submitted.then((_) {}, onError: (_) {});
    final reply = await submitted;
    switch (reply) {
      case null:
        lastError = _restoredMessage;
      case Accepted(:final receipt):
        try {
          final done = await h.settled(receipt);
          // Not run by the host (the data were restored, the app quits): the
          // executor said nothing, the receipt does.
          if (done.status != ReceiptStatus.succeeded) {
            lastError ??= epoch != _dataEpoch ? _restoredMessage : tr('命令没有执行：{0}', [done.error ?? done.status.name]);
          }
        } catch (e) {
          lastError = '$e';
        }
      case Rejected(code: RejectCode.notOwner):
        return _command(c, payload, body, epoch: epoch);
      case Rejected r:
        lastError = tr('命令没有被接受：{0}', ['$r']);
    }
    notifyListeners();
  }

  /// The user command [c]: submitted to the host while it owns the session
  /// (with a receipt), otherwise [body] in the old queue. Made on the
  /// profile data of [epoch] (now, by default): it does not run once they
  /// were restored.
  Future<void> _command(HostCommand c, Map<String, Object?> payload, Future<void> Function() body, {int? epoch}) {
    // Made on the data the window shows while they are being replaced.
    if (_restoring) {
      _report(StateError(tr('正在恢复资料，这个操作没有执行')));
      return Future<void>.value();
    }
    final at = epoch ?? _dataEpoch;
    Future<void> current() async {
      if (at != _dataEpoch) throw StateError(_restoredMessage);
      await body();
    }

    return _route(current, (h) => _submit(h, c, payload, body, at));
  }

  /// Restores of the profile data, counted ([_command]).
  var _dataEpoch = 0;

  /// Set while [restore] replaces the profile data.
  var _restoring = false;
  String get _restoredMessage => tr('资料已经恢复，恢复前点下的这个操作没有执行');

  /// The releases after the core exited, which cannot wait for a queue:
  /// the host's emergency while it owns the session, otherwise at once on
  /// the old path. While a host is being enabled they wait for it, then go
  /// to whichever owns the session: the old path never releases after the
  /// host took over.
  Future<void> _releaseNow(String label, Future<void> Function() body) {
    if (_opening case final o?) return o.then((_) => _releaseNow(label, body));
    final h = _host;
    if (h != null && !h.gone) return h.emergency(label, body);
    // Refused once this window let the lock go: the resources are the next
    // owner's, whose startup recovery reads them back.
    final run = _underLock(body).catchError((_) {}, test: (e) => e is SessionLockLost);
    _oldPathReleases.add(run);
    return run.whenComplete(() => _oldPathReleases.remove(run));
  }

  /// A write of the old path: admitted by the session lock, which is let go
  /// only after it ended (no lock: a platform without one).
  Future<void> _underLock(Future<void> Function() body) => _lock?.write(body) ?? body();

  /// The old path's releases running now ([_releaseNow]).
  final _oldPathReleases = <Future<void>>{};

  /// Set while [enableSessionHost] opens a host.
  Future<void>? _opening;

  /// Runs the SPEC §3.9 transaction for the active profile: starts the core
  /// when [start] is set, otherwise hot-reloads it if it is running.
  /// Generates and runs the active profile. False when the core refused
  /// it (the previous config keeps running; [lastError] says why). Then the
  /// node in use gets one test, unless [checkInUse] is off (the auto
  /// engine's own trial tests its nodes).
  Future<bool> _apply({bool start = false, bool checkInUse = true}) async {
    final p = active;
    if (p == null) throw StateError(tr('没有选中的配置'));
    if (!start && !core.isRunning) {
      unawaited(loadOfflineGroups());
      return true;
    }
    if (start) await prefetchRuleSets(this);
    // Desktop TUN (M5) / process proxy (M6): the core listens for the
    // service. The program rules apply in both: the process proxy takes
    // over only their programs, the TUN routes their programs by them.
    final tunRules = _tunWanted ? await processRules.forTun() : const <ProcessRule>[];
    final plan = _tunWanted ? await _tunPorts.plan(forcedGroups(tunRules, p.id)) : null;
    final out = await applier.apply(
      p.id,
      managed: settings.managed,
      startRequest: start
          ? (yaml) => StartRequest(
                configYaml: yaml,
                appMode: settings.appMode,
                apps: settings.apps,
                mtu: settings.tunMtu,
                ipv6: settings.ipv6,
                allowBypass: settings.vpnAllowBypass,
                bypassLan: settings.vpnBypassLan,
                httpProxyPort: settings.vpnHttpProxy ? settings.mixedPort : 0,
              )
          : null,
      extraListeners: plan?.listeners ?? const [],
    );
    lastWarnings = out.warnings;
    if (!out.ok) {
      if (plan != null) _tunPorts.reset();
      lastError = [
        tr('{0}：{1}', [out.layer, out.message]),
        if (out.cleanupError != null) tr('清理：{0}', [out.cleanupError]),
      ].join('\n');
      lastIssues = out.issues;
      lastRecovery = out.recovery;
      return false;
    }
    lastIssues = const [];
    lastRecovery = null;
    gen = out.gen;
    await _attach();
    // After a start, and after a reload that may have changed the port.
    await _syncSystemProxy();
    await _syncTun(p.id, plan, tunRules);
    if (checkInUse) unawaited(_checkNodeInUse());
    return true;
  }

  Future<void> connect() => _command(HostCommand.connect, const {}, _connectNow);

  Future<void> _connectNow() async {
    await _apply(start: true);
    if (core.isRunning) {
      connectedSince = DateTime.now();
      // Through the core's own port: GitHub may not be reachable directly.
      unawaited(updates.checkAfterConnect(settings.mixedPort));
    } else if (lastError != null) {
      _notices.add(lastError!);
    }
  }

  /// In-app updates from GitHub Releases.
  late final updates = UpdateController(settings.prefs);

  // ---------------------------------------------------------------- desktop TUN (M5)

  late final processRules = ProcessRulesRepo(db);
  /// The MimoX service client; replaced by a fake in tests.
  TunService tunService = const TunService();

  /// Tests: pretend the service is (not) supported on this OS.
  @visibleForTesting
  bool? tunSupportedOverride;

  /// Whether the Windows Packet Filter driver is installed; replaced in tests.
  @visibleForTesting
  Future<bool> Function() ndisProbe = TunService.ndisInstalled;

  bool get _tunSupported => tunSupportedOverride ?? TunService.supported;

  /// Why the requested capture (TUN / process proxy) is not on, from the
  /// last [_syncTun]; null when it is on or not requested.
  ({ResourceState state, String reason})? _captureProblem;
  final _tunPorts = TunPorts();
  TunStatus tunStatus = TunStatus.notInstalled;

  /// The service's listener ports → the policy group each forces (to name
  /// the target of a program's connection).
  Map<int, String> tunPortGroups = const {};

  /// Rules whose forced group is not available, by rule id (SPEC §6.5.5:
  /// their programs are rejected until the user picks again).
  Map<int, String> tunProblems = const {};

  bool get _tunWanted => _tunSupported && (settings.desktopTun || settings.desktopProxify);

  Future<void> refreshTunStatus() async {
    // The demo never talks to the user's MimoX service.
    if (!_tunSupported || demoMode) return;
    try {
      tunStatus = await tunService.status();
    } catch (e) {
      tunStatus = TunStatus(installed: false, error: '$e');
    }
    notifyListeners();
  }

  /// Starts, updates or stops the service's TUN to match the settings.
  Future<void> _syncTun(int profileId, TunPlan? plan, List<ProcessRule> rules) async {
    if (!_tunSupported || demoMode) return;
    _captureProblem = null;
    if (plan == null) {
      await _stopTun();
      return;
    }
    final groups = {
      for (final g in (gen?.config['proxy-groups'] as List? ?? const []))
        if (g is Map) '${g['name']}',
    };
    final mapped = svcRules(rules, profileId: profileId, groups: groups, groupPorts: plan.groupPorts);
    tunPortGroups = {for (final e in plan.groupPorts.entries) e.value: e.key};
    tunProblems = mapped.problems;
    final wantProxify = _svcEngine == 'proxify';
    if (wantProxify && !await ndisProbe()) {
      lastError = tr('进程代理需要 Windows Packet Filter 驱动');
      _captureProblem = (state: ResourceState.unavailable, reason: lastError!);
      _takeoverNeeds.add('ndis');
      notifyListeners();
      return;
    }
    final svcRulesList = [for (final r in mapped.rules) TunRule(r.kind, r.pattern, r.action, port: r.port, children: r.children)];
    // The retry starts what the first try did, whatever changes meanwhile.
    final (stack, ipv6) = (settings.desktopTunStack, settings.ipv6);
    Future<TunStatus> startSvc(String role) => _captureWrite(
          wantProxify ? 'proxify' : 'start',
          role,
          (budget) => tunService.start(
            corePort: plan.corePort,
            user: plan.user,
            pass: plan.pass,
            rules: svcRulesList,
            stack: stack,
            ipv6: ipv6,
            proxify: wantProxify,
            budget: budget,
          ),
        );
    try {
      tunStatus = await startSvc('apply');
      // Recover cleanly if MimoXSvc still held the opposite capture mode from
      // a previous run or crash.
      if (tunStatus.installed && tunStatus.error != null) {
        final conflict = (wantProxify && tunStatus.running) || (!wantProxify && tunStatus.proxify);
        if (conflict) {
          try {
            if (tunStatus.proxify) {
              await _captureWrite('proxify_stop', 'compensate', (b) => tunService.stopProxify(budget: b));
            } else {
              await _captureWrite('stop', 'compensate', (b) => tunService.stop(budget: b));
            }
            // Recorded (M4-WIN-02): the other capture must read off first.
            if (CaptureScope.current == null || _lastCaptureRead == 'off') tunStatus = await startSvc('retry');
          } catch (_) {}
        }
      }
      final activeNow = wantProxify
          ? (tunStatus.proxify || (tunStatus.running && tunStatus.only))
          : (tunStatus.running && !tunStatus.only);
      if (!tunStatus.installed) {
        lastError = tr('服务没有安装：选 TUN 或进程代理时会提示安装');
        _takeoverNeeds.add('service');
      } else if (tunStatus.outdated) {
        lastError = tr('MimoX 服务是旧版本：在「进程代理与 TUN → 服务」里更新服务');
        _takeoverNeeds.add('service');
      } else if (tunStatus.error != null) {
        lastError = tr('TUN：{0}', [tunStatus.error]);
        _notices.add(lastError!);
      } else if (!activeNow) {
        lastError = wantProxify ? tr('进程代理没有启动，请检查 MimoX 服务状态') : tr('TUN 没有启动，请检查 MimoX 服务状态');
        _notices.add(lastError!);
      }
      if (!tunStatus.installed || tunStatus.outdated || tunStatus.error != null || !activeNow) {
        _captureProblem = (state: ResourceState.unavailable, reason: lastError!);
      }
    } catch (e) {
      lastError = tr('TUN：{0}', ['$e']);
      // The service call itself failed: whether it captures is not known.
      _captureProblem = (state: ResourceState.unknown, reason: lastError!);
      _notices.add(lastError!);
    }
    notifyListeners();
  }

  /// Stops the service's capture. True when there was nothing to stop, or
  /// the stop went through (recorded, M4-WIN-02: and the capture then read
  /// off); false when it may still run.
  Future<bool> _stopTun({bool force = false, String role = 'release'}) async {
    if (demoMode) return true;
    if (!_tunSupported) return true;
    if (!force && !(tunStatus.running || tunStatus.proxify)) return true;
    try {
      tunStatus = tunStatus.proxify
          ? await _captureWrite('proxify_stop', role, (b) => tunService.stopProxify(budget: b))
          : await _captureWrite('stop', role, (b) => tunService.stop(budget: b));
      return CaptureScope.current == null || _lastCaptureRead == 'off';
    } catch (e) {
      // The service did not confirm the stop: the capture may still be on.
      lastError = tr('TUN 没有确认停止：{0}', ['$e']);
      _captureProblem = (state: ResourceState.unknown, reason: lastError!);
      _notices.add(lastError!);
      return false;
    }
  }

  /// How long one capture write of the host may take (M4-WIN-02), from
  /// starting `mimox-core svc` to reaping it.
  Duration captureWriteBudget = const Duration(seconds: 20);

  /// The capture read after the last recorded capture write.
  String? _lastCaptureRead;

  /// The host write and the time a capture stop went through in it: a
  /// start in the same write records how long nothing captured.
  (CaptureScope, int)? _captureOff;

  /// A write to the service's capture ([op] as the service names it, [role]
  /// why the app made it). In a host write that records them (M4-WIN-02,
  /// decided when that write started) it is bounded by
  /// [captureWriteBudget], its receipt is on disk before the service is
  /// called, and the result and the capture read after it are recorded in
  /// it; otherwise it runs as before.
  Future<TunStatus> _captureWrite(String op, String role, Future<TunStatus> Function(Duration? budget) call) async {
    final scope = CaptureScope.current;
    if (scope == null) return call(null);
    await scope.beforeWrite();
    final starts = op == 'start' || op == 'proxify';
    Future<void> note({String? error, String? serviceError}) async {
      final read = await tunService.captureState();
      _lastCaptureRead = read.state;
      final at = DateTime.now().millisecondsSinceEpoch;
      final off = _captureOff;
      scope.note({
        'op': op,
        'role': role,
        'at': at,
        'want': starts ? (op == 'proxify' ? 'proxify' : 'tun') : 'off',
        'error': ?error,
        'serviceError': ?serviceError,
        'read': read.state,
        'readEvidence': read.evidence,
        if (starts && off != null && identical(off.$1, scope)) 'gapMs': at - off.$2,
      });
      if (starts) {
        _captureOff = null;
      } else if (error == null && serviceError == null) {
        _captureOff = (scope, at);
      }
    }

    try {
      final t = await call(captureWriteBudget);
      await note(serviceError: t.error);
      return t;
    } catch (e) {
      await note(error: '$e');
      rethrow;
    }
  }

  /// What the service runs for the current choices: the TUN (with the
  /// program rules when 进程代理 is also on), the process proxy alone, or
  /// nothing. The two capture the same packets, so the service runs one.
  String get _svcEngine => !_tunSupported
      ? 'none'
      : settings.desktopTun
          ? 'tun'
          : settings.desktopProxify
              ? 'proxify'
              : 'none';

  Future<void> _setTakeover(void Function() change) async {
    if (_host?.recordCapture ?? false) {
      // M4-WIN-02: one host write, in its receipt. The new capture starts
      // only once the old one is confirmed off; otherwise the choice stays.
      await _guard(() async {
        final before = _svcEngine;
        final (tun, proc) = (settings.desktopTun, settings.desktopProxify);
        _lastCaptureRead = null;
        change();
        if (before != _svcEngine && !await _stopTun(role: 'switch')) {
          settings
            ..desktopTun = tun
            ..desktopProxify = proc;
          lastError = tr('原来的捕获没有确认关闭，没有切换：{0}', [_lastCaptureRead ?? 'unknown']);
          _captureProblem = (
            state: const {null, 'unknown'}.contains(_lastCaptureRead) ? ResourceState.unknown : ResourceState.unavailable,
            reason: lastError!,
          );
          _notices.add(lastError!);
          return;
        }
        await _apply();
      }, label: 'capture');
      await refreshTunStatus();
      return;
    }
    final before = _svcEngine;
    change();
    // Switching between TUN and process proxy: stop the old one first.
    if (before != _svcEngine) await _stopTun();
    await reapply();
    await refreshTunStatus();
  }

  /// 进程代理: only the programs in the rules are taken over. It and the
  /// TUN capture the same packets, so turning one on turns the other off.
  Future<void> setDesktopProxify(bool on) => setDesktopCapture(on ? 'proc' : 'off');

  /// TUN: every program goes through MimoX (applies right away when connected).
  Future<void> setDesktopTun(bool on) => setDesktopCapture(on ? 'tun' : 'off');

  /// 'off', 'proc' or 'tun': the one engine the service runs.
  Future<void> setDesktopCapture(String mode) => _setTakeover(() {
        settings.desktopTun = mode == 'tun';
        settings.desktopProxify = mode == 'proc';
      });

  /// After the per-program rules changed.
  Future<void> processRulesChanged() async {
    dataRevision++;
    if (_tunWanted && core.isRunning) await reapply();
    notifyListeners();
  }

  /// When the current connection started (the advanced dashboard's uptime).
  DateTime? connectedSince;

  Future<void> disconnect() => _command(HostCommand.disconnect, const {}, _disconnectNow);

  Future<void> _disconnectNow() async {
    // Restore first, so no app is left pointing at a port about to close.
    // Always: a Set that failed halfway leaves no port but may leave values.
    await _releaseSystemProxy();
    // The TUN first too: without the core it would cut every program off.
    _captureProblem = null;
    await _stopTun();
    try {
      await core.stop();
    } finally {
      // The app lets go of what served either way; a core whose exit is
      // not seen keeps its process (exitUnconfirmed) for the retry, and
      // the error reaches lastError.
      applier.forgetServing();
      lastRecovery = null;
      _detach();
      _dnsAdvisedNodeIds.clear();
    }
  }

  /// Re-applies the active profile if running (after any change that affects it).
  Future<void> reapply() => _guard(_apply, label: 'reload');

  /// Attaches to a core that is already running without reloading mihomo.
  Future<void> _attachRunning() => _guard(() async {
        if (!running || api != null) return;
        final p = active;
        if (p != null) {
          try {
            final built = await applier.build(p.id, managed: settings.managed, compare: false);
            if (built.ok && built.gen != null) {
              gen = built.gen;
              lastWarnings = built.warnings;
            }
          } catch (_) {
            // Fall through and attach to the live controller anyway.
          }
        }
        await _attach();
      });

  Future<void> _streamsClosing = Future<void>.value();

  /// Completes once every cancelled live stream subscription has settled.
  Future<void> get liveStreamsSettled => _streamsClosing;

  /// Unexpected errors raised while cancelling live stream subscriptions,
  /// preserved for diagnostics instead of dropped or left unhandled.
  final List<String> streamCancelDiagnostics = [];

  @visibleForTesting
  Stream<Traffic> Function(MihomoApi a)? trafficStreamOverride;

  @visibleForTesting
  Stream<LogLine> Function(MihomoApi a)? logStreamOverride;

  void _startLiveStreams(MihomoApi a) {
    unawaited(_stopLiveStreams());
    final trafficStream = (trafficStreamOverride ?? (api) => api.traffic())(a);
    final logStream = (logStreamOverride ?? (api) => api.logs(level: 'info'))(a);
    _trafficSub = trafficStream.listen((t) {
      traffic = t;
      trafficHistory.add(t);
      if (trafficHistory.length > 60) trafficHistory.removeAt(0);
      notifyListeners();
    }, onError: (_) {});
    _logSub = logStream.listen((l) {
      recentLogs.add(l);
      if (recentLogs.length > _maxRecentLogs) {
        recentLogs.removeRange(0, recentLogs.length - _maxRecentLogs);
      }
    }, onError: (_) {});
    _statsTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (uiBackground) return;
      try {
        stats = await a.stats();
        notifyListeners();
      } catch (_) {}
    });
  }

  Future<void> _stopLiveStreams() {
    final trafficSub = _trafficSub;
    final logSub = _logSub;
    _trafficSub = null;
    _logSub = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    final cancels = <Future<void>>[
      if (trafficSub != null) _cancelLiveStream('traffic', trafficSub),
      if (logSub != null) _cancelLiveStream('logs', logSub),
    ];
    if (cancels.isEmpty) return _streamsClosing;
    final pending = Future.wait(cancels).then((_) {});
    _streamsClosing = _streamsClosing.then((_) => pending);
    return pending;
  }

  Future<void> _cancelLiveStream(String name, StreamSubscription<Object?> sub) async {
    try {
      await sub.cancel();
    } on HttpException {
      // Expected when the controller HTTP stream closes mid-cancel.
    } on SocketException {
      // Expected when the controller socket closes mid-cancel.
    } catch (e) {
      streamCancelDiagnostics.add('$name cancel: $e');
    }
  }

  Future<void> _attach() async {
    _detach();
    final ep = await core.endpoint();
    if (ep == null) return;
    final a = MihomoApi(ep);
    api = a;
    await _loadNodeIndex();
    await refreshGroups();
    if (!uiBackground) {
      _startLiveStreams(a);
    } else {
      _scheduleLightweightExit();
    }
  }

  void _detach() {
    _cancelLightweightExit();
    unawaited(_stopLiveStreams());
    stats = NetStats.zero;
    api?.close();
    api = null;
    if (!core.isRunning) connectedSince = null;
    // The node list stays until the next one is ready (offline or live):
    // clearing it here made the globe and the current node flash empty
    // while connecting.
    traffic = const Traffic(0, 0);
    trafficHistory.clear();
    // Back to the offline view of the nodes.
    unawaited(Future<void>.delayed(Duration.zero, loadOfflineGroups));
  }

  /// A display setting changed (no reload needed): redraw the pages.
  void displayChanged() => notifyListeners();

  /// After a node's favourite / hidden flag changed: the 代理 page reads them
  /// from [nodeByName].
  Future<void> reloadNodeIndex() async {
    await _loadNodeIndex();
    notifyListeners();
  }

  void _recordDelay(String name, int ms, Deployment? at) {
    delays[name] = ms;
    if (at == null) {
      _delayMeta.remove(name);
      return;
    }
    final nid = at.nodeIdOf(name);
    if (nid == null) {
      _delayMeta[name] = (deploymentRowId: at.rowId, nodeId: null, configKey: null, backend: null);
    } else {
      _delayMeta[name] = (
        deploymentRowId: at.rowId,
        nodeId: nid,
        configKey: at.configKeyByNodeId[nid],
        backend: at.xrayNodeIds.contains(nid) ? Backend.xray : Backend.mihomo,
      );
    }
  }

  void _removeDelay(String name) {
    delays.remove(name);
    _delayMeta.remove(name);
  }

  /// Drops delay samples that no longer belong to the currently serving
  /// deployment, node identity, and backend, or when deployment evidence is
  /// missing after an unresolved failure (M2-2).
  void _pruneDelaysForServing({Map<String, Node>? before}) {
    final cur = applier.serving;
    if (cur != null) {
      final kept = <String, int>{};
      for (final e in delays.entries) {
        final meta = _delayMeta[e.key];
        if (meta == null || meta.deploymentRowId != cur.rowId) continue;
        final nid = meta.nodeId;
        if (nid == null) {
          if (cur.nodeIdOf(e.key) == null) kept[e.key] = e.value;
          continue;
        }
        if (cur.nodeIdOf(e.key) != nid) continue;
        final curKey = cur.configKeyByNodeId[nid];
        if (curKey != meta.configKey) continue;
        final curBackend = cur.xrayNodeIds.contains(nid) ? Backend.xray : Backend.mihomo;
        if (curBackend != meta.backend) continue;
        final stored = nodeByName[e.key];
        if (curKey != null && stored != null && (stored.id != nid || nodeConfigKey(stored) != curKey)) continue;
        kept[e.key] = e.value;
      }
      delays = kept;
      _delayMeta.removeWhere((k, _) => !kept.containsKey(k));
      return;
    }
    if (api != null && applier.attemptSeq > 0) {
      // Connected, but what runs is unproven (e.g. failed rollback): discard stale samples.
      delays = {};
      _delayMeta.clear();
      return;
    }
    if (before != null) {
      delays = {
        for (final e in delays.entries)
          if ((before[e.key], nodeByName[e.key]) case (final o?, final n?)
              when o.id == n.id && nodeConfigKey(o) == nodeConfigKey(n))
            e.key: e.value,
      };
      _delayMeta.removeWhere((k, _) => !delays.containsKey(k));
    }
  }

  Future<void> _loadNodeIndex() async {
    final g = gen;
    if (g == null) return;
    final ids = g.nodeIdByName.values.toList();
    final rows = await (db.select(db.nodes)..where((n) => n.id.isIn(ids))).get();
    final byId = {for (final r in rows) r.id: r};
    final before = nodeByName;
    nodeByName = {for (final e in g.nodeIdByName.entries) if (byId[e.value] != null) e.key: byId[e.value]!};
    _pruneDelaysForServing(before: before);
  }

  /// Deterministic snapshot tag (SHA-256) for the notification card so an
  /// unread card pick survives UI process restarts while still invalidating
  /// when the profile, exit group, or its node list changes.
  int _cardSnapshotVersion(int profileId, String group, List<int> nodeIds) {
    final b = sha256.convert(utf8.encode('$profileId\x00$group\x00${nodeIds.join(',')}')).bytes;
    return ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) & 0x7fffffff;
  }

  Future<void> refreshGroups({bool syncCardPick = true}) async {
    final a = api;
    if (a == null) return;
    final m = _measuring(a);
    final loadedAt = applier.servingLoadedAt;
    bool candidateUnsettled() => applier.lastAttempt?.isUnsettled ?? false;
    final startedUnsettled = candidateUnsettled();
    bool sameSnapshot() =>
        _stillRuns(m) && applier.attemptSeq == m.seq && applier.servingLoadedAt == loadedAt;

    final (g, history) = await a.proxiesWithHistory();
    if (!sameSnapshot()) return;
    final adoptHistory = !startedUnsettled && !candidateUnsettled();
    final at = m.at;
    Map<String, Node> validNodes = const {};
    if (adoptHistory && at != null && history.isNotEmpty) {
      validNodes = await _tested(m, history.keys);
      if (!sameSnapshot()) return;
    }
    groups = g;
    if (adoptHistory && !candidateUnsettled()) {
      if (at != null) {
        for (final e in history.entries) {
          final sample = e.value;
          // A /proxies history entry without a timestamp, or stamped before the
          // current deployment was loaded into core, cannot be proven to belong
          // to the serving deployment.
          if (sample.time == null) continue;
          if (loadedAt != null && sample.time!.isBefore(loadedAt)) continue;
          if (at.nodeIdOf(e.key) != null && !validNodes.containsKey(e.key)) {
            _removeDelay(e.key);
            continue;
          }
          _recordDelay(e.key, sample.delay, at);
        }
      } else if (m.seq == 0) {
        // Adopted core (no deployment attempted by this process yet).
        for (final e in history.entries) {
          _recordDelay(e.key, e.value.delay, null);
        }
      }
    }
    // When a candidate is loaded/unsettled or when at == null && m.seq > 0
    // (unproven core after failed switch + failed rollback), pause adopting
    // /proxies history and preserve existing trusted delay samples.
    _syncCard();
    notifyListeners();
    // A node chosen on the notification card becomes the stored choice
    // (only when it belongs to this profile and snapshot, and acked only
    // after persistence succeeds).
    final c = core;
    if (syncCardPick && c is AndroidCore) {
      final pick = await c.peekCardPick();
      if (pick != null) {
        final curProfile = active?.id;
        final pg = primaryGroup;
        final names = {for (final x in groups) x.name};
        final cardNodes = pg == null
            ? const <String>[]
            : [for (final m in pg.members) if (!names.contains(m) && !builtinOutbounds.contains(m)) m];
        final cardNodeIds = [for (final m in cardNodes) gen?.nodeIdByName[m] ?? -1];
        final expectedVer = curProfile == null || pg == null
            ? -1
            : _cardSnapshotVersion(curProfile, pg.name, cardNodeIds);
        final matchesProfile =
            curProfile != null && pick.profileId == curProfile && pick.version == expectedVer;
        if (!matchesProfile) {
          await c.ackCardPick(pick.seq);
          return;
        }
        final grp = groups.where((x) => x.name == pick.group).firstOrNull;
        final resolved = (pick.nodeId != null ? gen?.nameByNodeId[pick.nodeId] : null) ?? pick.node;
        if (grp == null || !grp.members.contains(resolved)) {
          await c.ackCardPick(pick.seq);
          return;
        }
        final ok = await _persistSelection(active!, pick.group, resolved, applyApi: grp.now != resolved);
        if (ok) await c.ackCardPick(pick.seq);
      }
    }
  }

  String? _cardSent;

  /// Android: the notification card switches nodes in the exit group (its
  /// own node members, not sub-groups or DIRECT / REJECT).
  void _syncCard() {
    final c = core;
    if (c is! AndroidCore) return;
    final p = active;
    final g = primaryGroup;
    final names = {for (final x in groups) x.name};
    final nodes = g == null ? const <String>[] : [for (final m in g.members) if (!names.contains(m) && !builtinOutbounds.contains(m)) m];
    final nodeIds = [for (final m in nodes) gen?.nodeIdByName[m] ?? -1];
    final ver = p == null || g == null ? 0 : _cardSnapshotVersion(p.id, g.name, nodeIds);
    final key = p == null || g == null || nodes.isEmpty
        ? ''
        : '${p.id}/$ver/${g.name}\n${nodes.join('\n')}\n${nodeIds.join(',')}';
    if (key == _cardSent) return;
    _cardSent = key;
    c.setCard(
      key.isEmpty ? null : g!.name,
      nodes,
      profileId: p?.id ?? -1,
      version: ver,
      nodeIds: nodeIds,
    );
  }

  Future<bool> _persistSelection(Profile p, String group, String member, {bool applyApi = true}) async {
    final a = api;
    if (a == null) return false;
    if (applyApi) {
      try {
        await a.select(group, member);
      } on MihomoApiException catch (e) {
        lastError = tr('选择失败：{0}', [e.message]);
        notifyListeners();
        return false;
      }
    }
    final id = gen?.nodeIdByName[member];
    final ref = id != null ? NodeRef(id) : (builtinOutbounds.contains(member) ? BuiltinRef(member) : GroupRef(member));
    final auto = groups.where((g) => g.name == group).firstOrNull?.isAuto ?? false;
    await repo.saveSelection(p.id, group, ref, fixed: auto);
    await refreshGroups(syncCardPick: false);
    return true;
  }

  /// SPEC §3.6: select through the API and remember the choice by node id.
  /// On url-test / fallback this pins the group (F-PRX-4).
  Future<void> select(String group, String member) async {
    final a = api;
    final p = active;
    if (p == null) return;
    if (a == null) return _selectOffline(p, group, member);
    // An explicit in-app selection supersedes any older unread notification card tap.
    final c = core;
    if (c is AndroidCore) await c.ackCardPick(null);
    await _persistSelection(p, group, member, applyApi: true);
  }

  /// Not connected: remember the choice (connecting applies it through
  /// restoreSelections) and show it right away.
  Future<void> _selectOffline(Profile p, String group, String member) async {
    final id = gen?.nodeIdByName[member];
    final ref = id != null ? NodeRef(id) : (builtinOutbounds.contains(member) ? BuiltinRef(member) : GroupRef(member));
    final g = groups.where((x) => x.name == group).firstOrNull;
    await repo.saveSelection(p.id, group, ref, fixed: g?.isAuto ?? false);
    groups = [
      for (final x in groups)
        x.name == group ? ProxyGroup(x.name, x.type, member, x.members, fixed: x.isAuto ? member : x.fixed) : x,
    ];
    notifyListeners();
  }

  /// Before connecting: the active profile's groups and nodes, built from
  /// the generated config and the saved choices, so the globe and the node
  /// lists can show and switch nodes offline. The live core replaces them
  /// once connected.
  Future<void> loadOfflineGroups() async {
    if (api != null) return;
    final p = active;
    if (p == null) {
      groups = const [];
      notifyListeners();
      return;
    }
    try {
      final out = await applier.build(p.id, managed: settings.managed, compare: false);
      final g = out.gen;
      if (!out.ok || g == null || g.yaml == null || api != null) return;
      final y = tryLoadYamlMap(g.yaml!);
      if (y == null) return;
      final sels = await repo.selections(p.id);
      final proxyNames = [for (final x in (y['proxies'] as List? ?? const [])) if (x is Map) '${x['name']}'];
      _offlineProxies = {
        for (final x in (y['proxies'] as List? ?? const []))
          if (x is Map) '${x['name']}': Map<String, Object?>.from(x),
      };
      final out2 = <ProxyGroup>[];
      for (final x in (y['proxy-groups'] as List? ?? const [])) {
        if (x is! Map) continue;
        final name = '${x['name']}';
        var members = [for (final m in (x['proxies'] as List? ?? const [])) '$m'];
        if (members.isEmpty && x['include-all'] == true) members = proxyNames;
        final saved = switch (sels[name]) {
          NodeRef(:final nodeId) => g.nameByNodeId[nodeId],
          GroupRef(:final name) => name,
          BuiltinRef(:final name) => name,
          _ => null,
        };
        final type = switch ('${x['type']}') {
          'select' => 'Selector',
          'url-test' => 'URLTest',
          'fallback' => 'Fallback',
          'load-balance' => 'LoadBalance',
          'relay' => 'Relay',
          final t => t,
        };
        final now = saved != null && members.contains(saved) ? saved : members.firstOrNull;
        out2.add(ProxyGroup(name, type, now, members, fixed: type != 'Selector' && saved != null ? saved : null));
      }
      if (api != null) return;
      gen = g;
      groups = out2;
      await _loadNodeIndex();
      notifyListeners();
    } catch (_) {
      // Offline preview only; connecting reports real problems.
    }
  }

  /// F-PRX-4 "恢复自动".
  Future<void> unfix(String group) async {
    final a = api;
    final p = active;
    if (p == null) return;
    if (a != null) {
      try {
        await a.unfix(group);
      } on MihomoApiException catch (e) {
        lastError = tr('恢复自动失败：{0}', [e.message]);
        notifyListeners();
        return;
      }
    }
    await (db.delete(db.selections)..where((s) => s.profileId.equals(p.id) & s.groupName.equals(group))).go();
    if (a != null) {
      await refreshGroups();
    } else {
      groups = [
        for (final x in groups) x.name == group ? ProxyGroup(x.name, x.type, x.now, x.members, fixed: null) : x,
      ];
      notifyListeners();
    }
  }

  /// Specs of the current profile's proxies, by name, for testing while
  /// disconnected (from the config built for the offline groups).
  Map<String, Map<String, Object?>> _offlineProxies = const {};

  /// Tests proxies without connecting: the core builds each one on its
  /// own and fetches the test URL through it. Xray nodes (they need the
  /// running plugin) and chains are left untested.
  Future<void> _testOffline(Iterable<String> names) async {
    if (_offlineProxies.isEmpty) await loadOfflineGroups();
    final specs = <Map<String, Object?>>[];
    for (final n in names.toSet()) {
      final p = _offlineProxies[n];
      if (p == null || p['dialer-proxy'] != null) continue;
      // The Xray plugin's local socks entry: only alive while connected.
      if (p['type'] == 'socks5' && (p['server'] == '127.0.0.1' || p['server'] == 'localhost')) continue;
      specs.add(p);
    }
    if (specs.isEmpty) return;
    final ids = [for (final p in specs) '${p['name']}'];
    testing.addAll(ids);
    notifyListeners();
    try {
      final r = await core.call({
        'method': 'delay',
        'proxies': specs,
        'url': settings.testUrl,
        'timeoutMs': settings.testTimeoutMs,
        'concurrency': settings.testConcurrency.clamp(1, 64),
      });
      final d = r['delays'];
      if (d is Map) {
        for (final n in ids) {
          _recordDelay(n, (d[n] as num?)?.toInt() ?? -1, null);
        }
      } else if (r['error'] != null) {
        lastError = tr('测速失败：{0}', [r['error']]);
      }
    } catch (e) {
      lastError = tr('测速失败：{0}', ['$e']);
    } finally {
      testing.removeAll(ids);
      notifyListeners();
    }
  }

  /// F-PRX-3: tests a group (all members at once) or a single proxy.
  Future<void> testGroup(ProxyGroup g) async {
    final a = api;
    if (a == null) {
      testing.add(g.name);
      notifyListeners();
      try {
        await _testOffline(g.members);
      } finally {
        testing.remove(g.name);
        notifyListeners();
      }
      return;
    }
    final m = _measuring(a);
    testing.add(g.name);
    notifyListeners();
    try {
      // One native request for the group; each answer is then kept only for
      // the node it speaks about ([_results]).
      final r = await a.groupDelay(g.name, url: m.url, timeoutMs: m.timeoutMs);
      final mine = await _results(m, {for (final name in g.members) name: r[name] ?? -1});
      if (mine == null) return;
      await refreshGroups();
      final failed = [for (final e in mine.entries) if (e.value <= 0) e.key];
      if (failed.isEmpty) return;
      final left = await _autoEngine(failed, m);
      if (left != null) await _diagnoseFailedNodes(left, m, allowAutoSwitch: failed.length == g.members.length);
    } finally {
      testing.remove(g.name);
      notifyListeners();
    }
  }

  Future<void> testOne(String proxy) async {
    final a = api;
    if (a == null) return _testOffline([proxy]);
    final m = _measuring(a);
    final d = (await _measure(m, [proxy]))?[proxy];
    if (d == null || d > 0) return;
    final left = await _autoEngine([proxy], m);
    if (left != null) await _diagnoseFailedNodes(left, m, allowAutoSwitch: true);
  }

  /// What a delay test measures on: controller [api], the deployment it
  /// reached ([at]; null for a core this process did not deploy, adopted
  /// as it ran), the applier's attempt count ([seq]), and the test URL and
  /// timeout, fixed when the test starts for every request it makes.
  _Measured _measuring(MihomoApi a) => (
        api: a,
        at: applier.serving,
        seq: applier.attemptSeq,
        url: settings.testUrl,
        timeoutMs: settings.testTimeoutMs,
      );

  /// [m] still speaks about what runs: the same controller (every apply
  /// attaches a new one, a disconnect drops it) on the same deployment. An
  /// adopted core is still the one measured only while nothing was tried on
  /// it: a failed attempt leaves it running something unknown, which is not
  /// taken for what was measured.
  bool _stillRuns(_Measured m) =>
      !_disposed &&
      identical(api, m.api) &&
      switch (m.at) {
        final at? => applier.serving?.rowId == at.rowId,
        null => applier.serving == null && applier.attemptSeq == m.seq,
      };

  /// Of [names], the nodes stored now as [m]'s deployment runs them under
  /// those names: the same node, with the identity it was generated with
  /// (Deployment.configKeyByNodeId, fixed from the generator's input). The
  /// one rule for which node a result belongs to; empty on a deployment not
  /// made here, where nothing proves what runs.
  Future<Map<String, Node>> _tested(_Measured m, Iterable<String> names) async {
    final at = m.at;
    if (at == null) return const {};
    final ids = {for (final name in names) name: ?at.nodeIdOf(name)};
    if (ids.isEmpty) return const {};
    final rows = await (db.select(db.nodes)..where((n) => n.id.isIn(ids.values))).get();
    final byId = {for (final r in rows) r.id: r};
    return {
      for (final e in ids.entries)
        if (byId[e.value] case final n? when nodeConfigKey(n) == at.configKeyByNodeId[e.value]) e.key: n,
    };
  }

  /// Results [r] measured through [m], recorded and returned for the names
  /// they speak about: a node only as [_tested] (another config stored under
  /// its name gets none); a name that is no node of the deployment (a group,
  /// a built-in), or any name on a deployment not made here, as measured.
  /// Null, nothing recorded, once [m] no longer runs.
  Future<Map<String, int>?> _results(_Measured m, Map<String, int> r) async {
    if (!_stillRuns(m)) return null;
    final nodes = await _tested(m, r.keys);
    if (!_stillRuns(m)) return null;
    final at = m.at;
    final mine = {
      for (final e in r.entries)
        if (at == null || at.nodeIdOf(e.key) == null || nodes.containsKey(e.key)) e.key: e.value,
    };
    for (final e in mine.entries) {
      _recordDelay(e.key, e.value, at);
    }
    return mine;
  }

  /// Tests [names] through [m] ([_results]).
  Future<Map<String, int>?> _measure(_Measured m, Iterable<String> names) async {
    if (!_stillRuns(m)) return null;
    final batch = names.toList();
    testing.addAll(batch);
    notifyListeners();
    try {
      final ds = await Future.wait([
        for (final n in batch) m.api.delay(n, url: m.url, timeoutMs: m.timeoutMs),
      ]);
      return await _results(m, {for (final (i, n) in batch.indexed) n: ds[i] ?? -1});
    } finally {
      testing.removeAll(batch);
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------- auto engine (F-PRX-12)

  /// Short messages for the user, shown as a snack bar by the home shell.
  final _notices = StreamController<String>.broadcast();

  /// The chosen takeover cannot start: 'service' (not installed) or 'ndis'
  /// (the process proxy's driver is missing). The shell offers to install
  /// it right away, instead of the connection failing quietly.
  final _takeoverNeeds = StreamController<String>.broadcast();
  final _dnsAdvisories = StreamController<DnsAdvisory>.broadcast();
  Stream<String> get takeoverNeeds => _takeoverNeeds.stream;
  Stream<String> get notices => _notices.stream;
  Stream<DnsAdvisory> get dnsAdvisories => _dnsAdvisories.stream;

  bool _dnsGuardBusy = false;
  DateTime? _dnsAutoTriedAt;
  final _dnsAdvisedNodeIds = <int>{};

  @visibleForTesting
  DnsProbeFn? dnsProbeOverride;

  @visibleForTesting
  NodeCapability Function(Node)? capabilityOfOverride;

  NodeCapability _capabilityOf(Node n) => (capabilityOfOverride ?? capabilityOf)(n);

  /// When each node was last tried on Xray by [_autoEngine]; a node that
  /// neither engine reaches is not retried (with two reloads) on every test.
  final _xrayTriedAt = <int, DateTime>{};

  /// Nodes on the auto engine that mihomo just failed to reach are retried
  /// on the Xray plugin; the ones Xray reaches stay there ('auto:xray'), the
  /// others go back. Users see a dead node, not a core problem, so MimoX
  /// switches for them instead of asking.
  ///
  /// [failed] failed when measured by [m]. The switch changes what runs, so
  /// it waits its turn in [_guard] behind whatever the user started
  /// meanwhile, and then acts only while [m] still speaks about what runs
  /// ([_stillRuns]), on nodes stored as that deployment runs them
  /// ([_tested], read again in the turn): a node changed since, or one
  /// the deployment has no identity for, is left as the user made it.
  ///
  /// Returns the names of [failed] a diagnosis may still act on: nodes as
  /// [m]'s deployment runs them, still failing there, nothing deployed
  /// since. Null when nothing more may be concluded from the test: what
  /// runs changed (another deployment, a disconnect, a trial of this turn)
  /// or the turn failed ([lastError]). On a deployment not made here
  /// nothing is moved and [failed] go on as they are, to a diagnosis that
  /// only advises.
  Future<List<String>?> _autoEngine(List<String> failed, _Measured m) async {
    if (!_stillRuns(m)) return null;
    if (m.at == null) return failed;
    final nodes = await _tested(m, failed);
    if (!_stillRuns(m)) return null;
    // Nothing worth trying: no turn to wait for.
    if (!hasXrayRetryCandidate(
      nodes.keys,
      nodes,
      _xrayTriedAt,
      xrayPluginMissing: applier.xrayPluginMissing,
      capability: _capabilityOf,
    )) {
      return [...nodes.keys];
    }
    List<String>? left;
    await _guard(() async {
      if (!_stillRuns(m)) return;
      final nodes = await _tested(m, failed);
      final now = DateTime.now();
      final cands = xrayRetryCandidates(
        nodes.keys,
        nodes,
        _xrayTriedAt,
        now: now,
        xrayPluginMissing: applier.xrayPluginMissing,
        capability: _capabilityOf,
      );
      if (cands.isEmpty) {
        left = [...nodes.keys];
        return;
      }
      for (final n in cands.values) {
        _xrayTriedAt[n.id] = now;
      }
      final trial = await tryOnXray(
        cands,
        setEngine: repo.setEngine,
        reapply: () async => reapplyResult(await _apply(checkInUse: false), lastRecovery, lastError),
        serving: () => applier.serving,
        delay: (name) async => api?.delay(name, url: m.url, timeoutMs: m.timeoutMs),
      );
      // Tried again: record only samples proven to belong to the final
      // confirmed deployment and backend; discard stale or unproven ones.
      final cur = applier.serving;
      for (final name in cands.keys) {
        if (trial.unknown.contains(name) || trial.stale.contains(name) || cur == null) {
          _removeDelay(name);
          continue;
        }
        final nid = cur.nodeIdOf(name);
        if (nid == null) {
          _removeDelay(name);
          continue;
        }
        final curBackend = cur.xrayNodeIds.contains(nid) ? Backend.xray : Backend.mihomo;
        if (trial.onXray.containsKey(name)) {
          if (curBackend == Backend.xray) {
            _recordDelay(name, trial.onXray[name]!, cur);
          } else {
            _removeDelay(name);
          }
        } else if (trial.onMihomo.containsKey(name)) {
          if (curBackend == Backend.mihomo) {
            _recordDelay(name, trial.onMihomo[name]!, cur);
          } else {
            _removeDelay(name);
          }
        } else {
          _recordDelay(name, -1, cur);
        }
      }
      dataRevision++;
      if (trial.onXray.isNotEmpty) {
        _notices.add(tr('「{0}」用 mihomo 连不上，已自动改由 Xray 内核运行', [trial.onXray.keys.join('」「')]));
      }
      await refreshGroups();
    });
    return left;
  }

  /// After connecting or switching: the node the main group is using right
  /// now gets one test, so a node only Xray reaches is switched automatically,
  /// and DNS hijack / poisoning is detected or advised before the user decides
  /// the node is broken.
  Future<void> _checkNodeInUse() async {
    final a = api;
    if (a == null) return;
    var name = primaryGroup?.now;
    for (var hops = 0; name != null && hops < 8; hops++) {
      final g = groups.where((x) => x.name == name).firstOrNull;
      if (g == null) break;
      name = g.now;
    }
    final n = name == null ? null : nodeByName[name];
    if (n == null) return;
    final xrayEligible =
        !applier.xrayPluginMissing && n.engine == engineAuto && canRetryOnXray(_capabilityOf(n));
    final dnsEligible = !demoMode && bareDomainHostForNode(n) != null;
    if (!xrayEligible && !dnsEligible) return;
    final m = _measuring(a);
    final d = await a.delay(name!, url: m.url, timeoutMs: m.timeoutMs);
    if ((d ?? -1) > 0 || !_stillRuns(m)) return;
    final left = await _autoEngine([name], m);
    if (dnsEligible && left != null) await _diagnoseFailedNodes(left, m, allowAutoSwitch: true);
  }

  List<String> _runningProxyServerNameservers() {
    final dns = gen?.config['dns'];
    if (dns is! Map) return const [];
    final psn = dns['proxy-server-nameserver'];
    if (psn is! List) return const [];
    return [for (final x in psn) x.toString().trim().toLowerCase()];
  }

  /// Smart DNS self-healing & poisoning advisor:
  /// - If local UDP/53 DNS is hijacked/broken (or system DNS conflicts with
  ///   direct overseas DoH), trials the matching DoH preset and keeps it ONLY
  ///   when the failed node actually recovers (`delay > 0`); otherwise rolls
  ///   back cleanly to `system`.
  /// - If a bare WireGuard/OpenVPN or commercial VPN domain cannot be fixed
  ///   automatically on an unflipped network, emits a one-time actionable
  ///   [DnsAdvisory] prompting the user to set a chained front proxy.
  ///
  /// [failed] failed when measured by [m]. The node diagnosed is the one
  /// [m]'s deployment runs ([_tested]): its id, protocol, host and
  /// config are of that deployment. The probe runs outside [_guard]; the
  /// trial and the way back each wait their turn there. Every step, and the
  /// result (a kept preset, an advisory), needs what the diagnosis speaks
  /// about to still serve: the deployment [m] measured or one this
  /// diagnosis deployed in its place, with the DNS setting it runs with,
  /// and the node unchanged. A change the user made meanwhile is never
  /// overwritten, and an advisory about something that no longer runs is
  /// not shown. A deployment not made here is only advised about.
  Future<void> _diagnoseFailedNodes(List<String> failed, _Measured m, {required bool allowAutoSwitch}) async {
    if (demoMode || _dnsGuardBusy || !running || failed.isEmpty || !_stillRuns(m)) return;
    _dnsGuardBusy = true;
    try {
      // On a deployment not made here the stored node is all there is.
      Future<Map<String, Node>> diagnosed(List<String> names) async => m.at == null
          ? {for (final name in names) name: ?nodeByName[name]}
          : await _tested(m, names);

      // One read for all; the one picked is read again before each step.
      (String name, Node node, String host)? pick;
      for (final MapEntry(key: name, value: n) in (await diagnosed(failed)).entries) {
        final host = bareDomainHostForNode(n);
        if (host == null) continue;
        final proto = n.type.toLowerCase();
        final highPriority = proto == 'wireguard' || proto == 'openvpn' || isLikelyCommercialVpnHost(host);
        pick ??= (name, n, host);
        if (highPriority) {
          pick = (name, n, host);
          break;
        }
      }
      if (pick == null || !_stillRuns(m)) return;
      final (nodeName, node, host) = pick;

      final psn = _runningProxyServerNameservers();
      final isSystemOnly = psn.length == 1 && psn.first == 'system';
      final usingCustomCnDoh = !isSystemOnly &&
          psn.any((s) => s.contains('223.5.5.5') || s.contains('223.6.6.6') || s.contains('doh.pub') || s.contains('119.29.29.29'));
      final now = DateTime.now();
      final cooldownOk = _dnsAutoTriedAt == null || now.difference(_dnsAutoTriedAt!) >= const Duration(minutes: 10);
      // What runs must be known to be changed automatically (an adopted or
      // unknown deployment is only diagnosed).
      final canAutoSwitch = allowAutoSwitch && m.at != null && settings.dnsYaml == null && isSystemOnly && cooldownOk;

      if (!canAutoSwitch && _dnsAdvisedNodeIds.contains(node.id)) return;

      final hasFrontCandidates = nodeByName.values.any(
        (other) => other.id != node.id && other.type.toLowerCase() != 'http',
      );

      final prevDnsYaml = settings.dnsYaml;
      var triedPreset = false;
      // What the diagnosis speaks about: what [m] measured (a deployment of
      // this process, or an adopted core that is only advised about), then
      // each deployment it puts in its place, with the DNS setting it runs
      // with. Null once that is unknown: a step of the trial left no
      // deployment of this process with its controller attached (the trial
      // and its restore refused, no endpoint), which is never taken for
      // what was measured, nor for a recovery.
      ({_Measured on, String? dns})? own = (on: m, dns: prevDnsYaml);
      bool owns() => own != null && _stillRuns(own!.on) && settings.dnsYaml == own!.dns;
      void deployed(String? dns) {
        final (a, at) = (api, applier.serving);
        own = a == null || at == null
            ? null
            : (on: (api: a, at: at, seq: applier.attemptSeq, url: m.url, timeoutMs: m.timeoutMs), dns: dns);
      }
      Future<bool> stillAbout() async {
        if (!owns()) return false;
        final n = (await diagnosed([nodeName]))[nodeName];
        return n != null && n.id == node.id && bareDomainHostForNode(n) == host && owns();
      }
      final outcome = await runDnsGuard(
        nodeName: nodeName,
        node: node,
        host: host,
        canAutoSwitchPreset: canAutoSwitch,
        usingCustomCnDoh: usingCustomCnDoh,
        hasFrontCandidates: hasFrontCandidates,
        recentLogLines: [for (final l in recentLogs) l.payload],
        probe: dnsProbeOverride ?? probeDnsHealth,
        applyPreset: (preset) async {
          var ok = false;
          await _guard(() async {
            if (!await stillAbout()) return;
            if (preset == null) {
              // The way back: only from a trial of this diagnosis.
              if (own!.dns == prevDnsYaml) return;
              settings.dnsYaml = prevDnsYaml;
              ok = await _apply(checkInUse: false);
              if (ok) deployed(prevDnsYaml);
              return;
            }
            if (own!.dns != prevDnsYaml) return;
            triedPreset = true;
            // Only change `proxy-server-nameserver` (node endpoint resolution);
            // never overwrite `direct-nameserver` / `nameserver` so domestic
            // apps (WeChat, Xiaohongshu, Weibo) are never routed to overseas CDNs.
            final psn = switch (preset) {
              DnsPreset.overseasDoh => const ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
              DnsPreset.cnDoh => const ['https://223.5.5.5/dns-query', 'https://doh.pub/dns-query'],
              DnsPreset.system => const ['system'],
            };
            final value = toYaml(defaultDnsWithProxyServerNameservers(psn, ipv6: settings.ipv6));
            final row = applier.serving?.rowId;
            settings.dnsYaml = value;
            try {
              // The preset must also take effect (a subscription's own
              // `dns:` may shadow it when `dnsForce` is off), on a
              // deployment this diagnosis can go on speaking about.
              if (await _apply(checkInUse: false) && _runningProxyServerNameservers().join() != 'system') {
                deployed(value);
                ok = owns();
              }
            } finally {
              if (!ok && settings.dnsYaml != value) {
                // The user set the DNS while the trial deployed: the setting
                // and what runs next are theirs. Nothing is put back, and
                // the diagnosis owns nothing more.
                own = null;
              } else if (!ok) {
                // Refused, without effect, unattached or thrown: the setting
                // is the user's again, and so is what runs if a deployment
                // with the trial setting was committed. When that fails too,
                // nothing this diagnosis owns runs any more.
                settings.dnsYaml = prevDnsYaml;
                if (applier.serving?.rowId != row && await _apply(checkInUse: false)) deployed(prevDnsYaml);
              }
            }
          });
          return ok;
        },
        // Through the controller of what the diagnosis speaks about, as [m]
        // was measured.
        delay: (name) async => owns() ? own!.on.api.delay(name, url: m.url, timeoutMs: m.timeoutMs) : null,
      );

      if (triedPreset) _dnsAutoTriedAt = DateTime.now();
      // The probe ran outside the queue: what it found is shown only about
      // what still runs.
      if (!await stillAbout()) return;
      if (outcome.switchedPreset != null) {
        _recordDelay(nodeName, outcome.delayMs!, applier.serving);
        await refreshGroups();
        final msg = outcome.switchedPreset == DnsPreset.overseasDoh
            ? tr('检测到系统 DNS 返回异常地址，已自动切换为「海外 DoH」并恢复连接')
            : tr('检测到本地 DNS 异常，已自动切换为「国内防劫持 DoH」并恢复连接');
        _notices.add(msg);
      } else if (outcome.advisory != null && _dnsAdvisedNodeIds.add(outcome.advisory!.nodeId)) {
        _dnsAdvisories.add(outcome.advisory!);
      }
    } catch (_) {
      // Never surface background DNS probe errors as fatal connection errors.
    } finally {
      _dnsGuardBusy = false;
      notifyListeners();
    }
  }

  /// F-RUN-2. Managed by the app (mihomo's embed mode refuses PATCH /configs).
  Future<void> setRunMode(String mode) async {
    settings.runMode = mode;
    await reapply();
  }

  /// The group shown as "默认出口" on the home page (SPEC §7): the profile's
  /// primary group, else the target of MATCH, else the first group.
  ProxyGroup? get primaryGroup {
    if (groups.isEmpty) return null;
    final want = active?.primaryGroup;
    if (want != null) {
      final g = groups.where((g) => g.name == want).firstOrNull;
      if (g != null) return g;
    }
    final m = gen?.matchTarget;
    return groups.where((g) => g.name == m).firstOrNull ?? groups.first;
  }

  /// Follows a group's current choice down to a leaf ("节点选择 → 自动选择 → 香港 01").
  List<String> chainOf(String group) {
    final byName = {for (final g in groups) g.name: g};
    final out = <String>[];
    var cur = byName[group]?.now;
    while (cur != null && !out.contains(cur)) {
      out.add(cur);
      cur = byName[cur]?.now;
    }
    return out;
  }

  /// Every proxy (not group, not DIRECT / REJECT) reachable from [group].
  List<String> leavesOf(String group) {
    final byName = {for (final g in groups) g.name: g};
    final out = <String>[];
    final seen = <String>{};
    void walk(String name) {
      if (!seen.add(name)) return;
      final g = byName[name];
      if (g == null) {
        if (!builtinOutbounds.contains(name)) out.add(name);
        return;
      }
      g.members.forEach(walk);
    }

    walk(group);
    return out;
  }

  /// Earth mode: makes [leaf] the exit of the primary group, selecting along
  /// the shortest path of groups that leads to it ("节点选择 → 香港 → HK 01").
  Future<void> selectLeaf(String leaf) async {
    final root = primaryGroup;
    if (root == null) return;
    final byName = {for (final g in groups) g.name: g};
    final prev = <String, String>{};
    final queue = [root.name];
    final seen = {root.name};
    while (queue.isNotEmpty) {
      final cur = queue.removeAt(0);
      if (cur == leaf) break;
      for (final m in byName[cur]?.members ?? const <String>[]) {
        if (!seen.add(m)) continue;
        prev[m] = cur;
        if (byName.containsKey(m) || m == leaf) queue.add(m);
      }
    }
    if (!prev.containsKey(leaf)) return;
    final steps = <(String, String)>[];
    for (var n = leaf; prev[n] != null; n = prev[n]!) {
      steps.add((prev[n]!, n));
    }
    // Innermost first, so the outer group switches to a group already set.
    for (final (g, m) in steps) {
      final grp = byName[g];
      if (grp == null || (!grp.isSelect && !grp.isAuto) || grp.now == m) continue;
      await select(g, m);
    }
  }

  /// Tests a set of proxies a few at a time, all on what ran when the first
  /// started: the rest is dropped once that changes.
  Future<void> testMany(List<String> names) async {
    final a = api;
    if (a == null) return _testOffline(names);
    final m = _measuring(a);
    final k = settings.testConcurrency.clamp(1, 64);
    final failed = <String>[];
    for (var i = 0; i < names.length; i += k) {
      final r = await _measure(m, names.skip(i).take(k));
      if (r == null) return;
      failed.addAll([for (final e in r.entries) if (e.value <= 0) e.key]);
    }
    if (failed.isNotEmpty) await _autoEngine(failed, m);
  }

  // ---------------------------------------------------------------- profiles

  /// Makes a profile current. The library card means "the whole library".
  Future<void> setActive(int id) => _switchTo(id, solo: null);

  /// docs/M3.3.md R6: run a single own node (library rules, only this node).
  Future<void> activateNode(int nodeId) async => _switchTo(libraryId ?? await repo.libraryId(), solo: nodeId);

  Future<void> _switchTo(int id, {required int? solo}) => _command(
      HostCommand.switchProfile, {'profileId': id, 'solo': solo}, () => _switchNow(id, solo: solo));

  Future<void> _switchNow(int id, {required int? solo}) => (() async {
        // What runs now, to come back to if the new choice cannot run
        // (review 0.7.5 #2, M1-WIN-01): the selection the user had, and the
        // exact deployment the core was serving — never another stored row.
        final prevId = active?.id;
        final prevSolo = profiles.where((p) => p.id == libraryId).firstOrNull?.soloNode;
        final prevGen = gen;
        // Attempts made by this switch have a higher sequence number.
        final seqBefore = applier.attemptSeq;
        Future<void> restoreSelection() async {
          if (libraryId != null) await repo.setSolo(libraryId!, prevSolo);
          if (prevId != null) await repo.setActive(prevId);
          await refreshProfiles();
        }

        if (id == libraryId) await repo.setSolo(id, solo);
        await repo.setActive(id);
        if (core is AndroidCore) await (core as AndroidCore).ackCardPick(null);
        await refreshProfiles();
        final wasRunning = core.isRunning;
        bool ok;
        try {
          // The new profile's rule sets would otherwise be downloaded by the
          // core during the reload, which then blocks until they arrive.
          if (wasRunning) {
            switching = true;
            notifyListeners();
            try {
              await prefetchRuleSets(this, viaProxy: Platform.isAndroid ? null : _viaProxy);
            } finally {
              switching = false;
            }
          }
          ok = await _apply();
        } catch (_) {
          if (wasRunning) {
            // Decide from the attempt's recorded phase whether the core was
            // changed (P1-01), never from object identity.
            final a = applier.lastAttempt;
            final mine = a != null && a.seq > seqBefore ? a : null;
            if (mine == null || !mine.coreTouched) {
              // The core was not touched: the previous selection still runs.
              await restoreSelection();
            } else if (mine.phase == DeployPhase.committed) {
              // The new deployment was committed and a later step failed:
              // put the exact previous deployment and selections back.
              _recovering = true;
              notifyListeners();
              try {
                lastRecovery = await applier.rollBack(mine);
              } finally {
                _recovering = false;
              }
              if (lastRecovery!.restored) {
                gen = prevGen;
                await restoreSelection();
                await _attach();
              } else if (lastRecovery!.attempted) {
                // What runs is unknown (runtime facts); the user's previous
                // choice stays selected.
                await restoreSelection();
              }
              // Without evidence of what ran before, the new deployment
              // (proven healthy) stays and the selection keeps matching it.
            } else {
              // ConfigApplier already compensated (rolled back or failed to).
              lastRecovery = mine.recovery;
              await restoreSelection();
            }
          }
          rethrow;
        }
        if (!ok && wasRunning) {
          final why = lastError ?? '';
          // The user's previous choice stays selected in every case; what
          // the core runs is said separately (runtime facts).
          await restoreSelection();
          final r = lastRecovery;
          if (r == null || r.complete) {
            lastError = tr('切换没有生效，仍在使用原来的配置：{0}', [why]);
          } else if (r.restored && r.recordError != null) {
            lastError = tr('切换没有生效：{0}。内核已恢复原来的配置，但记录没有更新：{1}', [why, r.recordError]);
          } else if (r.restored) {
            lastError = tr('切换没有生效：{0}。原来的配置已恢复，但这些策略组的选择没有恢复：{1}',
                [why, r.selectionIssues.join('；')]);
          } else if (!r.attempted) {
            lastError = tr('切换没有生效：{0}。无法确认内核现在运行的配置，建议断开后重新连接', [why]);
          } else {
            lastError = tr('切换没有生效：{0}。恢复原来的配置也失败：{1}。内核现在运行的配置无法确认，建议断开后重新连接',
                [why, r.error ?? '']);
          }
        }
      })();

  /// A failed switch is putting the previous deployment back.
  bool _recovering = false;

  /// The core is back on the previous deployment but the database could
  /// not record it: try the record again (the core is not touched).
  Future<void> retryRecoveryRecord() => _guard(() async {
        final a = applier.lastAttempt;
        final r = lastRecovery;
        if (a == null || r == null || r.recordError == null || !identical(a.recovery, r)) return;
        lastRecovery = await applier.retryRecord(a);
        final err = lastRecovery?.recordError;
        if (err != null) lastError = err;
      });

  /// The last failed switch's restore attempt while it still describes the
  /// running core; null after a successful apply or a disconnect.
  RecoveryResult? lastRecovery;

  /// M2-ENG-01: the engine diagnoses of the last failed deployment ([lastError]
  /// shows them explained); empty after one that succeeded.
  List<EngineIssue> lastIssues = const [];

  /// What the app can prove about the core and the takeover resources
  /// (docs/architecture/runtime-contract.md §3). Read-only: the existing
  /// paths keep writing every resource (slice M1-WIN-01).
  RuntimeFacts get runtimeFacts {
    final coreState = switch (status.state) {
      _ when _recovering => ResourceState.unknown,
      // Until the core shows the exit (or a core runs again): it may still run.
      _ when core.exitUnconfirmed => ResourceState.unknown,
      CoreState.starting => ResourceState.starting,
      CoreState.stopping => ResourceState.stopping,
      CoreState.running when lastRecovery?.attempted == true && !lastRecovery!.restored => ResourceState.unknown,
      CoreState.running when applier.lastAttempt?.phase == DeployPhase.rollbackFailed => ResourceState.unknown,
      CoreState.running => ResourceState.on,
      _ => core.isRunning ? ResourceState.unknown : ResourceState.off,
    };
    final proxyWanted = core.supportsSystemProxy && settings.systemProxy && core.isRunning;
    final conflict = sysProxyConflict;
    final unsure = _sysProxyUnsure;
    final obs = sysProxyObserved;
    final systemProxy = conflict != null
        ? ResourceFact(
            requested: proxyWanted,
            observed: ResourceState.unknown,
            reason: conflict.unknownOwner
                ? tr('旧版备份无法证明 {0} 是 MimoX 写的，没有自动恢复', [conflict.unknown.join('、')])
                : conflict.unresolved
                    ? tr('上次设置系统代理没有完成（{0}），无法确认 {1} 是谁写的，没有自动恢复',
                        [conflict.reason, conflict.unknown.join('、')])
                    : tr('MimoX 的设置（{0}）和其他程序的修改（{1}）混在一起，没有自动恢复',
                        [conflict.ours.join('、'), conflict.external.join('、')]),
          )
        : unsure != null
            ? ResourceFact(requested: proxyWanted, observed: ResourceState.unknown, reason: unsure)
            : _sysProxyPort != null && _heldButNotSeen(obs) != null
            // MimoX set it, but the OS no longer shows (or cannot show) its values.
            ? ResourceFact(requested: proxyWanted, observed: ResourceState.unknown, reason: _heldButNotSeen(obs))
            : ResourceFact(
                requested: proxyWanted,
                observed: _sysProxyPort != null ? ResourceState.on : ResourceState.off,
                reason: proxyWanted && _sysProxyPort == null ? _sysProxyProblem : null,
              );
    final captureWanted = _tunWanted && core.isRunning;
    final cp = _captureProblem;
    final captureOn = settings.desktopProxify && !settings.desktopTun
        ? (tunStatus.proxify || (tunStatus.running && tunStatus.only))
        : (tunStatus.running && !tunStatus.only);
    // A stop the service did not confirm counts even when capture is no
    // longer wanted: it may still be capturing.
    final cpApplies = cp != null && (captureWanted || cp.state == ResourceState.unknown);
    final capture = ResourceFact(
      requested: captureWanted,
      observed: cpApplies
          ? cp.state
          : (tunStatus.running || tunStatus.proxify)
              ? (captureOn || !captureWanted ? ResourceState.on : ResourceState.unknown)
              : ResourceState.off,
      reason: cpApplies ? cp.reason : null,
    );
    return RuntimeFacts(
      core: coreState,
      serving: coreState == ResourceState.on ? applier.serving : null,
      systemProxy: systemProxy,
      capture: capture,
      recovery: lastRecovery,
      recovering: _recovering,
      osSystemProxy: obs,
    );
  }

  /// Why MimoX's own system proxy is not confirmed by the last OS read;
  /// null when the read shows MimoX's values (or nothing was read).
  String? _heldButNotSeen(SysProxyObservation? o) => switch (o) {
        null => null,
        SysProxyObservation(on: null) => tr('无法读取系统代理：{0}', [o.error ?? '']),
        SysProxyObservation(owner: SysProxyOwner.mimox) => null,
        SysProxyObservation(owner: SysProxyOwner.external) => tr('系统代理已被其他程序改为 {0}', [o.target]),
        SysProxyObservation(owner: SysProxyOwner.none) => tr('系统代理已被关闭'),
        _ => tr('系统代理已不全是 MimoX 的设置'),
      };

  /// True while a profile switch prefetches rule sets (shown on the home page).
  bool switching = false;

  Future<UpdateReport?> addSubscription(String url, {String? userAgent}) async {
    UpdateReport? report;
    await _guard(() async {
      final id = await repo.createSubscription(url: url.trim(), userAgent: userAgent ?? 'clash.meta');
      try {
        report = await repo.refreshSubscription(id, currentProxy: () => _viaProxy);
      } finally {
        await refreshProfiles();
      }
    });
    return report;
  }

  Future<UpdateReport?> updateSubscription(int id) async {
    UpdateReport? report;
    await _guard(() async {
      try {
        report = await repo.refreshSubscription(id, currentProxy: () => _viaProxy);
      } finally {
        await refreshProfiles();
      }
      if (await _affectsActive(id)) await _apply();
    });
    return report;
  }

  /// Whether updating subscription [id] changes what runs: the active
  /// profile is it or borrows its rules (SPEC §3.8.2), or the running config
  /// uses one of its nodes (picked into the node library, added to a group)
  /// or a node that the update removed (review 0.7.5 #8).
  Future<bool> _affectsActive(int id) async {
    final a = active;
    if (a == null) return false;
    if (a.id == id || a.ruleSource == 'borrow:$id') return true;
    final used = gen?.nodeIdByName.values.toSet() ?? const <int>{};
    if (used.isEmpty) return false;
    if ((await repo.nodesOf(id)).any((n) => used.contains(n.id))) return true;
    for (final n in used) {
      if (await repo.node(n) == null) return true;
    }
    return false;
  }

  /// F-PRO-2: updates due subscriptions in the background while the app runs.
  /// Failures stay on the card (`last_error`); nothing running is touched.
  Future<void> runAutoUpdate() async {
    if (!settings.autoUpdate || busy) return;
    final gen = repo.generation;
    final due = await repo.dueSubscriptions(DateTime.now());
    var touchedActive = false;
    for (final p in due) {
      if (repo.generation != gen) return;
      try {
        await repo.refreshSubscription(p.id, currentProxy: () => _viaProxy);
        if (repo.generation != gen) return;
        touchedActive |= await _affectsActive(p.id);
      } on StaleRefreshException {
        return;
      } catch (_) {
        // recorded in last_error by the repo
      }
    }
    if (repo.generation != gen) return;
    if (due.isNotEmpty) await refreshProfiles();
    if (touchedActive) await reapply();
  }

  Future<List<String>> deleteProfile(int id) async {
    var reverted = const <String>[];
    await _guard(() async {
      if (id == libraryId) throw StateError(tr('节点库不能删除'));
      final wasActive = active?.id == id;
      final affected = wasActive || await _affectsActive(id);
      reverted = await repo.deleteProfile(id);
      if (wasActive && libraryId != null) await repo.setActive(libraryId!);
      await refreshProfiles();
      if (affected || reverted.contains(active?.name)) await _apply();
    });
    return reverted;
  }

  Future<void> saveProfileSettings(int id,
          {String? name, String? url, String? userAgent, bool? autoUpdate, int? intervalMin, bool? useProxy}) =>
      _guard(() async {
        await repo.updateProfileSettings(id,
            name: name, url: url, userAgent: userAgent, autoUpdate: autoUpdate, intervalMin: intervalMin, useProxy: useProxy);
        await refreshProfiles();
      });

  /// F-PRO-4: subscription downloads go through the local mixed port while connected.
  String? get _viaProxy => running ? '127.0.0.1:${settings.mixedPort}' : null;

  Future<void> setPrimaryGroup(String? name) async {
    final p = active;
    if (p == null) return;
    await (db.update(db.profiles)..where((x) => x.id.equals(p.id))).write(ProfilesCompanion(primaryGroup: Value(name)));
    await refreshProfiles();
  }

  // ---------------------------------------------------------------- borrowing (SPEC §3.8.2)

  Future<void> setRuleSource(int profileId, String source) => _guard(() async {
        await repo.setRuleSource(profileId, source);
        await refreshProfiles();
        if (active?.id == profileId) await _apply();
      });

  Future<void> setBorrowEntry(int profileId, String group, BorrowMode mode, {List<int> nodeIds = const []}) =>
      _guard(() async {
        await repo.setBorrowEntry(profileId, group, mode, nodeIds: nodeIds);
        if (active?.id == profileId) await _apply();
      });

  Future<void> resetBorrowEntry(int profileId, String group) => _guard(() async {
        await repo.resetBorrowEntry(profileId, group);
        if (active?.id == profileId) await _apply();
      });

  // ---------------------------------------------------------------- nodes

  /// Runs a node edit, then re-applies so the running config shows it.
  Future<void> editNodes(Future<void> Function() body) => _guard(() async {
        await body();
        dataRevision++;
        await _apply();
        notifyListeners();
      });

  /// Name of the single own node in use, when the library runs one node.
  String? soloName;

  /// Name shown for the current profile ("节点库", a node, or the profile's).
  String get activeLabel {
    final p = active;
    if (p == null) return tr('未选择配置');
    if (p.kind != 'library') return p.name;
    return soloName ?? tr('节点库');
  }

  Future<void> reorderNodes(List<int> ids) => editNodes(() => repo.reorderNodes(ids));
  Future<void> addLibraryPick(int nodeId) => editNodes(() => repo.addLibraryPick(nodeId));
  Future<void> removeLibraryPick(int nodeId) => editNodes(() => repo.removeLibraryPick(nodeId));

  /// Bumped whenever nodes, picks or profiles change, so pages that cache
  /// database reads know when to reload.
  int dataRevision = 0;

  /// docs/M3.2.md R7.
  Future<void> setLibraryPicks(List<int> nodeIds) => editNodes(() => repo.setLibraryPicks(nodeIds));

  // ---------------------------------------------------------------- import (SPEC §2.2 F-IMP-8)

  /// Imports the confirmed preview items. Nodes become own nodes (自建节点)
  /// and, when [addToLibrary] is set, are also added to the node library.
  /// Subscriptions are imported as they are.
  ///
  /// [ambiguousAsProxy] holds the line numbers of ambiguous http(s) URLs the
  /// user marked as "HTTP proxy"; the others are treated as subscriptions.
  Future<String> confirmImport(
    List<ImportItem> items, {
    bool addToLibrary = false,
    Set<int> ambiguousAsProxy = const {},
    String? subscriptionName,
  }) async {
    final nodes = <NodeInput>[
      for (final i in items)
        if (i.kind == ImportKind.node) NodeInput(i.node!, raw: i.source, xray: i.xray, xrayOnly: i.xrayOnly),
      // SPEC F-IMP-6: the outbounds of an Xray config run on Xray by default;
      // the ones mihomo can also read can be switched over.
      for (final i in items)
        if (i.kind == ImportKind.xrayJson)
          for (final n in i.xrayJson!.nodes)
            NodeInput(n.mihomo ?? xraySummary(n.outbound, name: n.name), xray: n.outbound, xrayOnly: n.mihomo == null, engine: engineAutoXray),
      for (final i in items)
        if (i.kind == ImportKind.singboxJson)
          for (final (idx, spec) in i.singboxJson!.nodes.indexed)
            NodeInput(spec, xray: i.singboxJson!.xrays[idx]),
    ];
    final subs = <String>[
      for (final i in items)
        if (i.kind == ImportKind.subscriptionUrl || (i.kind == ImportKind.ambiguousUrl && !ambiguousAsProxy.contains(i.line)))
          i.source,
    ];
    final errors = <String>[];
    for (final i in items) {
      if (i.kind == ImportKind.ambiguousUrl && ambiguousAsProxy.contains(i.line)) {
        try {
          nodes.add(NodeInput(parseShareLink(i.source)));
        } on FormatException catch (e) {
          errors.add(tr('第 {0} 行：{1}', [i.line, e.message]));
        }
      }
    }
    var added = 0;
    await _guard(() async {
      if (nodes.isNotEmpty) {
        final ids = await repo.addNodesToLibrary(nodes, pick: false);
        added = ids.length;
        if (addToLibrary) {
          for (final id in ids) {
            await repo.addLibraryPick(id);
          }
        }
      }
      final suggestedName = subscriptionName?.trim();
      for (final url in subs) {
        try {
          final id = await repo.createSubscription(
            url: url,
            name: subs.length == 1 && suggestedName != null && suggestedName.isNotEmpty ? suggestedName : null,
          );
          await repo.refreshSubscription(id, currentProxy: () => _viaProxy);
        } catch (e) {
          errors.add(tr('订阅导入失败：{0}', [e]));
        }
      }
      await refreshProfiles();
      await _apply();
    });
    return [
      if (added > 0) addToLibrary ? tr('已导入 {0} 个自建节点，并加入节点库', [added]) : tr('已导入 {0} 个自建节点', [added]),
      ...errors,
    ].join('\n');
  }

  /// Saves a node built in the form editor to the library (F-PRX-7).
  Future<void> createNode(ProxyMap spec, {bool addToLibrary = false}) => editNodes(() async {
        final ids = await repo.addToLibrary([spec], pick: false);
        if (addToLibrary) await repo.addLibraryPick(ids.single);
      });

  /// F-PRX-7: a node filled in by hand (NodeBuilderPage). [mihomo] is null
  /// when only Xray can run it; [engine] is 'auto' for the recommended core.
  Future<void> createBuiltNode({
    ProxyMap? mihomo,
    XrayOutbound? xray,
    required String name,
    required String engine,
    required bool addToLibrary,
  }) =>
      editNodes(() async {
        final input = mihomo != null
            ? NodeInput(mihomo, xray: xray, engine: engine)
            : NodeInput(xraySummary(xray!, name: name), xray: xray, xrayOnly: true, engine: engine);
        final ids = await repo.addNodesToLibrary([input], pick: false);
        if (addToLibrary) await repo.addLibraryPick(ids.single);
      });

  /// F-PRX-12: run a node on mihomo or on the Xray plugin.
  Future<void> setNodeEngine(int nodeId, String engine) => editNodes(() => repo.setEngine(nodeId, engine));

  /// SPEC §3.10: edits the Xray outbound of a library node.
  Future<void> saveXrayOutbound(int nodeId, Map<String, Object?> outbound) =>
      editNodes(() => repo.saveXrayOutbound(nodeId, outbound));

  // ---------------------------------------------------------------- M3 customisation

  /// Runs a change to overrides / rules / additions, then re-applies.
  Future<void> change(Future<void> Function() body) => editNodes(body);

  /// Last script output, by override id (shown in the override editor).
  Map<int, List<String>> scriptLogs = {};

  /// Builds the active profile with [overrides] instead of the stored ones,
  /// without touching the core (override editor preview).
  Future<ApplyOutcome?> preview({List<OverrideItem>? overrides, int? profileId}) async {
    final id = profileId ?? active?.id;
    if (id == null) return null;
    return applier.build(id, managed: settings.managed, overrides: overrides);
  }

  Future<int?> createLocalProfile(String name, String yaml) async {
    int? id;
    await _guard(() async {
      id = await repo.createLocalProfile(name, yaml);
      await refreshProfiles();
    });
    return id;
  }

  Future<UpdateReport?> saveLocalYaml(int id, String yaml) async {
    UpdateReport? r;
    await _guard(() async {
      r = await repo.saveLocalYaml(id, yaml);
      await refreshProfiles();
      if (await _affectsActive(id)) await _apply();
    });
    return r;
  }

  // ---------------------------------------------------------------- geodata

  /// Local file status for `GeoSite.dat` and `geoip.metadb`.
  Future<List<GeodataFileStatus>> geodataInfo() => geodataStatus(mihomoHome(this));

  File geodataFile(String name) =>
      File('${mihomoHome(this).path}${Platform.pathSeparator}$name');

  /// Downloads fresh MetaCubeX GeoData with SHA-256 verification and reloads
  /// mihomo when currently connected.
  Future<List<GeodataFileStatus>> refreshGeodata({
    void Function(String name, int received, int total)? onProgress,
  }) async {
    final home = mihomoHome(this);
    final updated = await updateGeodata(
      home,
      proxyPort: running ? settings.mixedPort : null,
      onProgress: onProgress,
    );
    if (running) await reapply();
    return updated;
  }

  // ---------------------------------------------------------------- backup (F-SET-8)

  /// Writes a backup to a temp file and returns it; encrypted when
  /// [passphrase] is given.
  Future<File> exportBackup({String? passphrase}) async {
    final zip = await buildBackup(db: db, dataDir: dataDir, mihomoHome: mihomoHome(this), settings: settings.export());
    final dir = Directory('${dataDir.path}/backup');
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final plainFile = File('${dir.path}/backup.zip');
    await plainFile.writeAsBytes(zip, flush: true);
    if (passphrase == null) return plainFile;
    final sealed = File('${dir.path}/backup.mimoxbak');
    final err = await core.seal(plainFile.path, sealed.path, passphrase);
    await plainFile.delete();
    if (err != null) throw StateError(tr('加密失败：{0}', [err]));
    return sealed;
  }

  /// True when [bytes] is an encrypted backup (core/tools/seal.go header).
  static bool isSealedBackup(List<int> bytes) =>
      bytes.length > 8 && String.fromCharCodes(bytes.take(8)) == 'MIMOXBK1';

  /// Reads (and decrypts) a backup for the preview; nothing is written yet.
  /// When [requireSealed] is true (e.g. WebDAV cloud restore), plaintext ZIPs
  /// are rejected before reading.
  Future<BackupContents> readBackupBytes(
    List<int> bytes, {
    String? passphrase,
    bool requireSealed = false,
  }) async {
    if (requireSealed && !isSealedBackup(bytes)) {
      throw BackupException(tr('云端文件不是加密的 .mimoxbak 备份，已拒绝恢复'));
    }
    var zip = bytes;
    if (isSealedBackup(bytes)) {
      if (passphrase == null) throw BackupException(tr('这个备份已加密，需要口令'));
      final dir = Directory('${dataDir.path}/backup');
      await dir.create(recursive: true);
      final inF = File('${dir.path}/in.mimoxbak');
      final outF = File('${dir.path}/in.zip');
      await inF.writeAsBytes(bytes, flush: true);
      final err = await core.seal(inF.path, outF.path, passphrase, open: true);
      await inF.delete();
      if (err != null) {
        throw BackupException(err.contains('wrong passphrase') ? tr('口令不对，或者文件已损坏') : err);
      }
      zip = await outF.readAsBytes();
      await outF.delete();
    }
    return readBackup(zip);
  }

  /// Replaces everything with the backup. The core is stopped first.
  Future<void> restore(BackupContents c) => _guard(() async {
        _restoring = true;
        try {
          await _restoreNow(c);
        } finally {
          _restoring = false;
        }
      });

  Future<void> _restoreNow(BackupContents c) async {
        // Requests made before the restore can no longer act (§2
        // catalogEpoch), on either path. The host's new epoch is on disk
        // before anything is replaced.
        try {
          await _host?.rotateEpoch();
        } catch (e) {
          throw StateError(tr('资料没有恢复：新的资料世代没有写入会话日志：{0}', ['$e']));
        }
        _dataEpoch++;
        repo.invalidateInFlight();
        await _releaseSystemProxy();
        await _stopTun(force: true);
        if (core.isRunning || core.exitUnconfirmed) {
          await core.stop();
          _detach();
        }
        await ensureGeodata(mihomoHome(this));
        await restoreBackup(c, db: db, dataDir: dataDir, mihomoHome: mihomoHome(this), settings: settings);
        repo.invalidateInFlight();
        if (core is AndroidCore) {
          await (core as AndroidCore).clearSnapshot();
        }
        applier.xrayPorts.reset();
        _tunPorts.reset();
        _xrayTriedAt.clear();
        _cardSent = null;
        gen = null;
        libraryId = await repo.libraryId();
        await refreshProfiles();
        if (active == null && libraryId != null) {
          await repo.setActive(libraryId!);
          await refreshProfiles();
        }
  }

  // ---------------------------------------------------------------- diagnostics (F-OVR-5)

  /// The config that is running now, from the last successful apply.
  Future<String?> runningConfig() async {
    final last = await (db.select(db.appliedConfigs)
          ..where((c) => c.status.equals('last_good'))
          ..orderBy([(c) => OrderingTerm.desc(c.createdAt)])
          ..limit(1))
        .getSingleOrNull();
    if (last == null) return null;
    final f = File('${dataDir.path}/${last.relPath}');
    return await f.exists() ? f.readAsString() : null;
  }

  Future<List<AppliedConfig>> recentApplies() => (db.select(db.appliedConfigs)
        ..orderBy([(c) => OrderingTerm.desc(c.createdAt)])
        ..limit(30))
      .get();

  /// For the diagnostics page: a short JSON summary of the app state.
  String diagnosticsSummary() => const JsonEncoder.withIndent('  ').convert({
        'status': status.state.name,
        'profile': active?.name,
        'ruleSource': active?.ruleSource,
        'mode': settings.runMode,
        'appMode': settings.appMode.name,
        'groups': groups.length,
        'warnings': lastWarnings,
        'lastError': lastError == null ? null : redact(lastError!),
      });

  /// F-SET-10: exports a redacted diagnostics bundle (.zip) containing
  /// device/runtime info, redacted running config, recent applies, and logs.
  Future<List<int>> exportDiagnosticsBundle() async {
    final cfg = await runningConfig();
    final applies = await recentApplies();
    String? winUpdateLog;
    if (Platform.isWindows && !demoMode) {
      try {
        final f = File('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}updates${Platform.pathSeparator}mimox-update.log');
        if (await f.exists()) winUpdateLog = await f.readAsString();
      } catch (_) {}
    }
    return buildDiagnosticsBundle(
      deviceInfo: {
        'coreState': status.state.name,
        'profile': active == null
            ? null
            : {
                'id': active!.id,
                'name': active!.name,
                'kind': active!.kind,
                'sourceFormat': active!.sourceFormat,
                'ruleSource': active!.ruleSource,
              },
        'settings': {
          'runMode': settings.runMode,
          'uiMode': settings.uiMode.name,
          'mixedPort': settings.mixedPort,
          'allowLan': settings.allowLan,
          'ipv6': settings.ipv6,
          'dnsForce': settings.dnsForce,
          'hasCustomDns': settings.customDns != null,
          'sniffer': settings.sniffer,
          'tunStack': settings.tunStack,
          'tunMtu': settings.tunMtu,
          'appMode': settings.appMode.name,
          'appsCount': settings.apps.length,
          'androidLightweight': settings.androidLightweight,
          'androidLightweightDelaySec': settings.androidLightweightDelaySec,
          'systemProxy': settings.systemProxy,
          'systemProxyActive': systemProxyActive,
          'desktopTun': settings.desktopTun,
          'desktopProxify': settings.desktopProxify,
          'desktopTunStack': settings.desktopTunStack,
          'autoUpdate': settings.autoUpdate,
          'logLevel': settings.logLevel,
        },
        'groupsCount': groups.length,
        'warnings': lastWarnings,
        if (lastError != null) 'lastError': redact(lastError!),
      },
      runningConfigYaml: cfg,
      recentApplies: applies,
      recentLogs: List<LogLine>.of(recentLogs),
      tunStatus: TunService.supported ? tunStatus : null,
      windowsUpdateLog: winUpdateLog,
    );
  }

  /// Set by [dispose]: background work (diagnoses, probes) stops acting
  /// and notifying, and no write starts.
  var _disposed = false;

  /// Completes once [dispose] has closed the session host (what it runs
  /// ends) and let go of the session lock: the data folder is free then.
  Future<void> get closed => _closed ?? Future<void>.value();
  Future<void>? _closed;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final (h, lock) = (_host, _lock);
    _cancelLightweightExit();
    _autoUpdate?.cancel();
    _statusSub?.cancel();
    _detach();
    final streamsDone = _streamsClosing;
    _closed = () async {
      try {
        await h?.close();
      } finally {
        try {
          await lock?.release();
        } finally {
          await streamsDone;
        }
      }
    }();
    _dnsAdvisories.close();
    _notices.close();
    _takeoverNeeds.close();
    core.dispose();
    db.close();
    super.dispose();
  }
}

/// What the session host runs and reads: the existing code paths.
class _HostExecutor implements SessionExecutor {
  _HostExecutor(this.s);
  final AppState s;

  @override
  Future<String?> unavailable(HostCommand command, Map<String, Object?> payload) async {
    if (command != HostCommand.switchProfile) return null;
    final id = payload['profileId']! as int;
    final row = await (s.db.select(s.db.profiles)..where((p) => p.id.equals(id))).getSingleOrNull();
    return row == null ? 'no profile $id' : null;
  }

  @override
  Future<String?> execute(HostCommand command, Map<String, Object?> payload) async {
    await s._guarded(switch (command) {
      HostCommand.connect => s._connectNow,
      HostCommand.disconnect => s._disconnectNow,
      HostCommand.reload => () async => s._apply(),
      HostCommand.switchProfile => () => s._switchNow(payload['profileId']! as int, solo: payload['solo'] as int?),
    });
    return s.lastError;
  }

  @override
  Future<HostObservation> observe() async {
    // The OS is read again, after the writes of the step before.
    await s._sysProxySerial(s._observeSystemProxyNow);
    final f = s.runtimeFacts;
    final d = f.serving;
    // The service's capture, read now; none where there is no service. Only
    // recorded: what the app may stop stays [AppState.tunStatus], from its
    // own writes.
    final capture = !s._tunSupported || demoMode ? null : await s.tunService.captureState();
    return HostObservation(
      core: f.core.name,
      deploymentId: d == null ? null : '${d.rowId}:${d.contentHash}',
      systemProxy: f.systemProxy.observed.name,
      osProxyOwner: s.sysProxyObserved?.owner.name,
      capture: capture?.state,
      captureEvidence: capture?.evidence,
      systemProxyReason: f.systemProxy.uncertain ? f.systemProxy.reason : null,
    );
  }
}
