import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show compute, visibleForTesting;
import 'dart:convert';

import '../core_bridge/core_controller.dart';
import '../core_bridge/mihomo_api.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import '../data/profile_repo.dart';
import '../domain/clash_profile.dart' show tryLoadYamlMap;
import '../domain/generator.dart';
import '../domain/member_ref.dart';
import '../domain/overrides.dart';
import '../domain/xray.dart' show XrayEndpoint;
import '../domain/yaml_writer.dart';
import '../l10n/l10n.dart';
import 'timing.dart';
import 'xray_ports.dart';

typedef _GenerationRequest = ({
  GenInput input,
  Map<int, XrayEndpoint>? xrayEndpoints,
  bool english,
});

// Only pure generation data crosses the isolate boundary. Core calls, database
// writes, port allocation and overrides keep their existing owner and order.
GenResult _generateConfig(_GenerationRequest request) {
  L10n.english = request.english;
  return generateConfig(request.input, xrayEndpoints: request.xrayEndpoints);
}

/// The exact deployed bytes, captured before changing the selected profile.
class AppliedConfigSnapshot {
  const AppliedConfigSnapshot(this.record, this.yaml);
  final AppliedConfig record;
  final String yaml;
}

enum ApplyRecoveryState { unchanged, restored, stopped, failed }

class ApplyRecovery {
  const ApplyRecovery(this.state, {this.error});
  final ApplyRecoveryState state;
  final String? error;
}

class ApplyOutcome {
  ApplyOutcome.ok(this.gen, this.warnings, {this.scriptLogs = const {}, this.appliedConfigId, this.previousConfig})
    : ok = true,
      layer = null,
      error = null,
      recovery = const ApplyRecovery(ApplyRecoveryState.unchanged);
  ApplyOutcome.fail(
    this.layer,
    this.error, {
    this.gen,
    this.warnings = const [],
    this.scriptLogs = const {},
    this.appliedConfigId,
    this.previousConfig,
    this.recovery = const ApplyRecovery(ApplyRecoveryState.unchanged),
  }) : ok = false;

  /// console.log output of script overrides, by override id.
  final Map<int, List<String>> scriptLogs;

  final bool ok;

  /// Which step failed, for the UI (SPEC §3.9 ⑪: show the layer and the item).
  final String? layer;
  final String? error;
  final GenResult? gen;
  final List<String> warnings;
  final int? appliedConfigId;
  final AppliedConfigSnapshot? previousConfig;
  final ApplyRecovery recovery;

  String get failureMessage {
    final cause = tr('{0}：{1}', [layer, error]);
    final recoveryError = recovery.error;
    if (recoveryError == null) return cause;
    return recovery.state == ApplyRecoveryState.stopped
        ? tr('{0}；恢复原配置失败：{1}。连接已停止', [cause, recoveryError])
        : tr('{0}；恢复原配置失败：{1}。当前连接状态无法确认，请手动断开', [cause, recoveryError]);
  }
}

/// Turns a profile into a running config as one transaction (SPEC §3.9):
/// candidate → static check → core check → apply → health check → commit,
/// otherwise roll back to the last config that ran successfully.
class ConfigApplier {
  ConfigApplier(
    this.repo,
    this.core,
    this.dataDir, {
    this.startTimeout = const Duration(seconds: 20),
    this.recoveryTimeout = const Duration(seconds: 5),
  });
  final Duration startTimeout;
  final Duration recoveryTimeout;

  final ProfileRepo repo;
  final CoreController core;
  final Directory dataDir;

  /// Loopback endpoints of the Xray nodes (SPEC §6.4).
  final xrayPorts = XrayPorts();

  AppDb get db => repo.db;

  /// [startRequest] builds the platform start request when the core is idle;
  /// when it is null and the core is idle, only steps ①–⑧ run (dry run).
  Future<ApplyOutcome> apply(
    int profileId, {
    ManagedSettings managed = const ManagedSettings(),
    StartRequest Function(String yaml)? startRequest,
    List<Map<String, Object?>> extraListeners = const [],
    TimingTrace? trace,
    AppliedConfigSnapshot? previousConfig,
  }) async {
    final wasRunning = core.isRunning;
    // Resolve before any reload, and scope the fallback to the actual profile.
    // A missing snapshot cancels the attempt instead of guessing another one.
    final previous = wasRunning ? previousConfig ?? await snapshot(profileId) : null;
    // ①–⑦ candidate + overrides + static checks
    final built = await build(profileId, managed: managed, persistOrphans: true);
    trace?.mark('build.done', {'ok': built.ok});
    if (!built.ok) return built;
    final gen = built.gen!;
    final warnings = built.warnings;
    final logs = built.scriptLogs;
    // The saved choices travel with the config: the core starts on them
    // instead of each group's first member (restoreSelections stays as the
    // check afterwards).
    final yaml = withSelections(withListeners(gen.yaml!, extraListeners), await selectionsFor(profileId, gen));

    // ⑧ core check
    final invalid = await core.validate(yaml);
    trace?.mark('validate.done', {'ok': invalid == null});
    if (invalid != null) return ApplyOutcome.fail(tr('内核检查'), invalid, gen: gen, warnings: warnings, scriptLogs: logs);

    // record the candidate
    final rel = 'applied/${DateTime.now().millisecondsSinceEpoch}.yaml';
    final file = File('${dataDir.path}/$rel');
    await file.parent.create(recursive: true);
    await file.writeAsString(yaml);
    final rowId = await db
        .into(db.appliedConfigs)
        .insert(
          AppliedConfigsCompanion.insert(
            profileId: profileId,
            createdAt: DateTime.now().millisecondsSinceEpoch,
            contentHash: sha256.convert(utf8.encode(yaml)).toString(),
            relPath: rel,
            status: 'candidate',
          ),
        );

    trace?.mark('candidate.written');
    // ⑨–⑪: once a reload is submitted, every later failure (including DB
    // commit exceptions) must account for the core, independently of gen.
    MihomoApi? api;
    var mayHaveChanged = false;
    String? err;
    try {
      if (wasRunning) {
        mayHaveChanged = true;
        err = await core.reload(yaml);
        // An explicit rejection guarantees the old config remains live.
        if (err != null) mayHaveChanged = false;
      } else if (startRequest != null) {
        mayHaveChanged = true;
        final started = await _startAndWait(startRequest(yaml), trace);
        err = started.error;
        mayHaveChanged = started.submitted;
      } else {
        await _setStatus(rowId, 'validated');
        return ApplyOutcome.ok(gen, warnings, scriptLogs: logs);
      }
      trace?.mark('start.wait.done', {'err': err != null});
      if (err == null) {
        final ep = await core.endpoint();
        if (ep == null) {
          err = tr('控制端点不可用');
        } else {
          api = MihomoApi(ep);
          final port = Platform.isAndroid ? null : managed.mixedPort;
          final healthy = await _healthy(api, mixedPort: port);
          trace?.mark('health.done', {'ok': healthy});
          if (!healthy) err = tr('内核启动后 5 秒内没有响应');
        }
      }
      if (err == null) {
        trace?.mark('commit.begin');
        await db.transaction(() async {
          await (db.update(db.appliedConfigs)
                ..where((c) => c.profileId.equals(profileId) & c.status.isIn(['active', 'last_good'])))
              .write(const AppliedConfigsCompanion(status: Value('superseded')));
          await _setStatus(rowId, 'last_good');
        });
      }
    } catch (e) {
      err = e is StateError ? e.message : '$e';
    }
    if (err != null) {
      api?.close();
      if (gen.xrayPlugin != null) xrayPorts.reset();
      return _failed(rowId, gen, warnings, logs, err, previous, mayHaveChanged: mayHaveChanged);
    }
    // The new config is already live and committed above (with x-mimox-select
    // applied inside the core). Synchronizing remaining selections via REST is
    // best-effort and retried once so a transient API error cannot throw past
    // the commit point and desync UI/DB from the running core.
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          await restoreSelections(api!, profileId, gen);
          break;
        } catch (e) {
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            continue;
          }
          warnings.add(tr('恢复策略组选择失败：{0}', ['$e']));
        }
      }
    } finally {
      api!.close();
    }
    trace?.mark('selections.done');
    return ApplyOutcome.ok(gen, warnings, scriptLogs: logs, appliedConfigId: rowId, previousConfig: previous);
  }

  /// Steps ①–⑦ without touching the core: generation, the override layer
  /// (SPEC §3.9 ④) and the static checks. [overrides] replaces the stored
  /// ones (the override editor's preview).
  Future<ApplyOutcome> build(int profileId,
      {ManagedSettings managed = const ManagedSettings(),
      List<OverrideItem>? overrides,
      bool persistOrphans = false}) async {
    final input = await repo.buildGenInput(profileId, managed: managed, nativeOnly: await core.isEmbedded());
    final xray = persistOrphans
        ? await xrayPorts.forNodes([for (final n in input.nodes) if (n.xray != null) n.id])
        : null;
    final gen = await compute(_generateConfig, (
      input: input,
      xrayEndpoints: xray,
      english: L10n.english,
    ), debugLabel: 'generateConfig');
    final warnings = [for (final w in gen.warnings) '$w'];
    if (gen.xrayPlugin != null && await core.isEmbedded()) {
      final n = (gen.xrayPlugin!['inbounds'] as List?)?.length ?? 0;
      warnings.add(tr('有 {0} 个节点需要 Xray 插件，当前内核不支持，这些节点会连不上', ['$n']));
    }
    if (persistOrphans) {
      if (gen.orphanedAdditionIds.isNotEmpty) {
        await (db.update(db.groupAdditions)..where((a) => a.id.isIn(gen.orphanedAdditionIds)))
            .write(const GroupAdditionsCompanion(orphaned: Value(true)));
      }
      await (db.update(db.groupAdditions)
            ..where((a) =>
                a.profileId.equals(profileId) &
                a.orphaned.equals(true) &
                (gen.orphanedAdditionIds.isEmpty ? const Constant(true) : a.id.isNotIn(gen.orphanedAdditionIds))))
          .write(const GroupAdditionsCompanion(orphaned: Value(false)));
    }
    if (!gen.ok) {
      return ApplyOutcome.fail(tr('静态检查'), gen.errors.map((e) => e.message).join('\n'), gen: gen, warnings: warnings);
    }
    final items = overrides ?? await repo.overridesFor(profileId);
    if (items.isEmpty) {
      _directDns(gen, managed);
      return ApplyOutcome.ok(gen, warnings);
    }

    final profile = await (db.select(db.profiles)..where((p) => p.id.equals(profileId))).getSingle();
    OverrideResult res;
    try {
      res = await applyOverrides(gen.config, items, profileName: profile.name, script: (js, cfg, name) async {
        if (await core.isEmbedded()) {
          return ScriptOutcome(config: null, logs: const [], error: tr('当前内核不支持 JS 覆写（script）'));
        }
        final o = await core.runScript(js, cfg, name);
        return ScriptOutcome(config: o.config, logs: o.logs, error: o.error);
      });
    } on OverrideError catch (e) {
      return ApplyOutcome.fail(tr('覆写'), '$e', gen: gen, warnings: warnings);
    }
    warnings.addAll(res.notes);
    finalizeConfig(gen, res.config, managed);
    if (!gen.ok) {
      return ApplyOutcome.fail(tr('覆写后检查'), gen.errors.map((e) => e.message).join('\n'),
          gen: gen, warnings: warnings, scriptLogs: res.logs);
    }
    _directDns(gen, managed);
    return ApplyOutcome.ok(gen, warnings, scriptLogs: res.logs);
  }

  /// Named DNS upstream routes bypass the tunnel's mode. In direct mode,
  /// replace known outbound pins while preserving resolver and transport options.
  void _directDns(GenResult gen, ManagedSettings managed) {
    if (managed.mode != 'direct' || gen.config['dns'] is! Map) return;
    final outbounds = {
      ...builtinOutbounds,
      'GLOBAL',
      'RULES',
      for (final key in ['proxies', 'proxy-groups'])
        for (final item in gen.config[key] as List? ?? const [])
          if (item is Map && item['name'] is String) item['name'] as String,
    };
    Object? rewrite(Object? value) {
      if (value is List) return [for (final entry in value) rewrite(entry)];
      if (value is! String) return value;
      final hash = value.indexOf('#');
      if (hash < 0) return value;
      var fragment = value.substring(hash + 1);
      if (fragment.contains('%')) {
        try {
          final ascii = fragment.replaceAllMapped(
            RegExp(r'[^\x00-\x7f]', unicode: true),
            (match) => Uri.encodeComponent(match[0]!),
          );
          fragment = Uri.decodeComponent(ascii);
        } on ArgumentError {
          return value;
        }
      }
      final parts = fragment.split('&');
      var changed = false;
      for (var i = 0; i < parts.length; i++) {
        final part = parts[i];
        if (!part.contains('=') && part != 'DIRECT' && outbounds.contains(part)) {
          parts[i] = 'DIRECT';
          changed = true;
        }
      }
      return changed ? '${value.substring(0, hash + 1)}${parts.join('&')}' : value;
    }

    final dns = Map<String, Object?>.from(gen.config['dns'] as Map);
    for (final key in [
      'nameserver',
      'fallback',
      'default-nameserver',
      'proxy-server-nameserver',
      'direct-nameserver',
    ]) {
      if (dns.containsKey(key)) dns[key] = rewrite(dns[key]);
    }
    for (final key in ['nameserver-policy', 'proxy-server-nameserver-policy', 'direct-nameserver-policy']) {
      if (dns[key] case final Map policy) {
        dns[key] = {for (final entry in policy.entries) entry.key: rewrite(entry.value)};
      }
    }
    gen.config['dns'] = dns;
    gen.yaml = toYaml(managedLayer(gen.config, managed, xray: gen.xrayPlugin));
  }

  Future<void> _setStatus(int id, String status, {String? error}) =>
      (db.update(db.appliedConfigs)..where((c) => c.id.equals(id)))
          .write(AppliedConfigsCompanion(status: Value(status), error: Value(error)));

  /// Captures only the selected running profile's deployed snapshot. Historical
  /// successes from other profiles are not evidence of what is running now.
  Future<AppliedConfigSnapshot> snapshot(int profileId) async {
    final row =
        await (db.select(db.appliedConfigs)
              ..where((c) => c.profileId.equals(profileId) & c.status.isIn(['active', 'last_good']))
              ..orderBy([(c) => OrderingTerm.desc(c.createdAt), (c) => OrderingTerm.desc(c.id)])
              ..limit(1))
            .getSingleOrNull();
    if (row == null) throw StateError(tr('找不到当前配置的成功快照，已取消应用'));
    final file = File('${dataDir.path}/${row.relPath}');
    if (!await file.exists()) throw StateError(tr('当前配置的成功快照文件缺失，已取消应用'));
    return AppliedConfigSnapshot(row, await file.readAsString());
  }

  /// Compensates a committed apply if its caller fails during platform attach.
  /// The caller must pass the receipt from that same serialized apply.
  Future<ApplyOutcome> rollback(ApplyOutcome applied, String error) => _failed(
    applied.appliedConfigId!,
    applied.gen!,
    [...applied.warnings],
    applied.scriptLogs,
    error,
    applied.previousConfig,
    mayHaveChanged: true,
  );

  Future<ApplyOutcome> _failed(
    int rowId,
    GenResult gen,
    List<String> warnings,
    Map<int, List<String>> logs,
    String error,
    AppliedConfigSnapshot? previous, {
    required bool mayHaveChanged,
  }) async {
    // Recover the runtime first: a second storage failure must not skip this.
    final recovery = mayHaveChanged ? await _restore(previous) : const ApplyRecovery(ApplyRecoveryState.unchanged);
    final outcome = ApplyOutcome.fail(
      tr('应用'),
      error,
      gen: gen,
      warnings: warnings,
      scriptLogs: logs,
      recovery: recovery,
      appliedConfigId: rowId,
      previousConfig: previous,
    );
    try {
      await db.transaction(() async {
        await _setStatus(rowId, 'failed', error: outcome.failureMessage);
        if (previous != null && recovery.state == ApplyRecoveryState.restored) {
          await _setStatus(previous.record.id, 'last_good');
        }
      });
    } catch (e) {
      warnings.add(tr('记录应用失败状态时出错：{0}', ['$e']));
    }
    return outcome;
  }

  Future<ApplyRecovery> _restore(AppliedConfigSnapshot? previous) async {
    String? restoreError;
    if (previous != null) {
      if (core.isRunning) {
        try {
          restoreError = await core.reload(previous.yaml);
          if (restoreError == null) return const ApplyRecovery(ApplyRecoveryState.restored);
        } catch (e) {
          restoreError = '$e';
        }
      } else {
        restoreError = tr('内核已停止，无法恢复原配置');
      }
    }
    // A failed restore leaves the candidate in the core. Stop it and wait for
    // the host's state event; submitting an Android stop is not confirmation.
    StreamSubscription<CoreStatus>? sub;
    try {
      bool terminal(CoreStatus s) => s.state == CoreState.idle || s.state == CoreState.error;
      // A cold start may still be queued when no new state has arrived. Its
      // cached IDLE cannot confirm cancellation; require a fresh host event.
      final freshReceipt = previous == null && core.currentStatus.state == CoreState.idle;
      final stopped = Completer<void>();
      sub = core.status.listen((s) {
        if (terminal(s) && !stopped.isCompleted) stopped.complete();
      });
      await (() async {
        // Cancel STARTING too: isRunning is false before native start completes.
        await core.stop();
        if (!terminal(core.currentStatus) || (freshReceipt && !stopped.isCompleted)) {
          await stopped.future;
        }
        if (!terminal(core.currentStatus)) throw StateError(tr('内核没有确认停止'));
      })().timeout(recoveryTimeout);
      return ApplyRecovery(ApplyRecoveryState.stopped, error: restoreError);
    } catch (e) {
      final stopError = tr('停止内核失败：{0}', ['$e']);
      return ApplyRecovery(
        ApplyRecoveryState.failed,
        error: restoreError == null ? stopError : '$restoreError；$stopError',
      );
    } finally {
      await sub?.cancel();
    }
  }

  Future<({String? error, bool submitted})> _startAndWait(StartRequest req, [TimingTrace? trace]) async {
    final done = Completer<String?>();
    final sub = core.status.listen((s) {
      if (done.isCompleted) return;
      if (s.state == CoreState.running) done.complete(null);
      if (s.state == CoreState.error) done.complete(s.error ?? tr('内核启动失败'));
    });
    try {
      trace?.mark('core.start.submitted');
      final granted = await core.start(req);
      trace?.mark('core.start.returned', {'granted': granted});
      if (!granted) return (error: tr('没有获得 VPN 权限'), submitted: false);
      final r = await done.future.timeout(startTimeout, onTimeout: () => tr('内核启动超时'));
      trace?.mark('core.status.settled', {'ok': r == null});
      return (error: r, submitted: true);
    } finally {
      await sub.cancel();
    }
  }

  /// Runs the production health check with a controlled test clock.
  @visibleForTesting
  Future<bool> checkHealth(
    MihomoApi api, {
    int? mixedPort,
    required DateTime Function() now,
  }) => _healthy(api, mixedPort: mixedPort, now: now);

  /// Within 5 s overall (each request too: a connected request waiting for
  /// its answer used to be able to run past it): the controller answers
  /// and, on desktop, the proxy port takes connections; the system proxy is
  /// pointed at it right after (review 0.7.5 #7).
  Future<bool> _healthy(
    MihomoApi api, {
    int? mixedPort,
    DateTime Function()? now,
  }) async {
    final currentTime = now ?? DateTime.now;
    final deadline = currentTime().add(const Duration(seconds: 5));
    Duration left() => deadline.difference(currentTime());
    var controller = false;
    while (left() > Duration.zero) {
      try {
        if (!controller) controller = await _controllerUp(api, left);
        if (controller && left() > Duration.zero) {
          if (mixedPort != null) {
            final s = await Socket.connect(
              InternetAddress.loopbackIPv4,
              mixedPort,
              timeout: left(),
            );
            s.destroy();
          }
          return left() > Duration.zero;
        }
      } catch (_) {
        // Retry only within the original health-check budget.
      }
      final remaining = left();
      if (remaining <= Duration.zero) break;
      const retryDelay = Duration(milliseconds: 250);
      await Future<void>.delayed(
        remaining < retryDelay ? remaining : retryDelay,
      );
    }
    return false;
  }

  /// The core answers: through mihomo's controller, or for an embedded core
  /// (Concord) that has none, through the JSON-RPC handshake.
  Future<bool> _controllerUp(MihomoApi api, Duration Function() left) async {
    final limit = left();
    if (limit <= Duration.zero) return false;
    try {
      await api.version().timeout(limit);
      return true;
    } catch (_) {
      final remaining = left();
      if (remaining <= Duration.zero) return false;
      final r = await core.rpc('core.hello', {
        'protocol': {'min': 1, 'max': 1},
        'client': {'name': 'mimox', 'version': '1'},
      }).timeout(remaining);
      return !r.containsKey('error');
    }
  }

  /// The stored choice of each group as {group: member name}, for the
  /// groups and members the generated config has.
  Future<Map<String, String>> selectionsFor(int profileId, GenResult gen) async {
    final members = <String, List<String>?>{
      for (final g in (gen.config['proxy-groups'] as List? ?? const []))
        if (g is Map)
          '${g['name']}': g['use'] is List || g['include-all'] == true || g['include-all-providers'] == true
              ? null
              : g['proxies'] is List
              ? [for (final m in g['proxies'] as List) '$m']
              : null,
    };
    final selected = <String, String>{
      for (final e in (await repo.selections(profileId)).entries)
        if (members.containsKey(e.key))
          if (switch (e.value) {
                NodeRef(:final nodeId) => gen.nameByNodeId[nodeId],
                GroupRef(:final name) => name,
                BuiltinRef(:final name) => name,
              }
              case final name?)
            if (members[e.key] == null || members[e.key]!.contains(name)) e.key: name,
    };
    if (!members.containsKey('GLOBAL')) {
      final profile = await (db.select(db.profiles)..where((p) => p.id.equals(profileId))).getSingle();
      final primary = profile.primaryGroup;
      final target = members.containsKey(primary)
          ? primary
          : members.containsKey(gen.matchTarget)
          ? gen.matchTarget
          : members.keys.firstOrNull;
      if (target != null) selected['GLOBAL'] = target;
    }
    return selected;
  }

  /// SPEC §3.6: re-select each group's stored choice by node id. A choice
  /// whose node no longer exists is skipped (the group keeps its default).
  Future<List<String>> restoreSelections(MihomoApi api, int profileId, GenResult gen) async {
    final skipped = <String>[];
    final sels = await repo.selections(profileId);
    if (sels.isEmpty) return skipped;
    final groups = {for (final g in await api.groups()) g.name: g};
    for (final e in sels.entries) {
      final g = groups[e.key];
      if (g == null) continue;
      final name = switch (e.value) {
        NodeRef(:final nodeId) => gen.nameByNodeId[nodeId],
        GroupRef(:final name) => name,
        BuiltinRef(:final name) => name,
      };
      if (name == null || !g.members.contains(name)) {
        skipped.add(e.key);
        continue;
      }
      if (g.now == name) continue;
      try {
        await api.select(e.key, name);
      } on MihomoApiException {
        skipped.add(e.key);
      }
    }
    return skipped;
  }
}

/// Appends the choices under [selectKey] (JSON is valid YAML flow style).
String withSelections(String yaml, Map<String, String> sel) {
  if (sel.isEmpty) return yaml;
  final body = yaml.endsWith('\n') ? yaml : '$yaml\n';
  return '$body$selectKey: ${jsonEncode(sel)}\n';
}

/// Adds the app's own listeners (desktop TUN, M5) after the config's own.
String withListeners(String yaml, List<Map<String, Object?>> extra) {
  if (extra.isEmpty) return yaml;
  final m = tryLoadYamlMap(yaml);
  if (m == null) return yaml;
  m['listeners'] = [...(m['listeners'] as List? ?? const []), ...extra];
  return toYaml(m);
}
