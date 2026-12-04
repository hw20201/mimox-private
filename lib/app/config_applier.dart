import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'dart:convert';

import '../core_bridge/core_controller.dart';
import '../core_bridge/mihomo_api.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import '../data/profile_repo.dart';
import '../domain/clash_profile.dart' show tryLoadYamlMap;
import '../domain/engine_capability.dart';
import '../domain/engine_issue_presenter.dart';
import '../domain/compile_plan.dart';
import '../domain/generator.dart';
import '../domain/member_ref.dart';
import '../domain/overrides.dart';
import '../domain/xray.dart' show XrayEndpoint;
import '../domain/yaml_writer.dart';
import '../l10n/l10n.dart';
import 'runtime_facts.dart';
import 'xray_ports.dart';

class ApplyOutcome {
  ApplyOutcome.ok(this.gen, this.warnings, {this.scriptLogs = const {}})
      : ok = true,
        layer = null,
        error = null,
        recovery = null,
        coreIssue = null,
        cleanupError = null;
  ApplyOutcome.fail(this.layer, this.error,
      {this.gen,
      this.warnings = const [],
      this.scriptLogs = const {},
      this.recovery,
      this.coreIssue,
      this.cleanupError})
      : ok = false;

  /// M2-ENG-01: the coded failure the core reported (a missing plugin, a
  /// port that cannot listen, a config Xray rejects), as a diagnosis.
  final EngineIssue? coreIssue;

  /// Every engine diagnosis of this attempt: nodes no engine may run, then
  /// the core's.
  List<EngineIssue> get issues => [...?gen?.engineIssues, ?coreIssue];

  /// What the user reads: a coded core failure explained by node name (its
  /// raw text is the core's and can carry the plugin's own output); any
  /// other failure as it is (the generator explains its node issues).
  String? get message => switch (coreIssue) {
    final i? => i.explain(gen?.nameByNodeId[i.nodeId]),
    null => error,
  };

  /// A failed cold start whose core could not be confirmed stopped: why
  /// (next to [error], the start's own failure).
  final String? cleanupError;

  /// Set when a hot reload failed and the previous deployment had to be put
  /// back (runtime contract R1): whether that worked, and why not.
  final RecoveryResult? recovery;

  /// console.log output of script overrides, by override id.
  final Map<int, List<String>> scriptLogs;

  /// M2-PLAN-01: how a shadow compile of the frozen input compares, once it
  /// finishes on another isolate (null when shadow comparison is off).
  /// Never changes what is deployed, nor delays it.
  Future<ShadowReport>? shadow;

  final bool ok;

  /// Which step failed, for the UI (SPEC §3.9 ⑪: show the layer and the item).
  final String? layer;
  final String? error;
  final GenResult? gen;
  final List<String> warnings;
}

/// Result of probing the installed Xray plugin (M2-5).
enum XrayPluginStatus {
  /// Plugin exists and reported a version within the supported range.
  compatible,

  /// Plugin binary is not installed.
  missing,

  /// Plugin exists but reported a version outside the supported range.
  incompatible,

  /// Plugin exists and passed the probe config check, but its version could
  /// not be identified (legacy/custom plugin: runs in compatibility mode).
  unknown,
}

/// Turns a profile into a running config as one transaction (SPEC §3.9):
/// candidate → static check → core check → apply → health check → commit,
/// otherwise put back the deployment that was serving before (M1-WIN-01).
class ConfigApplier {
  ConfigApplier(this.repo, this.core, this.dataDir);

  /// The whole selection restore after a rollback, every request included
  /// (tests shorten it).
  Duration selectionRestoreDeadline = const Duration(seconds: 5);

  final ProfileRepo repo;
  final CoreController core;
  final Directory dataDir;

  /// The deployment this applier loaded and saw healthy, while the core
  /// still runs it. Null when the core is off, when it was started outside
  /// this applier (tile, boot, UI restart), or when a restore failed: then
  /// what the core serves is not proven (runtime contract §3 "unknown").
  Deployment? get serving => _serving;
  Deployment? _serving;

  /// UTC time right before the core start/reload that activated [serving].
  /// Null whenever [serving] is null; used to reject `/proxies` history
  /// entries stamped before the current deployment took effect.
  DateTime? get servingLoadedAt => _servingLoadedAt;
  DateTime? _servingLoadedAt;

  void _setServing(Deployment? deployment, {DateTime? loadedAt}) {
    _serving = deployment;
    _servingLoadedAt = deployment == null ? null : loadedAt;
  }

  /// The core stopped or this process lost track of it.
  void forgetServing() {
    _setServing(null);
    xrayPorts.releaseDeployments();
  }

  /// The last deployment attempt (also a dry run) and its evidence.
  DeployAttempt? lastAttempt;

  /// Number of attempts started; [DeployAttempt.seq] of the last one.
  int get attemptSeq => _attemptSeq;
  int _attemptSeq = 0;

  /// Loopback endpoints of the Xray nodes (SPEC §6.4).
  final xrayPorts = XrayPorts();

  /// M2-ENG-01 / M2-5: Xray plugin availability and version handshake status,
  /// as the core last reported; null until a deployment with Xray nodes asked
  /// ([build] `askPlugin`).
  XrayPluginStatus? xrayPluginStatus;

  /// Version string reported by the plugin when known (e.g. when incompatible).
  String? xrayPluginVersion;

  bool? get xrayPluginFound => switch (xrayPluginStatus) {
        null => null,
        XrayPluginStatus.compatible || XrayPluginStatus.unknown => true,
        XrayPluginStatus.missing || XrayPluginStatus.incompatible => false,
      };
  set xrayPluginFound(bool? v) {
    xrayPluginStatus = switch (v) {
      null => null,
      true => XrayPluginStatus.compatible,
      false => XrayPluginStatus.missing,
    };
    if (v != false) xrayPluginVersion = null;
  }

  /// True when Xray cannot be used (either missing or incompatible version):
  /// auto-engine nodes fall back to mihomo and auto-engine does not retry Xray.
  bool get xrayPluginMissing => xrayPluginFound == false;

  EngineIssueCode get _xrayPluginIssue => xrayPluginStatus == XrayPluginStatus.incompatible
      ? EngineIssueCode.pluginIncompatible
      : EngineIssueCode.pluginMissing;

  /// M2-PLAN-01: every build also compiles a frozen copy of its input,
  /// replaying the scripts' recorded output, and compares the plans
  /// ([lastShadow]). Turning it off is the slice's rollback; the old path
  /// deploys either way.
  bool shadowPlans = true;

  /// The comparison of the last build that compared, once it finished
  /// (null while it runs, or with [shadowPlans] off).
  ShadowReport? lastShadow;
  Future<ShadowReport?>? _shadowLatest;
  int _shadowSeq = 0;

  /// Completes when the latest build's comparison has finished.
  Future<ShadowReport?> get shadowSettled => _shadowLatest ?? Future.value(lastShadow);

  /// Test seam: runs a comparison (default: on another isolate). A throw
  /// or a failed future becomes the report's error.
  Future<ShadowReport> Function(ShadowJob job) runShadow = (job) => job.runIsolated();

  /// Test seam (fault injection): called at each shadow stage ('freeze',
  /// 'record', 'job'); a throw there must never reach the deployment.
  void Function(String stage)? shadowFault;

  AppDb get db => repo.db;

  /// Asks the core about the plugin with [xrayPluginProbe] (existence +
  /// version handshake): null when its answer is about something else (asked
  /// again next time).
  Future<(XrayPluginStatus, String?)?> _probePlugin() async {
    final err = await core.validate(xrayPluginProbe);
    if (err == null) return (XrayPluginStatus.compatible, null);
    final f = CoreFailure.parse(err);
    return switch (f?.code) {
      EngineIssueCode.pluginMissing => (XrayPluginStatus.missing, null),
      EngineIssueCode.pluginIncompatible => (XrayPluginStatus.incompatible, f?.resource),
      EngineIssueCode.pluginVersionUnknown => (XrayPluginStatus.unknown, null),
      _ => null,
    };
  }

  /// The core's coded failure as a diagnosis. Every code the core reports so
  /// far is the Xray plugin's. A taken port names its node when one has it;
  /// so does the outbound Xray rejected by its tag (core/xrayplug
  /// RejectedOutbound), through the inbound [gen]'s plugin config pairs with
  /// it. A rejection that names no outbound is about the whole config.
  EngineIssue? _coreIssue(CoreFailure? f, EngineStage stage, GenResult gen, {int? mixedPort}) {
    if (f == null) return null;
    final outbound = f.code == EngineIssueCode.outboundInvalid;
    final port = switch (f.code) {
      EngineIssueCode.localPortUnavailable => int.tryParse(f.resource?.split(':').last ?? ''),
      EngineIssueCode.outboundInvalid => _portOfOutbound(gen.xrayPlugin, f.resource),
      _ => null,
    };
    final nodeId = port == null ? null : xrayPorts.nodeAt(port);
    final isMihomoPort = f.code == EngineIssueCode.localPortUnavailable && nodeId == null && port == mixedPort;
    return EngineIssue(
      backend: isMihomoPort ? Backend.mihomo : Backend.xray,
      stage: stage,
      code: f.code,
      resource: outbound ? null : f.resource,
      nodeId: nodeId,
    );
  }

  /// The port of the inbound that feeds outbound [tag]: the plugin config
  /// pairs the N-th inbound with the N-th outbound (xrayPluginConfigWithUdp).
  static int? _portOfOutbound(Map<String, Object?>? plugin, String? tag) {
    final outs = plugin?['outbounds'], ins = plugin?['inbounds'];
    if (tag == null || outs is! List || ins is! List) return null;
    final i = outs.indexWhere((o) => o is Map && o['tag'] == tag);
    if (i < 0 || i >= ins.length) return null;
    final port = (ins[i] as Map)['port'];
    return port is int ? port : null;
  }

  /// [startRequest] builds the platform start request when the core is idle;
  /// when it is null and the core is idle, only steps ①–⑧ run (dry run).
  Future<ApplyOutcome> apply(
    int profileId, {
    ManagedSettings managed = const ManagedSettings(),
    StartRequest Function(String yaml)? startRequest,
    List<Map<String, Object?>> extraListeners = const [],
  }) async {
    // ①–⑦ candidate + overrides + static checks
    final (built, xrayBindings) =
        await _buildInternal(profileId, managed: managed, persistOrphans: true, askPlugin: true);
    if (!built.ok) {
      xrayPorts.discardCandidate(xrayBindings.keys);
      return built;
    }
    final gen = built.gen!;
    final warnings = built.warnings;
    final logs = built.scriptLogs;
    // The saved choices travel with the config: the core starts on them
    // instead of each group's first member (restoreSelections stays as the
    // check afterwards).
    final yaml = withSelections(withListeners(gen.yaml!, extraListeners), await selectionsFor(profileId, gen));

    // ⑧ core check
    final invalid = await core.validate(yaml);
    if (invalid != null) {
      final failure = CoreFailure.parse(invalid);
      final issue = _coreIssue(failure, EngineStage.preflight, gen);
      xrayPorts.discardCandidate(xrayBindings.keys);
      // The plugin was found and is gone or incompatible now: this attempt
      // fails by name, the next one is built without it.
      if (failure?.code == EngineIssueCode.pluginMissing) {
        xrayPluginStatus = XrayPluginStatus.missing;
        xrayPluginVersion = null;
      } else if (failure?.code == EngineIssueCode.pluginIncompatible) {
        xrayPluginStatus = XrayPluginStatus.incompatible;
        xrayPluginVersion = failure?.resource;
      }
      return ApplyOutcome.fail(tr('内核检查'), invalid,
          gen: gen, warnings: warnings, scriptLogs: logs, coreIssue: issue);
    }
    if (gen.xrayNodeIds.isNotEmpty && xrayPluginStatus != XrayPluginStatus.unknown) {
      xrayPluginStatus = XrayPluginStatus.compatible;
      xrayPluginVersion = null;
    }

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

    // ⑨ apply. The previous deployment and the core's current selections
    // are captured before the core is touched: a failed switch comes back
    // to exactly this (R1), with the user's latest choices (P1-02).
    final wasRunning = core.isRunning;
    final previous = wasRunning ? _serving : null;
    final attempt = DeployAttempt(
      seq: ++_attemptSeq,
      rowId: rowId,
      profileId: profileId,
      previous: previous,
      previousLive: previous == null ? const LiveNotApplicable() : await _captureLive(),
    );
    // Evidence only, from the shadow when it finishes; the deployment never
    // waits for it. Readers of this attempt's evidence wait for planSettled.
    if (built.shadow case final shadow?) attempt.planSettled = shadow.then((r) => attempt.planId = r.oldPlanId);
    lastAttempt = attempt;
    if (!wasRunning && startRequest == null) {
      // dry run: validated but not applied
      xrayPorts.discardCandidate(xrayBindings.keys);
      await _setStatus(rowId, 'validated');
      return ApplyOutcome.ok(gen, warnings, scriptLogs: logs);
    }
    // Fail closed (P1-03): a deployment is serving but its selections
    // cannot be read, so a failed switch could not be rolled back exactly.
    // Stop before the core is touched.
    final capture = attempt.previousLive;
    if (capture is LiveUnavailable) {
      xrayPorts.discardCandidate(xrayBindings.keys);
      final why = tr('无法读取正在运行的策略组选择，切换已取消，内核没有改动：{0}', [capture.reason]);
      try {
        await _setStatus(rowId, 'failed', error: why);
      } catch (_) {
        // The row stays 'candidate' (never served); the outcome reports it.
      }
      return ApplyOutcome.fail(tr('应用'), why, gen: gen, warnings: warnings, scriptLogs: logs);
    }
    final hash = sha256.convert(utf8.encode(yaml)).toString();
    String? err;
    MihomoApi? api;
    // From here any exception is a failure of this attempt with a possible
    // side effect in the core: it is compensated, never thrown past.
    attempt.phase = DeployPhase.coreChanging;
    // Desktop: the app's own proxy port too (Android serves through the VPN).
    final port = Platform.isAndroid ? null : managed.mixedPort;
    final loadedAt = DateTime.now().toUtc();
    try {
      err = wasRunning ? await core.reload(yaml) : await _startAndWait(startRequest!(yaml));
      if (err == null) {
        attempt.phase = DeployPhase.loaded;
        // ⑩ health check
        final ep = await core.endpoint();
        if (ep == null) {
          err = tr('控制端点不可用');
        } else {
          api = MihomoApi(ep);
          final healthErr = await _healthy(api, mixedPort: port);
          if (healthErr == null) {
            attempt.phase = DeployPhase.healthy;
          } else {
            err = healthErr;
          }
        }
      }
    } catch (e) {
      err = '$e';
    }

    // ⑪ commit, or compensate and roll back
    if (err == null) {
      final deployment = Deployment(
        rowId: rowId,
        profileId: profileId,
        contentHash: hash,
        yaml: yaml,
        nameByNodeId: gen.nameByNodeId,
        configKeyByNodeId: gen.configKeyByNodeId,
        xrayNodeIds: gen.xrayRunIds,
        mixedPort: port,
      );
      try {
        await db.transaction(() async {
          await (db.update(db.appliedConfigs)
                ..where((c) => c.profileId.equals(profileId) & c.status.isIn(['active', 'last_good'])))
              .write(const AppliedConfigsCompanion(status: Value('superseded')));
          await _setStatus(rowId, 'last_good');
        });
        _setServing(deployment, loadedAt: loadedAt);
        attempt.deployment = deployment;
        attempt.phase = DeployPhase.committed;
        final activeBindings = {
          for (final id in gen.xrayRunIds) id: ?xrayBindings[id],
        };
        xrayPorts.commitDeployment(rowId, activeBindings, previousRowId: previous?.rowId);
        xrayPorts.discardCandidate(xrayBindings.keys.where((id) => !activeBindings.containsKey(id)));
      } catch (e) {
        // The core serves the new config but it could not be recorded:
        // the record and the core must not disagree (P1-01).
        err = tr('记录配置失败：{0}', ['$e']);
      }
    }
    if (err != null) {
      api?.close();
      final issue = _coreIssue(CoreFailure.parse(err), EngineStage.start, gen, mixedPort: port);
      xrayPorts.discardCandidate(xrayBindings.keys);
      if (wasRunning && previous != null) {
        // Whatever the core runs now is unproven until the restore is
        // checked. The candidate's 'failed' is recorded in the same
        // transaction as the restored deployment.
        _setServing(null);
        attempt.recovery = await _restoreFor(attempt, previous, 'failed', err);
        return ApplyOutcome.fail(tr('应用'), err,
            gen: gen, warnings: warnings, scriptLogs: logs, recovery: attempt.recovery, coreIssue: issue);
      }
      xrayPorts.releaseDeployments();
      try {
        await _setStatus(rowId, 'failed', error: err);
      } catch (_) {
        // The history row stays 'candidate' (never 'last_good'): nothing
        // claims it served; the outcome reports the failure.
      }
      if (wasRunning) {
        _setServing(null);
        attempt.recovery = const RecoveryResult.noEvidence();
      } else {
        // Cold start failed: never leave the new core running or load any
        // stored config instead (SPEC §3.9 ⑪, R1 "冷连无前态"). Stopped is
        // recorded only once the core is.
        _setServing(null);
        attempt.cleanupError = await _stopAfterFailedStart();
        attempt.phase = attempt.cleanupError == null ? DeployPhase.stopped : DeployPhase.stopUnconfirmed;
      }
      return ApplyOutcome.fail(tr('应用'), err,
          gen: gen,
          warnings: warnings,
          scriptLogs: logs,
          recovery: attempt.recovery,
          coreIssue: issue,
          cleanupError: attempt.cleanupError);
    }
    // The new config is already live and committed above (with x-mimox-select
    // applied inside the core). Synchronizing remaining selections via REST is
    // best-effort and retried once so a transient API error cannot throw past
    // the commit point and desync UI/DB from the running core.
    try {
      for (var i = 0; i < 2; i++) {
        try {
          await restoreSelections(api!, profileId, gen);
          break;
        } catch (e) {
          if (i == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            continue;
          }
          warnings.add(tr('恢复策略组选择失败：{0}', ['$e']));
        }
      }
    } finally {
      api!.close();
    }
    return ApplyOutcome.ok(gen, warnings, scriptLogs: logs);
  }

  /// Steps ①–⑦ without touching the core: generation, the override layer
  /// (SPEC §3.9 ④) and the static checks. [overrides] replaces the stored
  /// ones (the override editor's preview). [compare] false skips the
  /// M2-PLAN-01 shadow comparison for a build that is never deployed nor
  /// shown as a preview (only its name mapping is used).
  Future<ApplyOutcome> build(int profileId,
      {ManagedSettings managed = const ManagedSettings(),
      List<OverrideItem>? overrides,
      bool persistOrphans = false,
      bool compare = true,
      bool askPlugin = false}) async {
    final (out, _) = await _buildInternal(profileId,
        managed: managed,
        overrides: overrides,
        persistOrphans: persistOrphans,
        compare: compare,
        askPlugin: askPlugin);
    return out;
  }

  Future<(ApplyOutcome, Map<int, XrayEndpoint>)> _buildInternal(int profileId,
      {ManagedSettings managed = const ManagedSettings(),
      List<OverrideItem>? overrides,
      bool persistOrphans = false,
      bool compare = true,
      bool askPlugin = false}) async {
    var input = await repo.buildGenInput(
      profileId,
      managed: managed,
      xrayPlugin: !xrayPluginMissing,
      pluginIssue: _xrayPluginIssue,
      pluginVersion: xrayPluginVersion,
    );
    var hadXrayCandidates = input.nodes.any((n) => n.xray != null);
    if (askPlugin && xrayPluginStatus == null && hadXrayCandidates) {
      // M2-ENG-01 / M2-5: asked before anything below runs (scripts included),
      // so a missing or incompatible plugin costs one more input, never a
      // second script run. Without a compatible plugin auto-engine nodes run
      // on mihomo; a node only Xray runs, or one locked to Xray, is refused
      // by name. An unknown-version plugin keeps the compatibility path.
      final probed = await _probePlugin();
      if (probed != null) {
        xrayPluginStatus = probed.$1;
        xrayPluginVersion = probed.$2;
      }
      if (xrayPluginMissing) {
        input = await repo.buildGenInput(
          profileId,
          managed: managed,
          xrayPlugin: false,
          pluginIssue: _xrayPluginIssue,
          pluginVersion: xrayPluginVersion,
        );
      }
    }
    final xray = persistOrphans
        ? await xrayPorts.forNodes([for (final n in input.nodes) if (n.xray != null) n.id])
        : null;
    final bindings = xray ?? const <int, XrayEndpoint>{};
    // M2-PLAN-01: the input as the old path is about to use it. Nothing on
    // the shadow side may change or stop the old path: every failure there
    // ends up as the report's error.
    final shadowing = shadowPlans && compare;
    FrozenCompile? frozen;
    Object? shadowBroken;
    if (shadowing) {
      try {
        shadowFault?.call('freeze');
        frozen = FrozenCompile.freeze(input, managed);
      } catch (e) {
        shadowBroken = e;
      }
    }
    // The language generation runs in, read in the same synchronous step as
    // generateConfig below (no await in between): the shadow generates in it.
    final english = L10n.english;
    final tape = ScriptTape();
    Future<(ApplyOutcome, Map<int, XrayEndpoint>)> done(ApplyOutcome out) async {
      if (!compare) return (out, bindings);
      final seq = ++_shadowSeq;
      lastShadow = null;
      if (!shadowing) {
        _shadowLatest = null;
        return (out, bindings);
      }
      final oldLayer = out.ok ? null : out.layer;
      ShadowReport failed(Object e) => ShadowReport(inputDigest: '', oldLayer: oldLayer, error: 'shadow: $e');
      Future<ShadowReport> report;
      try {
        if (shadowBroken != null) throw shadowBroken!;
        shadowFault?.call('job');
        report = runShadow(ShadowJob(
          frozen: frozen!,
          tape: tape,
          oldGen: out.gen,
          oldLayer: oldLayer,
          oldError: out.ok ? null : out.error,
          xray: xray,
          staticLayer: tr('静态检查'),
          overrideLayer: tr('覆写'),
          finalLayer: tr('覆写后检查'),
          english: english,
          // done() runs in the step that settled the outcome (after the
          // last script call), so this is the language its error is in.
          outcomeEnglish: L10n.english,
        ));
      } catch (e) {
        report = Future.value(failed(e));
      }
      report = report.catchError((Object e) => failed(e));
      out.shadow = report;
      _shadowLatest = report.then((r) {
        if (seq == _shadowSeq) lastShadow = r;
        return r;
      });
      return (out, bindings);
    }

    final gen = generateConfig(input, xrayEndpoints: xray);
    final warnings = [
      for (final w in gen.warnings) '$w',
      if (xrayPluginStatus == XrayPluginStatus.unknown && input.nodes.any((n) => n.xray != null))
        tr('无法识别 Xray 插件版本，已按兼容模式运行；如遇节点异常请更新 Xray 插件'),
      if (xrayPluginStatus == XrayPluginStatus.incompatible && hadXrayCandidates && gen.ok)
        tr('Xray 插件版本（{0}）不兼容，自动节点已回退到 mihomo 运行', [xrayPluginVersion ?? '?']),
    ];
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
      return done(
          ApplyOutcome.fail(tr('静态检查'), gen.errors.map((e) => e.message).join('\n'), gen: gen, warnings: warnings));
    }
    final items = overrides ?? await repo.overridesFor(profileId);
    if (items.isEmpty) return done(ApplyOutcome.ok(gen, warnings));

    final profile = await (db.select(db.profiles)..where((p) => p.id.equals(profileId))).getSingle();
    try {
      frozen = frozen?.withOverrides(items, profile.name);
    } catch (e) {
      frozen = null;
      shadowBroken ??= e;
    }
    Future<ScriptOutcome> runScript(String js, Map<String, Object?> cfg, String name) async {
      final o = await core.runScript(js, cfg, name);
      return ScriptOutcome(config: o.config, logs: o.logs, error: o.error);
    }

    // The script runs exactly once either way; a failure while recording
    // only leaves the shadow without its output.
    final recorded = tape.record(runScript);
    Future<ScriptOutcome> recording(String js, Map<String, Object?> cfg, String name) {
      try {
        shadowFault?.call('record');
      } catch (e) {
        shadowBroken ??= e;
        return runScript(js, cfg, name);
      }
      return recorded(js, cfg, name);
    }

    OverrideResult res;
    try {
      res = await applyOverrides(gen.config, items,
          profileName: profile.name, script: frozen == null ? runScript : recording);
    } on OverrideError catch (e) {
      return done(ApplyOutcome.fail(tr('覆写'), '$e', gen: gen, warnings: warnings));
    }
    warnings.addAll(res.notes);
    finalizeConfig(gen, res.config, managed);
    if (!gen.ok) {
      return done(ApplyOutcome.fail(tr('覆写后检查'), gen.errors.map((e) => e.message).join('\n'),
          gen: gen, warnings: warnings, scriptLogs: res.logs));
    }
    return done(ApplyOutcome.ok(gen, warnings, scriptLogs: res.logs));
  }

  Future<void> _setStatus(int id, String status, {String? error}) =>
      (db.update(db.appliedConfigs)..where((c) => c.id.equals(id)))
          .write(AppliedConfigsCompanion(status: Value(status), error: Value(error)));

  /// The serving core's selections right now; why not when they cannot
  /// be read.
  Future<LiveCapture> _captureLive() async {
    MihomoApi? api;
    try {
      final ep = await core.endpoint();
      if (ep == null) return LiveUnavailable(tr('控制端点不可用'));
      api = MihomoApi(ep);
      final groups = await api.groups().timeout(const Duration(seconds: 3));
      return LiveCaptured(LiveSelections(
        now: {for (final g in groups) if (g.isSelect && g.now != null) g.name: g.now!},
        fixed: {for (final g in groups) if (g.isAuto) g.name: g.fixed},
      ));
    } catch (e) {
      return LiveUnavailable('$e');
    } finally {
      api?.close();
    }
  }

  /// Rolls back an attempt that was committed but then failed in its caller
  /// (attaching the UI, the system proxy, the TUN): the previous deployment
  /// and its selections come back and the history records the rollback.
  Future<RecoveryResult> rollBack(DeployAttempt attempt) async {
    final previous = attempt.previous;
    if (previous == null) {
      attempt.recovery = const RecoveryResult.noEvidence();
      return attempt.recovery!;
    }
    _setServing(null);
    attempt.recovery = await _restoreFor(attempt, previous, 'rolled_back', null);
    return attempt.recovery!;
  }

  Future<RecoveryResult> _restoreFor(
      DeployAttempt attempt, Deployment previous, String failedStatus, String? failedError) async {
    attempt
      ..phase = DeployPhase.rollingBack
      ..failedRowStatus = failedStatus
      ..failedRowError = failedError;
    final r = await restore(previous,
        live: attempt.previousLive,
        failedRowId: attempt.rowId,
        failedStatus: failedStatus,
        failedError: failedError);
    attempt.phase = r.restored ? DeployPhase.rolledBack : DeployPhase.rollbackFailed;
    if (!r.restored && failedStatus == 'failed') {
      // Nothing was restored, so there is nothing to record with it; the
      // candidate that never served is still marked failed. A committed
      // row keeps its status: what the core runs is unknown.
      try {
        await _setStatus(attempt.rowId, 'failed', error: failedError);
      } catch (_) {
        // Stays 'candidate', never 'last_good'; the outcome reports the failure.
      }
    }
    return r;
  }

  /// Retries the history record of a restore whose core part succeeded
  /// but whose database update failed ([RecoveryResult.recordError]).
  /// Only while the restored deployment is still the one serving.
  Future<RecoveryResult?> retryRecord(DeployAttempt attempt) async {
    final r = attempt.recovery;
    final target = r?.target;
    if (r == null || target == null || !r.restored || r.recordError == null) return r;
    if (_serving?.rowId != target.rowId) return r;
    final err = await _recordRestore(target, attempt.rowId, attempt.failedRowStatus, attempt.failedRowError);
    return attempt.recovery = r.withRecord(err);
  }

  /// Records [target] as serving again and the failed candidate's outcome
  /// in one transaction: either every row changes or none does. Returns
  /// why it failed; never throws.
  Future<String?> _recordRestore(Deployment target, int? failedRowId, String? failedStatus, String? failedError) async {
    try {
      await db.transaction(() async {
        if (failedRowId != null && failedStatus != null) {
          await _setStatus(failedRowId, failedStatus, error: failedError);
        }
        // No other row of the target's profile may also claim to serve.
        await (db.update(db.appliedConfigs)
              ..where((c) =>
                  c.profileId.equals(target.profileId) &
                  c.id.equals(target.rowId).not() &
                  c.status.isIn(['active', 'last_good'])))
            .write(const AppliedConfigsCompanion(status: Value('superseded')));
        // Only a row not already recording it is written.
        await (db.update(db.appliedConfigs)
              ..where((c) => c.id.equals(target.rowId) & c.status.isNotIn(['last_good'])))
            .write(const AppliedConfigsCompanion(status: Value('last_good')));
      });
      return null;
    } catch (e) {
      return tr('记录恢复结果失败：{0}', ['$e']);
    }
  }

  /// Puts [target] — a deployment that was serving — back into the running
  /// core and checks it with the same health check as any apply, then puts
  /// back the selections of [live] (the user's latest choices; the stored
  /// ones when null) and verifies them against the core and the database.
  /// Never substitutes another stored config (runtime contract §4: "用数据库
  /// 「最近一个成功配置」替代实际前态" is forbidden).
  ///
  /// The database is brought in line in one transaction ([failedRowId]
  /// recorded as [failedStatus], [target] as last_good). When that fails
  /// the core restore still stands and is reported as such, with
  /// [RecoveryResult.recordError]: restored but not complete.
  Future<RecoveryResult> restore(Deployment target,
      {LiveCapture live = const LiveNotApplicable(),
      int? failedRowId,
      String? failedStatus,
      String? failedError}) async {
    if (!core.isRunning) {
      _setServing(null);
      xrayPorts.releaseDeployments();
      return RecoveryResult.failed(target, tr('内核已经停止'));
    }
    String? err;
    MihomoApi? api;
    final loadedAt = DateTime.now().toUtc();
    try {
      err = await core.reload(target.yaml);
      if (err == null) {
        final ep = await core.endpoint();
        if (ep == null) {
          err = tr('控制端点不可用');
        } else {
          api = MihomoApi(ep);
          // On the port [target] listens on, not on the current settings'.
          err = await _healthy(api, mixedPort: target.mixedPort);
        }
      }
    } catch (e) {
      err = '$e';
    }
    if (err != null) {
      api?.close();
      _setServing(null);
      xrayPorts.releaseDeployments();
      return RecoveryResult.failed(target, err);
    }
    _setServing(target, loadedAt: loadedAt);
    xrayPorts.restoreDeployment(target.rowId);
    List<String> issues;
    try {
      // One deadline for every request of the selection restore: past it
      // the requests are closed (finally) and the result is unverified, so
      // a hung controller cannot hold the guard and block a disconnect.
      issues = await _restoreLiveSelections(api!, target, live).timeout(selectionRestoreDeadline,
          onTimeout: () => [
                tr('策略组选择无法核实：{0}', [tr('{0} 秒内没有完成', ['${selectionRestoreDeadline.inSeconds}'])])
              ]);
    } catch (e) {
      issues = [tr('策略组选择无法核实：{0}', ['$e'])];
    } finally {
      api!.close();
    }
    final recordError = await _recordRestore(target, failedRowId, failedStatus, failedError);
    return RecoveryResult.restored(target, selectionIssues: issues, recordError: recordError);
  }

  /// Selects [live] (or the stored choices) in the restored core, then
  /// reads the groups back. Returns one "group：reason" per selection that
  /// is not verified (P2-01).
  ///
  /// Every captured group is checked: a captured group that is missing,
  /// changed type, lost the member, refused the selection or reads back
  /// differently is an issue. Stored choices are history: one that does
  /// not fit the restored config (no such group or member) is skipped,
  /// but a valid one that disagrees with the core is an issue.
  Future<List<String>> _restoreLiveSelections(MihomoApi api, Deployment target, LiveCapture live) async {
    final stored = await _storedNames(target);
    final captured = live is LiveCaptured ? live.selections : null;
    final issues = <String, String>{};
    // Without a capture the stored choices are put back; when a capture
    // was needed but failed that is never a verified restore.
    final unavailable = live is LiveUnavailable
        ? tr('切换前的策略组选择没有读到，无法确认恢复的是当时的选择：{0}', [live.reason])
        : null;
    final strict = captured != null;
    final wantNow = captured?.now ?? stored;
    final wantFixed = captured?.fixed ?? const <String, String?>{};
    final rejected = <String, String>{};

    var groups = {for (final g in await api.groups()) g.name: g};
    // Whether group [name] can take [member] as a [select] / auto pin; the
    // reason when it cannot (null: go ahead).
    String? unfit(String name, String? member, {required bool select}) {
      final g = groups[name];
      if (g == null) return tr('策略组不存在');
      if (select ? !g.isSelect : !g.isAuto) return tr('策略组类型已变为 {0}', [g.type]);
      if (member != null && !g.members.contains(member)) return tr('成员 {0} 不存在', [member]);
      return null;
    }

    for (final e in wantNow.entries) {
      final why = unfit(e.key, e.value, select: true);
      if (why != null) {
        if (strict) issues[e.key] = why;
        continue;
      }
      if (groups[e.key]!.now == e.value) continue;
      try {
        await api.select(e.key, e.value);
      } on MihomoApiException catch (err) {
        rejected[e.key] = '$err';
      }
    }
    for (final e in wantFixed.entries) {
      final why = unfit(e.key, e.value, select: false);
      if (why != null) {
        issues[e.key] = why;
        continue;
      }
      if (groups[e.key]!.fixed == e.value) continue;
      try {
        if (e.value == null) {
          await api.unfix(e.key);
        } else {
          await api.select(e.key, e.value!);
        }
      } on MihomoApiException catch (err) {
        rejected[e.key] = '$err';
      }
    }

    // Read back what the core selects now.
    groups = {for (final g in await api.groups()) g.name: g};
    String shown(String? v) => v ?? tr('自动');
    for (final e in wantNow.entries) {
      if (issues.containsKey(e.key)) continue;
      final g = groups[e.key];
      if (g == null || !g.isSelect) {
        if (strict) issues[e.key] = g == null ? tr('策略组不存在') : tr('策略组类型已变为 {0}', [g.type]);
        continue;
      }
      if (g.now != e.value) {
        issues[e.key] = rejected[e.key] != null
            ? tr('选择被拒绝：{0}', [rejected[e.key]])
            : tr('选择后实际为 {0}，应为 {1}', [shown(g.now), e.value]);
      }
    }
    for (final e in wantFixed.entries) {
      if (issues.containsKey(e.key)) continue;
      final g = groups[e.key];
      if (g == null || !g.isAuto) {
        issues[e.key] = g == null ? tr('策略组不存在') : tr('策略组类型已变为 {0}', [g.type]);
        continue;
      }
      if (g.fixed != e.value) {
        issues[e.key] = tr('固定节点没有恢复：实际为 {0}，应为 {1}', [shown(g.fixed), shown(e.value)]) +
            (rejected[e.key] != null ? '（${rejected[e.key]}）' : '');
      }
    }
    // Valid stored choices must agree with what the core now selects.
    for (final e in stored.entries) {
      final g = groups[e.key];
      if (g == null || issues.containsKey(e.key) || !g.members.contains(e.value)) continue;
      if (!g.isSelect && !g.isAuto) continue;
      final actual = g.isAuto ? g.fixed : g.now;
      if (actual != e.value) {
        issues[e.key] = tr('与保存的选择不一致：内核为 {0}，保存的是 {1}', [shown(actual), e.value]);
      }
    }
    return [?unavailable, for (final e in issues.entries) '${e.key}：${e.value}'];
  }

  /// The stored choices of [target]'s profile as group → member name in
  /// [target.yaml] (choices whose node is not in it are left out).
  Future<Map<String, String>> _storedNames(Deployment target) async {
    final out = <String, String>{};
    for (final e in (await repo.selections(target.profileId)).entries) {
      final name = switch (e.value) {
        NodeRef(:final nodeId) => target.nameByNodeId[nodeId],
        GroupRef(:final name) => name,
        BuiltinRef(:final name) => name,
      };
      if (name != null) out[e.key] = name;
    }
    return out;
  }

  Future<String?> _startAndWait(StartRequest req) async {
    final done = Completer<String?>();
    final sub = core.status.listen((s) {
      if (done.isCompleted) return;
      if (s.state == CoreState.running) done.complete(null);
      if (s.state == CoreState.error || (s.state == CoreState.stopping && s.error != null)) {
        done.complete(s.error ?? tr('内核启动失败'));
      }
    });
    try {
      if (!await core.start(req)) return tr('没有获得 VPN 权限');
      return await done.future.timeout(const Duration(seconds: 20), onTimeout: () => tr('内核启动超时'));
    } finally {
      await sub.cancel();
    }
  }

  /// Stops whatever a failed cold start may have brought up: always, since
  /// a start given up on (timed out, refused late) can still be coming up
  /// while [CoreController.isRunning] is false. Null once the core is
  /// confirmed off; otherwise why it is not.
  Future<String?> _stopAfterFailedStart() async {
    try {
      await core.stop();
    } catch (e) {
      return tr('停止内核失败：{0}', ['$e']);
    }
    return core.isRunning || core.exitUnconfirmed ? tr('内核没有确认退出') : null;
  }

  /// Within 5 s overall (each request too: a connected request waiting for
  /// its answer used to be able to run past it): the controller answers
  /// and, on desktop, the proxy port accepts connections (the core already
  /// proved mixed-port ownership on Start/Reload; review 0.7.5 #7, M2-4).
  /// Returns null when healthy, otherwise the failure reason.
  Future<String?> _healthy(MihomoApi api, {int? mixedPort}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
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
        return null;
      } catch (_) {
        if (left() > Duration.zero) await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    return tr('内核启动后 5 秒内没有响应');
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
