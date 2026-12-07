import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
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
import '../domain/yaml_writer.dart';
import '../l10n/l10n.dart';
import 'timing.dart';
import 'xray_ports.dart';

class ApplyOutcome {
  ApplyOutcome.ok(this.gen, this.warnings, {this.scriptLogs = const {}})
      : ok = true,
        layer = null,
        error = null;
  ApplyOutcome.fail(this.layer, this.error, {this.gen, this.warnings = const [], this.scriptLogs = const {}})
      : ok = false;

  /// console.log output of script overrides, by override id.
  final Map<int, List<String>> scriptLogs;

  final bool ok;

  /// Which step failed, for the UI (SPEC §3.9 ⑪: show the layer and the item).
  final String? layer;
  final String? error;
  final GenResult? gen;
  final List<String> warnings;
}

/// Turns a profile into a running config as one transaction (SPEC §3.9):
/// candidate → static check → core check → apply → health check → commit,
/// otherwise roll back to the last config that ran successfully.
class ConfigApplier {
  ConfigApplier(this.repo, this.core, this.dataDir);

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
  }) async {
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
    final rowId = await db.into(db.appliedConfigs).insert(AppliedConfigsCompanion.insert(
          profileId: profileId,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          contentHash: sha256.convert(utf8.encode(yaml)).toString(),
          relPath: rel,
          status: 'candidate',
        ));

    trace?.mark('candidate.written');
    // ⑨ apply
    final wasRunning = core.isRunning;
    String? err;
    if (wasRunning) {
      err = await core.reload(yaml);
    } else if (startRequest != null) {
      err = await _startAndWait(startRequest(yaml), trace);
    } else {
      // dry run: validated but not applied
      await _setStatus(rowId, 'validated');
      return ApplyOutcome.ok(gen, warnings, scriptLogs: logs);
    }

    trace?.mark('start.wait.done', {'err': err != null});
    // ⑩ health check
    MihomoApi? api;
    if (err == null) {
      final ep = await core.endpoint();
      if (ep == null) {
        err = tr('控制端点不可用');
      } else {
        api = MihomoApi(ep);
        // Desktop: the app's own proxy port too (Android serves through the VPN).
        final port = Platform.isAndroid ? null : managed.mixedPort;
        final healthy = await _healthy(api, mixedPort: port);
        trace?.mark('health.done', {'ok': healthy});
        if (!healthy) err = tr('内核启动后 5 秒内没有响应');
      }
    }

    // ⑪ commit or roll back
    if (err != null) {
      api?.close();
      if (gen.xrayPlugin != null) xrayPorts.reset();
      await _setStatus(rowId, 'failed', error: err);
      if (wasRunning) {
        await _rollback(profileId);
      } else if (core.isRunning) {
        // Cold start failed health check: never leave an unhealthy core running
        // or silently load an unrelated profile's last_good (SPEC §3.9 ⑪).
        await core.stop();
      }
      return ApplyOutcome.fail(tr('应用'), err, gen: gen, warnings: warnings, scriptLogs: logs);
    }
    trace?.mark('commit.begin');
    await db.transaction(() async {
      await (db.update(db.appliedConfigs)
            ..where((c) => c.profileId.equals(profileId) & c.status.isIn(['active', 'last_good'])))
          .write(const AppliedConfigsCompanion(status: Value('superseded')));
      await _setStatus(rowId, 'last_good');
    });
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
    return ApplyOutcome.ok(gen, warnings, scriptLogs: logs);
  }

  /// Steps ①–⑦ without touching the core: generation, the override layer
  /// (SPEC §3.9 ④) and the static checks. [overrides] replaces the stored
  /// ones (the override editor's preview).
  Future<ApplyOutcome> build(int profileId,
      {ManagedSettings managed = const ManagedSettings(),
      List<OverrideItem>? overrides,
      bool persistOrphans = false}) async {
    final input = await repo.buildGenInput(profileId, managed: managed);
    final xray = persistOrphans
        ? await xrayPorts.forNodes([for (final n in input.nodes) if (n.xray != null) n.id])
        : null;
    final gen = generateConfig(input, xrayEndpoints: xray);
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
    if (items.isEmpty) return ApplyOutcome.ok(gen, warnings);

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
    return ApplyOutcome.ok(gen, warnings, scriptLogs: res.logs);
  }

  Future<void> _setStatus(int id, String status, {String? error}) =>
      (db.update(db.appliedConfigs)..where((c) => c.id.equals(id)))
          .write(AppliedConfigsCompanion(status: Value(status), error: Value(error)));

  /// Re-applies the last config that ran successfully (if the core is still up).
  Future<void> _rollback(int profileId) async {
    if (!core.isRunning) return;
    final last = await (db.select(db.appliedConfigs)
          ..where((c) => c.status.equals('last_good'))
          ..orderBy([(c) => OrderingTerm.desc(c.createdAt)])
          ..limit(1))
        .getSingleOrNull();
    if (last == null) return;
    final f = File('${dataDir.path}/${last.relPath}');
    if (await f.exists()) await core.reload(await f.readAsString());
  }

  Future<String?> _startAndWait(StartRequest req, [TimingTrace? trace]) async {
    final done = Completer<String?>();
    late final StreamSubscription<CoreStatus> sub;
    sub = core.status.listen((s) {
      if (done.isCompleted) return;
      if (s.state == CoreState.running) done.complete(null);
      if (s.state == CoreState.error) done.complete(s.error ?? tr('内核启动失败'));
    });
    trace?.mark('core.start.submitted');
    final granted = await core.start(req);
    trace?.mark('core.start.returned', {'granted': granted});
    if (!granted) {
      await sub.cancel();
      return tr('没有获得 VPN 权限');
    }
    final r = await done.future.timeout(const Duration(seconds: 20), onTimeout: () => tr('内核启动超时'));
    trace?.mark('core.status.settled', {'ok': r == null});
    await sub.cancel();
    return r;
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
              : g['proxies'] is List ? [for (final m in g['proxies'] as List) '$m'] : null,
    };
    return {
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
