import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';

import '../core_bridge/core_controller.dart';
import '../core_bridge/mihomo_api.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import '../data/profile_repo.dart';
import '../domain/clash_profile.dart' show tryLoadYamlMap;
import '../domain/engine_capabilities.dart';
import '../domain/generator.dart';
import '../domain/member_ref.dart';
import '../domain/overrides.dart';
import '../domain/plan_compiler.dart';
import '../domain/xray.dart' show XrayEndpoint;
import '../domain/yaml_writer.dart';
import '../l10n/l10n.dart';
import 'runtime_facts.dart';
import 'xray_ports.dart';

class ApplyOutcome {
  ApplyOutcome.ok(
    this.gen,
    this.warnings, {
    this.scriptLogs = const {},
    this.deployment,
  })  : ok = true,
        layer = null,
        error = null,
        rollback = null,
        structuredError = null;

  ApplyOutcome.fail(
    this.layer,
    this.error, {
    this.gen,
    this.warnings = const [],
    this.scriptLogs = const {},
    this.rollback,
    this.structuredError,
  })  : ok = false,
        deployment = null;

  /// console.log output of script overrides, by override id.
  final Map<int, List<String>> scriptLogs;

  final bool ok;

  /// Which step failed, for the UI (SPEC §3.9 ⑪: show the layer and the item).
  final String? layer;
  final String? error;
  final GenResult? gen;
  final List<String> warnings;

  /// Confirmed deployment evidence on success (runtime-contract §2 & §4).
  final ActiveDeployment? deployment;

  /// Rollback attempt & verification evidence when a live switch failed (R1).
  final RollbackEvidence? rollback;

  /// Structured runtime error metadata for snapshot projection.
  final StructuredRuntimeError? structuredError;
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

  /// Health-check timeout after start/reload (overrideable in tests for speed).
  Duration healthTimeout = const Duration(seconds: 5);

  /// Revision-keyed semantic plan cache (P2-01): keyed by `(profileId, epoch,
  /// catalogRevision, inputRevision)` and populated ONLY for pure/rebindable
  /// plans so stale compilation outputs can never be served.
  final _planCache = <String, SemanticPlan>{};
  static const _maxCachedPlans = 16;

  void clearPlanCache() => _planCache.clear();

  var _deploySeq = 0;

  AppDb get db => repo.db;

  /// [startRequest] builds the platform start request when the core is idle;
  /// when it is null and the core is idle, only steps ①–⑧ run (dry run).
  ///
  /// Uses the M2 frozen-snapshot semantic compiler ([compilePlan] + [materializePlan])
  /// so [ActiveDeployment.planId] is binding-independent and local port collisions
  /// or manual engine locks fail with structured diagnostics before core validation.
  ///
  /// When [previousDeployment] is provided and a live reload fails, rollback
  /// targets that exact active deployment (R1 / runtime-contract §4) rather
  /// than looking up whichever profile has the newest `last_good` row in DB.
  Future<ApplyOutcome> apply(
    int profileId, {
    ManagedSettings managed = const ManagedSettings(),
    StartRequest Function(String yaml)? startRequest,
    List<Map<String, Object?>> extraListeners = const [],
    ActiveDeployment? previousDeployment,
    int? soloNode,
    String? planId,
    String? deploymentId,
    String? catalogEpoch,
  }) async {
    // ①–⑦ Freeze catalog input in a single read transaction & compile semantic plan (M2)
    final meta = await repo.catalogMeta();
    final epoch = catalogEpoch ?? meta.catalogEpoch;
    var plan = await compilePlan(
      profileId,
      managed: managed,
      catalogEpoch: epoch,
      catalogRevision: meta.catalogRevision,
      allocateXrayPorts: false,
    );

    // Persist orphaned group additions for UI warning parity (SPEC §3.4)
    await _persistOrphans(profileId, plan.gen.orphanedAdditionIds);

    if (!plan.ok) {
      final firstErr = plan.diagnostics.where((d) => d.severity == 'error').firstOrNull;
      final layer = firstErr?.layer ?? tr('静态检查');
      final msg = plan.diagnostics
          .where((d) => d.severity == 'error')
          .map((d) => d.message)
          .join('\n');
      return ApplyOutcome.fail(
        layer,
        msg.isNotEmpty ? msg : plan.gen.errors.map((e) => e.message).join('\n'),
        gen: plan.gen,
        warnings: [for (final d in plan.diagnostics) if (d.severity != 'error') d.message],
        scriptLogs: plan.scriptLogs,
        structuredError: StructuredRuntimeError(
          stage: 'build',
          resource: firstErr?.resource ?? 'compiler',
          code: firstErr?.code ?? 'COMPILE_FAILED',
          message: msg,
        ),
      );
    }

    // Allocate concrete Xray loopback ports if required
    final xrayNodeIds = [for (final id in plan.gen.xrayNodeIds) id];
    final xrayEndpoints = xrayNodeIds.isEmpty ? const <int, XrayEndpoint>{} : await xrayPorts.forNodes(xrayNodeIds);

    // DATA-04: if a script override observes runtime bindings and Xray nodes exist,
    // recompile on the bound compatibility path with concrete Xray endpoints.
    if (plan.scriptMode == ScriptCompatMode.compatBound && xrayEndpoints.isNotEmpty) {
      plan = await compilePlan(
        profileId,
        managed: managed,
        catalogEpoch: epoch,
        catalogRevision: meta.catalogRevision,
        allocateXrayPorts: true,
      );
      if (!plan.ok) {
        final msg = plan.diagnostics.where((d) => d.severity == 'error').map((d) => d.message).join('\n');
        return ApplyOutcome.fail(
          tr('覆写'),
          msg,
          gen: plan.gen,
          warnings: [for (final d in plan.diagnostics) if (d.severity != 'error') d.message],
          scriptLogs: plan.scriptLogs,
        );
      }
    }

    final gen = plan.gen;
    final warnings = <String>[for (final d in plan.diagnostics) if (d.severity != 'error') d.message];
    final logs = plan.scriptLogs;
    final sels = await selectionsFor(profileId, gen);

    // Materialize via typed binding slots + port collision check (D2 / DATA-05)
    final materialized = materializePlan(
      plan,
      RuntimeBindings(
        managed: managed,
        xrayEndpoints: xrayEndpoints,
        extraListeners: extraListeners,
        selections: sels,
      ),
    );
    if (!materialized.ok) {
      final firstErr = materialized.diagnostics.where((d) => d.severity == 'error').first;
      return ApplyOutcome.fail(
        firstErr.layer,
        firstErr.message,
        gen: gen,
        warnings: warnings,
        scriptLogs: logs,
        structuredError: StructuredRuntimeError(
          stage: 'materialize',
          resource: firstErr.resource ?? 'binding',
          code: firstErr.code,
          message: firstErr.message,
        ),
      );
    }
    final yaml = materialized.yaml;

    // ⑧ core check
    final invalid = await core.validate(yaml);
    if (invalid != null) {
      return ApplyOutcome.fail(
        tr('内核检查'),
        invalid,
        gen: gen,
        warnings: warnings,
        scriptLogs: logs,
        structuredError: StructuredRuntimeError(
          stage: 'validate',
          resource: 'core',
          code: 'CORE_VALIDATE_FAILED',
          message: invalid,
        ),
      );
    }

    // record the candidate
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final hash = materialized.deploymentHash;
    final deployId = deploymentId ?? 'dep-$nowMs-${++_deploySeq}-${hash.substring(0, 8)}';
    final rel = 'applied/$nowMs-$_deploySeq.yaml';
    final file = File('${dataDir.path}/$rel');
    await file.parent.create(recursive: true);
    await file.writeAsString(yaml);
    final rowId = await db.into(db.appliedConfigs).insert(AppliedConfigsCompanion.insert(
          profileId: profileId,
          createdAt: nowMs,
          contentHash: hash,
          relPath: rel,
          status: 'candidate',
        ));

    // ⑨ apply
    final wasRunning = core.isRunning;
    String? err;
    String errCode = 'CORE_APPLY_FAILED';
    if (wasRunning) {
      try {
        err = await core.reload(yaml);
        if (err != null) errCode = 'CORE_RELOAD_FAILED';
      } catch (e) {
        err = '$e';
        errCode = 'CORE_RELOAD_EXCEPTION';
      }
    } else if (startRequest != null) {
      try {
        err = await _startAndWait(startRequest(yaml));
        if (err != null) errCode = 'CORE_START_FAILED';
      } catch (e) {
        err = '$e';
        errCode = 'CORE_START_EXCEPTION';
      }
    } else {
      // dry run: validated but not applied
      await _setStatus(rowId, 'validated');
      return ApplyOutcome.ok(gen, warnings, scriptLogs: logs);
    }

    // ⑩ health check
    MihomoApi? api;
    if (err == null) {
      final ep = await core.endpoint();
      if (ep == null) {
        err = tr('控制端点不可用');
        errCode = 'ENDPOINT_UNAVAILABLE';
      } else {
        api = MihomoApi(ep);
        // Desktop: the app's own proxy port too (Android serves through the VPN).
        final port = Platform.isAndroid ? null : managed.mixedPort;
        if (!await _healthy(api, mixedPort: port)) {
          err = tr('内核启动后 5 秒内没有响应');
          errCode = 'HEALTH_TIMEOUT';
        }
      }
    }

    // ⑪ commit or roll back
    if (err != null) {
      api?.close();
      if (gen.xrayPlugin != null) xrayPorts.reset();
      await _setStatus(rowId, 'failed', error: err);
      RollbackEvidence rollback;
      if (wasRunning) {
        rollback = await _rollbackExact(previousDeployment);
      } else {
        // Cold start failed health check: never leave an unhealthy core running
        // or silently load an unrelated profile's last_good (SPEC §3.9 ⑪, R1).
        if (core.isRunning) {
          try {
            await core.stop();
          } catch (_) {}
        }
        rollback = RollbackEvidence(
          attempted: false,
          succeeded: false,
          coreStillRunning: core.isRunning,
        );
      }
      return ApplyOutcome.fail(
        tr('应用'),
        err,
        gen: gen,
        warnings: warnings,
        scriptLogs: logs,
        rollback: rollback,
        structuredError: StructuredRuntimeError(
          stage: 'apply',
          resource: 'core',
          code: errCode,
          message: err,
          retryable: true,
        ),
      );
    }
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
    final snapshot = ImmutableDeploymentSnapshot.fromPlan(
      plan: plan,
      deployedConfigHash: hash,
      managed: managed,
      extraListeners: extraListeners,
      selections: sels,
    );
    final deployment = ActiveDeployment(
      deploymentId: deployId,
      planId: planId ?? plan.planId,
      profileId: profileId,
      soloNode: soloNode,
      configYaml: yaml,
      contentHash: hash,
      configRelPath: rel,
      configVersion: meta.catalogRevision,
      coreInstanceId: core.instanceId,
      gen: gen,
      managed: managed,
      extraListeners: List<Map<String, Object?>>.unmodifiable(extraListeners),
      selections: Map<String, String>.unmodifiable(sels),
      confirmedAt: DateTime.now(),
      catalogEpoch: epoch,
      snapshot: snapshot,
    );
    return ApplyOutcome.ok(gen, warnings, scriptLogs: logs, deployment: deployment);
  }

  Future<void> _persistOrphans(int profileId, List<int> orphanedIds) async {
    if (orphanedIds.isNotEmpty) {
      await (db.update(db.groupAdditions)..where((a) => a.id.isIn(orphanedIds)))
          .write(const GroupAdditionsCompanion(orphaned: Value(true)));
    }
    await (db.update(db.groupAdditions)
          ..where((a) =>
              a.profileId.equals(profileId) &
              a.orphaned.equals(true) &
              (orphanedIds.isEmpty ? const Constant(true) : a.id.isNotIn(orphanedIds))))
        .write(const GroupAdditionsCompanion(orphaned: Value(false)));
  }

  /// Freezes all compilation inputs in a single DB read transaction and compiles
  /// a deterministic [SemanticPlan] (M2 / data-contract §1 & §3).
  Future<SemanticPlan> compilePlan(
    int profileId, {
    ManagedSettings managed = const ManagedSettings(),
    List<OverrideItem>? overrides,
    BackendAvailability availability = const BackendAvailability(),
    String catalogEpoch = 'epoch-0',
    int catalogRevision = 0,
    bool allocateXrayPorts = false,
  }) async {
    final snapshot = await db.transaction(() async {
      final profile = await (db.select(db.profiles)..where((p) => p.id.equals(profileId))).getSingle();
      final genInput = await repo.buildGenInput(profileId, managed: managed);
      final items = overrides ?? await repo.overridesFor(profileId);
      final nodeIds = [for (final n in genInput.nodes) n.id];
      final rows = nodeIds.isEmpty
          ? const <Node>[]
          : await (db.select(db.nodes)..where((n) => n.id.isIn(nodeIds))).get();
      return (
        profileName: profile.name,
        genInput: genInput,
        overrides: items,
        rows: rows,
      );
    });

    final frozen = FrozenCompileInput(
      profileId: profileId,
      profileName: snapshot.profileName,
      catalogEpoch: catalogEpoch,
      catalogRevision: catalogRevision,
      genInput: snapshot.genInput,
      overrides: snapshot.overrides,
      availability: availability,
      nodeEngines: {for (final r in snapshot.rows) r.id: r.engine},
      nodeHasMihomoSpec: {for (final r in snapshot.rows) r.id: r.mihomoSpec != null},
      nodeHasXrayOutbound: {for (final r in snapshot.rows) r.id: r.xrayOutbound != null},
      nodeTypes: {for (final r in snapshot.rows) r.id: r.type},
    );

    final inputRev = computeCompileInputRevision(frozen);
    final cacheKey = '$profileId|$catalogEpoch|$catalogRevision|$inputRev';
    if (!allocateXrayPorts) {
      final cached = _planCache[cacheKey];
      if (cached != null) return cached;
    }

    final concreteXray = allocateXrayPorts
        ? await xrayPorts.forNodes([for (final n in snapshot.genInput.nodes) if (n.xray != null) n.id])
        : null;

    final compiled = await compileSemanticPlan(
      frozen,
      concreteXrayEndpoints: concreteXray,
      scriptRunner: (js, cfg, name) async {
        final o = await core.runScript(js, cfg, name);
        return ScriptOutcome(config: o.config, logs: o.logs, error: o.error);
      },
    );
    if (!allocateXrayPorts && compiled.ok && compiled.scriptMode != ScriptCompatMode.compatBound) {
      if (_planCache.length >= _maxCachedPlans) {
        _planCache.remove(_planCache.keys.first);
      }
      _planCache[cacheKey] = compiled;
    }
    return compiled;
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

  /// Re-applies the exact [previous] active deployment and verifies both reload
  /// return value and post-reload health (runtime-contract §4, R1).
  ///
  /// Never substitutes an unrelated `last_good` profile from the database when
  /// [previous] is missing.
  Future<RollbackEvidence> _rollbackExact(ActiveDeployment? previous) async {
    if (!core.isRunning) {
      return RollbackEvidence(
        attempted: false,
        succeeded: false,
        targetDeploymentId: previous?.deploymentId,
        targetProfileId: previous?.profileId,
        error: tr('内核已停止，无法恢复原配置'),
        coreStillRunning: false,
      );
    }
    if (previous == null) {
      return RollbackEvidence(
        attempted: false,
        succeeded: false,
        error: tr('缺少切换前的活跃部署证据，已停止自动回退'),
        coreStillRunning: core.isRunning,
      );
    }
    String? rbErr;
    try {
      rbErr = await core.reload(previous.configYaml);
    } catch (e) {
      rbErr = '$e';
    }
    if (rbErr == null) {
      final ep = await core.endpoint();
      if (ep == null) {
        rbErr = tr('控制端点不可用');
      } else {
        final api = MihomoApi(ep);
        try {
          final port = Platform.isAndroid ? null : previous.managed.mixedPort;
          if (!await _healthy(api, mixedPort: port)) {
            rbErr = tr('恢复原配置后内核没有响应');
          }
        } finally {
          api.close();
        }
      }
    }
    return RollbackEvidence(
      attempted: true,
      succeeded: rbErr == null,
      targetDeploymentId: previous.deploymentId,
      targetProfileId: previous.profileId,
      error: rbErr,
      coreStillRunning: core.isRunning,
    );
  }

  Future<String?> _startAndWait(StartRequest req) async {
    final done = Completer<String?>();
    late final StreamSubscription<CoreStatus> sub;
    sub = core.status.listen((s) {
      if (done.isCompleted) return;
      if (s.state == CoreState.running) done.complete(null);
      if (s.state == CoreState.error) done.complete(s.error ?? tr('内核启动失败'));
    });
    final granted = await core.start(req);
    if (!granted) {
      await sub.cancel();
      return tr('没有获得 VPN 权限');
    }
    final r = await done.future.timeout(const Duration(seconds: 20), onTimeout: () => tr('内核启动超时'));
    await sub.cancel();
    return r;
  }

  /// Within [healthTimeout] overall (each request too: a connected request waiting for
  /// its answer used to be able to run past it): the controller answers
  /// and, on desktop, the proxy port takes connections; the system proxy is
  /// pointed at it right after (review 0.7.5 #7).
  Future<bool> _healthy(MihomoApi api, {int? mixedPort}) async {
    final deadline = DateTime.now().add(healthTimeout);
    Duration left() => deadline.difference(DateTime.now());
    var controller = false;
    while (left() > Duration.zero) {
      try {
        if (!controller) {
          await api.version().timeout(left());
          controller = true;
        }
        if (mixedPort != null) {
          final s = await Socket.connect(InternetAddress.loopbackIPv4, mixedPort, timeout: left());
          s.destroy();
        }
        return true;
      } catch (_) {
        if (left() > Duration.zero) await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    return false;
  }

  /// The stored choice of each group as {group: member name}, for the
  /// groups and members the generated config has.
  Future<Map<String, String>> selectionsFor(int profileId, GenResult gen) async {
    final members = <String, List<String>?>{
      for (final g in (gen.config['proxy-groups'] as List? ?? const []))
        if (g is Map) '${g['name']}': g['proxies'] is List ? [for (final m in g['proxies'] as List) '$m'] : null,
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
