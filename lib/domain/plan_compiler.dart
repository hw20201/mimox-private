import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../l10n/l10n.dart';
import 'engine_capabilities.dart';
import 'generator.dart';
import 'overrides.dart';
import 'script_purity.dart';
import 'xray.dart';
import 'yaml_writer.dart';

/// Current semantic plan schema & generator version included in [SemanticPlan.planId]
/// (data-contract §3).
const planFormatVersion = 1;
const planGeneratorVersion = 1;

/// Script compatibility classification (data-contract §3, DATA-04).
enum ScriptCompatMode {
  /// No script overrides present.
  none,

  /// Script output does not depend on concrete runtime port/credential bindings;
  /// semantic plan can be re-materialized safely with typed binding slots.
  pureRebindable,

  /// Script reads or mutates runtime-bound fields (e.g. `mixed-port`, Xray
  /// loopback socks port/credentials, or time-varying fields); must execute
  /// against concrete bindings on the compatibility path and report preview diffs.
  compatBound,
}

/// Structured diagnostic emitted during semantic compilation or materialization
/// (data-contract §3, DATA-05).
class PlanDiagnostic {
  const PlanDiagnostic({
    required this.severity,
    required this.layer,
    required this.code,
    required this.message,
    this.field,
    this.resource,
  });

  /// 'error' | 'warning' | 'info'
  final String severity;
  final String layer;
  final String code;
  final String message;
  final String? field;
  final String? resource;

  Map<String, Object?> toJson() => {
        'severity': severity,
        'layer': layer,
        'code': code,
        'message': message,
        if (field != null) 'field': field,
        if (resource != null) 'resource': resource,
      };
}

/// Whitelisted typed binding slot filled during materialization (data-contract §3).
class BindingSlot {
  const BindingSlot({
    required this.kind,
    required this.path,
    this.nodeId,
    this.proxyName,
  });

  /// 'mixedPort' | 'lanAuth' | 'xrayEndpoint' | 'tunListener' | 'selections'
  final String kind;
  final String path;
  final int? nodeId;
  final String? proxyName;

  Map<String, Object?> toJson() => {
        'kind': kind,
        'path': path,
        if (nodeId != null) 'nodeId': nodeId,
        if (proxyName != null) 'proxyName': proxyName,
      };
}

/// Immutable frozen compilation input acquired in a single catalog read snapshot
/// (data-contract §1 & §3).
class FrozenCompileInput {
  FrozenCompileInput({
    required this.profileId,
    required this.profileName,
    required this.catalogEpoch,
    required this.catalogRevision,
    required this.genInput,
    List<OverrideItem> overrides = const [],
    this.availability = const BackendAvailability(),
    this.nodeEngines = const {},
    this.nodeHasMihomoSpec = const {},
    this.nodeHasXrayOutbound = const {},
    this.nodeTypes = const {},
  }) : overrides = List<OverrideItem>.unmodifiable(
          [...overrides]..sort((a, b) {
              final k = a.kind.index.compareTo(b.kind.index);
              if (k != 0) return k;
              final p = a.priority.compareTo(b.priority);
              return p != 0 ? p : a.id.compareTo(b.id);
            }),
        );

  final int profileId;
  final String profileName;
  final String catalogEpoch;
  final int catalogRevision;
  final GenInput genInput;
  final List<OverrideItem> overrides;
  final BackendAvailability availability;

  /// Optional per-node engine preference / metadata for capability checking (D3).
  final Map<int, String> nodeEngines;
  final Map<int, bool> nodeHasMihomoSpec;
  final Map<int, bool> nodeHasXrayOutbound;
  final Map<int, String> nodeTypes;
}

/// Deterministic, binding-independent semantic plan (data-contract §3, D2).
class SemanticPlan {
  const SemanticPlan({
    required this.planId,
    this.inputRevision = '',
    required this.profileId,
    required this.catalogEpoch,
    required this.catalogRevision,
    required this.canonicalConfig,
    this.canonicalXrayPlugin,
    required this.bindingSlots,
    required this.requiredCapabilities,
    required this.scriptMode,
    required this.diagnostics,
    required this.gen,
    required this.managed,
    this.scriptLogs = const {},
    this.engineResolutions = const [],
    this.previewMayDifferReason,
  });

  final String planId;

  /// Deterministic SHA-256 digest of all normalized compile-affecting inputs
  /// (excludes volatile runtime bindings and UI-only metadata; P2-01).
  final String inputRevision;
  final int profileId;
  final String catalogEpoch;
  final int catalogRevision;

  /// Config after overrides and relay conversion, before runtime bindings.
  final Map<String, Object?> canonicalConfig;

  /// Normalized semantic Xray plugin config (ephemeral inbound ports &
  /// credentials replaced by slot tokens; outbounds, routing, TLS, transport,
  /// UUIDs, protocols, and node order preserved verbatim — AUD-08).
  final Map<String, Object?>? canonicalXrayPlugin;
  final List<BindingSlot> bindingSlots;
  final Set<String> requiredCapabilities;
  final ScriptCompatMode scriptMode;
  final List<PlanDiagnostic> diagnostics;
  final GenResult gen;
  final ManagedSettings managed;
  final Map<int, List<String>> scriptLogs;
  final List<EngineResolution> engineResolutions;
  final String? previewMayDifferReason;

  bool get ok => gen.ok && !diagnostics.any((d) => d.severity == 'error');
}

/// Concrete runtime bindings injected ONLY into whitelisted typed slots during
/// materialization (data-contract §3, D2).
class RuntimeBindings {
  const RuntimeBindings({
    required this.managed,
    this.xrayEndpoints = const {},
    this.extraListeners = const [],
    this.selections = const {},
  });

  final ManagedSettings managed;
  final Map<int, XrayEndpoint> xrayEndpoints;
  final List<Map<String, Object?>> extraListeners;
  final Map<String, String> selections;
}

/// Final materialized config ready for core + plugin validation & deployment.
class MaterializedPlan {
  const MaterializedPlan({
    required this.planId,
    required this.deploymentHash,
    required this.config,
    required this.yaml,
    required this.diagnostics,
    this.xrayPlugin,
  });

  final String planId;
  final String deploymentHash;
  final Map<String, Object?> config;
  final String yaml;
  final List<PlanDiagnostic> diagnostics;
  final Map<String, Object?>? xrayPlugin;

  bool get ok => !diagnostics.any((d) => d.severity == 'error');
}

/// Result of shadow-comparing two semantic plans (M2 shadow validation, D2).
class SemanticDiff {
  const SemanticDiff(this.differences);
  final List<String> differences;
  bool get equivalent => differences.isEmpty;
}

/// Compiles a [FrozenCompileInput] into a deterministic [SemanticPlan].
///
/// For any identical semantic input, [SemanticPlan.planId] is identical across
/// repeated compilations even when runtime ports, LAN credentials, or Xray
/// ephemeral endpoints differ (D2 / DATA-03 / DATA-04 / DATA-05).
Future<SemanticPlan> compileSemanticPlan(
  FrozenCompileInput input, {
  Map<int, XrayEndpoint>? concreteXrayEndpoints,
  ScriptRunner? scriptRunner,
}) async {
  final diagnostics = <PlanDiagnostic>[];
  final requiredCaps = <String>{'mihomo:route'};
  final engineResolutions = <EngineResolution>[];

  // 1. Validate engine capabilities without ever overriding manual locks (D3 / DATA-05).
  for (final n in input.genInput.nodes) {
    final reqEng = input.nodeEngines[n.id];
    if (reqEng != null || input.nodeHasMihomoSpec.containsKey(n.id)) {
      final res = resolveNodeEngine(
        nodeId: n.id,
        nodeName: n.displayName,
        requestedEngine: reqEng ?? enginePrefAuto,
        hasMihomoSpec: input.nodeHasMihomoSpec[n.id] ?? (n.xray == null),
        hasXrayOutbound: input.nodeHasXrayOutbound[n.id] ?? (n.xray != null),
        nodeType: input.nodeTypes[n.id] ?? '${n.spec['type'] ?? ''}',
        availability: input.availability,
      );
      engineResolutions.add(res);
      if (!res.ok) {
        diagnostics.add(PlanDiagnostic(
          severity: 'error',
          layer: tr('引擎检查'),
          code: res.errorCode ?? 'ENGINE_ERROR',
          field: res.field,
          resource: res.requestedEngine,
          message: res.reason ?? tr('节点「{0}」无法运行', [n.displayName]),
        ));
      } else if (res.resolvedBackend == 'xray') {
        requiredCaps.add('xray:outbound');
      } else if (res.resolvedBackend == 'wgbridge') {
        requiredCaps.add('wgbridge:outbound');
      }
    } else if (n.xray != null) {
      requiredCaps.add('xray:outbound');
      if (!input.availability.xrayPluginAvailable) {
        diagnostics.add(PlanDiagnostic(
          severity: 'error',
          layer: tr('引擎检查'),
          code: 'PLUGIN_MISSING',
          field: 'xray',
          resource: 'xray',
          message: tr('节点「{0}」需要 Xray 插件，但当前环境缺少 Xray 插件', [n.displayName]),
        ));
      }
    }
  }

  // 2. Generate base candidate config.
  // Use deterministic canonical placeholder Xray endpoints for semantic hashing
  // unless concreteXrayEndpoints is provided (compat path).
  final gen = generateConfig(input.genInput, xrayEndpoints: concreteXrayEndpoints);
  for (final e in gen.errors) {
    diagnostics.add(PlanDiagnostic(
      severity: 'error',
      layer: e.layer,
      code: 'GEN_ERROR',
      message: e.message,
    ));
  }
  for (final w in gen.warnings) {
    diagnostics.add(PlanDiagnostic(
      severity: 'warning',
      layer: w.layer,
      code: 'GEN_WARNING',
      message: w.message,
    ));
  }

  // 3. Apply overrides in deterministic order (kind -> priority -> id).
  var scriptMode = ScriptCompatMode.none;
  String? previewDiffReason;
  var scriptLogs = const <int, List<String>>{};
  if (gen.ok && input.overrides.isNotEmpty) {
    final scripts = input.overrides.where((o) => o.kind == OverrideKind.script).toList();
    if (scripts.isNotEmpty) {
      ScriptPurity worstPurity = ScriptPurity.provenPure;
      final purityReasons = <String>[];
      for (final s in scripts) {
        final report = analyzeScriptPurity(s.content);
        if (report.purity == ScriptPurity.violatesPurity) {
          worstPurity = ScriptPurity.violatesPurity;
          purityReasons.addAll(report.reasons);
        } else if (report.purity == ScriptPurity.unprovable && worstPurity != ScriptPurity.violatesPurity) {
          worstPurity = ScriptPurity.unprovable;
          purityReasons.addAll(report.reasons);
        }
      }
      scriptMode = worstPurity == ScriptPurity.provenPure
          ? ScriptCompatMode.pureRebindable
          : ScriptCompatMode.compatBound;
      if (worstPurity != ScriptPurity.provenPure) {
        previewDiffReason = tr('脚本覆写读取了运行期绑定字段或时间状态，将走绑定兼容路径并在部署时校验');
        diagnostics.add(PlanDiagnostic(
          severity: 'info',
          layer: tr('覆写'),
          code: worstPurity == ScriptPurity.violatesPurity ? 'SCRIPT_COMPAT_BOUND' : 'SCRIPT_UNPROVABLE_COMPAT',
          field: 'overrides',
          message: purityReasons.isEmpty ? previewDiffReason : '$previewDiffReason (${purityReasons.first})',
        ));
      }
    }
    try {
      final res = await applyOverrides(
        gen.config,
        input.overrides,
        profileName: input.profileName,
        script: scriptRunner,
      );
      scriptLogs = res.logs;
      for (final note in res.notes) {
        diagnostics.add(PlanDiagnostic(
          severity: 'warning',
          layer: tr('覆写'),
          code: 'OVERRIDE_NOTE',
          message: note,
        ));
      }
      // Check if any script mutated managed keys or Xray stub ports (DATA-04).
      if (scriptMode == ScriptCompatMode.pureRebindable && _mutatedBoundProxySlots(gen, res.config)) {
        scriptMode = ScriptCompatMode.compatBound;
        previewDiffReason = tr('脚本覆写修改了本地绑定字段，已切至兼容路径执行');
        diagnostics.add(PlanDiagnostic(
          severity: 'warning',
          layer: tr('覆写'),
          code: 'SCRIPT_MUTATED_BINDING',
          field: 'proxies',
          message: previewDiffReason,
        ));
      }
      finalizeConfig(gen, res.config, input.genInput.managed);
      for (final e in gen.errors) {
        if (!diagnostics.any((d) => d.message == e.message && d.severity == 'error')) {
          diagnostics.add(PlanDiagnostic(
            severity: 'error',
            layer: e.layer,
            code: 'POST_OVERRIDE_ERROR',
            message: e.message,
          ));
        }
      }
    } on OverrideError catch (e) {
      diagnostics.add(PlanDiagnostic(
        severity: 'error',
        layer: tr('覆写'),
        code: 'OVERRIDE_ERROR',
        field: e.item.name,
        message: '$e',
      ));
    }
  }

  // 4. Build explicit typed binding slots & canonicalize semantic representation.
  final slots = <BindingSlot>[
    const BindingSlot(kind: 'mixedPort', path: 'mixed-port'),
    const BindingSlot(kind: 'lanAuth', path: 'authentication'),
    const BindingSlot(kind: 'tunListener', path: 'listeners'),
    const BindingSlot(kind: 'selections', path: selectKey),
    for (final nodeId in (gen.xrayNodeIds.toList()..sort()))
      BindingSlot(
        kind: 'xrayEndpoint',
        path: 'proxies[${gen.nameByNodeId[nodeId]}]',
        nodeId: nodeId,
        proxyName: gen.nameByNodeId[nodeId],
      ),
  ];

  final canonical = _normalizeSemanticConfig(gen.config, gen);
  final canonicalXray = normalizeSemanticXrayPlugin(gen.xrayPlugin);
  final inputRevision = computeCompileInputRevision(input);
  final planId = _computePlanId(
    canonicalConfig: canonical,
    canonicalXrayPlugin: canonicalXray,
    managed: input.genInput.managed,
    requiredCapabilities: requiredCaps,
    backendVersions: input.availability.versions,
  );

  return SemanticPlan(
    planId: planId,
    inputRevision: inputRevision,
    profileId: input.profileId,
    catalogEpoch: input.catalogEpoch,
    catalogRevision: input.catalogRevision,
    canonicalConfig: canonical,
    canonicalXrayPlugin: canonicalXray,
    bindingSlots: List<BindingSlot>.unmodifiable(slots),
    requiredCapabilities: Set<String>.unmodifiable(requiredCaps),
    scriptMode: scriptMode,
    diagnostics: List<PlanDiagnostic>.unmodifiable(diagnostics),
    gen: gen,
    managed: input.genInput.managed,
    scriptLogs: scriptLogs,
    engineResolutions: List<EngineResolution>.unmodifiable(engineResolutions),
    previewMayDifferReason: previewDiffReason,
  );
}

/// Materializes [plan] with concrete [bindings] using ONLY typed binding slots
/// (never regex/text search-replace on YAML!) and checks for local port
/// collisions (data-contract §3, D2, DATA-05).
MaterializedPlan materializePlan(SemanticPlan plan, RuntimeBindings bindings) {
  final diags = <PlanDiagnostic>[...plan.diagnostics];
  final cfg = deepCopy(plan.gen.config);

  // Detect local port collisions (DATA-05): mixed-port, Xray loopback ports, extra listeners.
  final usedPorts = <int, String>{};
  void claimPort(int port, String owner, String field) {
    if (port <= 0 || port > 65535) {
      diags.add(PlanDiagnostic(
        severity: 'error',
        layer: tr('绑定检查'),
        code: 'INVALID_PORT',
        field: field,
        resource: owner,
        message: tr('{0} 端口无效：{1}', [owner, port]),
      ));
      return;
    }
    final prev = usedPorts[port];
    if (prev != null && prev != owner) {
      diags.add(PlanDiagnostic(
        severity: 'error',
        layer: tr('绑定检查'),
        code: 'PORT_COLLISION',
        field: field,
        resource: '127.0.0.1:$port',
        message: tr('本地端口 {0} 冲突：{1} 与 {2} 共用了同一端口', [port, prev, owner]),
      ));
      return;
    }
    usedPorts[port] = owner;
  }

  claimPort(bindings.managed.mixedPort, 'mixed-port', 'mixed-port');

  // Rebind Xray loopback socks slots (only on pureRebindable/none plans; compatBound keeps its bound config).
  Map<String, Object?>? xrayPlugin = plan.gen.xrayPlugin;
  if (plan.gen.xrayNodeIds.isNotEmpty) {
    final xrayNameByNodeId = {
      for (final id in plan.gen.xrayNodeIds)
        if (plan.gen.nameByNodeId[id] != null) id: plan.gen.nameByNodeId[id]!,
    };
    final proxies = cfg['proxies'];
    if (proxies is List && bindings.xrayEndpoints.isNotEmpty) {
      for (final entry in xrayNameByNodeId.entries) {
        final ep = bindings.xrayEndpoints[entry.key];
        if (ep == null) {
          diags.add(PlanDiagnostic(
            severity: 'error',
            layer: tr('绑定检查'),
            code: 'XRAY_ENDPOINT_MISSING',
            field: 'proxies[${entry.value}]',
            resource: 'xray',
            message: tr('Xray 节点「{0}」缺少运行期本地端口绑定', [entry.value]),
          ));
          continue;
        }
        claimPort(ep.port, 'xray:${entry.value}', 'proxies[${entry.value}].port');
        if (plan.scriptMode != ScriptCompatMode.compatBound) {
          for (var i = 0; i < proxies.length; i++) {
            final p = proxies[i];
            if (p is Map && p['name'] == entry.value && p['type'] == 'socks5') {
              final copy = Map<String, Object?>.from(p);
              copy['server'] = '127.0.0.1';
              copy['port'] = ep.port;
              copy['username'] = ep.user;
              copy['password'] = ep.pass;
              proxies[i] = copy;
            }
          }
        }
      }
      // Rebind Xray plugin inbound slots structurally if present.
      if (xrayPlugin != null && plan.scriptMode != ScriptCompatMode.compatBound) {
        final copy = deepCopy(xrayPlugin);
        final inbounds = copy['inbounds'];
        if (inbounds is List) {
          final sortedNodeIds = plan.gen.xrayNodeIds.toList();
          for (var i = 0; i < inbounds.length && i < sortedNodeIds.length; i++) {
            final ep = bindings.xrayEndpoints[sortedNodeIds[i]];
            final inb = inbounds[i];
            if (ep != null && inb is Map) {
              inb['port'] = ep.port;
              final settings = inb['settings'];
              if (settings is Map) {
                settings['accounts'] = [
                  {'user': ep.user, 'pass': ep.pass},
                ];
              }
            }
          }
        }
        xrayPlugin = copy;
      }
    }
  }

  for (final (idx, listener) in bindings.extraListeners.indexed) {
    final port = listener['port'];
    if (port is int) {
      claimPort(port, 'listener:${listener['name'] ?? idx}', 'listeners[$idx].port');
    }
  }

  // Apply managed layer + typed listeners + typed selections structurally.
  final full = managedLayer(cfg, bindings.managed, xray: xrayPlugin);
  if (bindings.extraListeners.isNotEmpty) {
    full['listeners'] = [
      ...(full['listeners'] as List? ?? const []),
      ...bindings.extraListeners,
    ];
  }
  if (bindings.selections.isNotEmpty) {
    full[selectKey] = Map<String, String>.from(bindings.selections);
  }
  final yaml = toYaml(full);
  final deploymentHash = sha256.convert(utf8.encode(yaml)).toString();

  return MaterializedPlan(
    planId: plan.planId,
    deploymentHash: deploymentHash,
    config: full,
    yaml: yaml,
    diagnostics: List<PlanDiagnostic>.unmodifiable(diags),
    xrayPlugin: xrayPlugin,
  );
}

/// Shadow-compares two [SemanticPlan]s ignoring ONLY whitelisted volatile
/// binding slots while strictly checking rule order, group order, targets,
/// and unknown extension fields (D2, data-contract §5).
SemanticDiff compareSemanticPlans(SemanticPlan a, SemanticPlan b) {
  final diffs = <String>[];
  _diffValues('root', a.canonicalConfig, b.canonicalConfig, diffs);
  _diffValues('xrayPlugin', a.canonicalXrayPlugin, b.canonicalXrayPlugin, diffs);
  if (a.planId != b.planId && diffs.isEmpty) {
    diffs.add('planId differs (${a.planId} vs ${b.planId}) due to managed/version metadata');
  }
  return SemanticDiff(diffs);
}

bool _mutatedBoundProxySlots(GenResult gen, Map<String, Object?> after) {
  if (gen.xrayNodeIds.isEmpty) return false;
  final xrayNames = {
    for (final id in gen.xrayNodeIds)
      if (gen.nameByNodeId[id] != null) gen.nameByNodeId[id]!,
  };
  final beforeProxies = {
    for (final p in (gen.config['proxies'] as List? ?? const []))
      if (p is Map && p['name'] != null) '${p['name']}': p,
  };
  final afterProxies = {
    for (final p in (after['proxies'] as List? ?? const []))
      if (p is Map && p['name'] != null) '${p['name']}': p,
  };
  for (final name in xrayNames) {
    final b = beforeProxies[name];
    final a = afterProxies[name];
    if (b == null || a == null) return true;
    if (b['port'] != a['port'] || b['username'] != a['username'] || b['password'] != a['password']) {
      return true;
    }
  }
  return false;
}

/// Produces a canonical semantic map with sorted object keys, preserved list
/// order, and normalized volatile Xray loopback binding slots.
Map<String, Object?> _normalizeSemanticConfig(Map<String, Object?> config, GenResult gen) {
  final copy = deepCopy(config);
  // Strip any managed keys that an override tried to inject (data-contract §3).
  copy.removeWhere((k, _) => managedKeys.contains(k.toLowerCase()) && k.toLowerCase() != 'tun');

  // Normalize Xray loopback proxy stubs to deterministic slot tokens so
  // changing ephemeral Xray ports/credentials never changes planId!
  if (gen.xrayNodeIds.isNotEmpty) {
    final xrayNameToSlot = <String, int>{};
    final sortedIds = gen.xrayNodeIds.toList()..sort();
    for (var i = 0; i < sortedIds.length; i++) {
      final name = gen.nameByNodeId[sortedIds[i]];
      if (name != null) xrayNameToSlot[name] = i;
    }
    final proxies = copy['proxies'];
    if (proxies is List) {
      for (var i = 0; i < proxies.length; i++) {
        final p = proxies[i];
        if (p is Map && xrayNameToSlot.containsKey(p['name']) && p['type'] == 'socks5') {
          final slot = xrayNameToSlot[p['name']]!;
          final norm = Map<String, Object?>.from(p);
          norm['server'] = '127.0.0.1';
          norm['port'] = '<slot:xray:$slot:port>';
          norm['username'] = '<slot:xray:$slot:user>';
          norm['password'] = '<slot:xray:$slot:pass>';
          proxies[i] = norm;
        }
      }
    }
  }
  return _canonicalizeValue(copy) as Map<String, Object?>;
}

Object? _canonicalizeValue(Object? v) {
  if (v is Map) {
    final keys = [for (final k in v.keys) '$k']..sort();
    return <String, Object?>{
      for (final k in keys) k: _canonicalizeValue(v[k]),
    };
  }
  if (v is List) {
    // Lists (rules, proxy-groups, proxies, overrides) MUST preserve order!
    return [for (final item in v) _canonicalizeValue(item)];
  }
  return v;
}

/// Computes a deterministic SHA-256 revision over ALL normalized compile-affecting
/// inputs in [input], explicitly excluding volatile runtime bindings (`mixedPort`,
/// `lanUser`, `lanPassword`) and UI/telemetry state (P2-01).
String computeCompileInputRevision(FrozenCompileInput input) {
  final g = input.genInput;
  final managed = g.managed;
  final payload = {
    'planFormatVersion': planFormatVersion,
    'generatorVersion': planGeneratorVersion,
    'profileId': input.profileId,
    'profileName': input.profileName,
    'catalogEpoch': input.catalogEpoch,
    'baseExtra': _canonicalizeValue(g.baseExtra),
    'nodes': [
      for (final n in g.nodes)
        {
          'id': n.id,
          'displayName': n.displayName,
          'stale': n.stale,
          'spec': _canonicalizeValue(n.spec),
          if (n.xray != null) 'xray': _canonicalizeValue(n.xray),
        },
    ],
    'groups': [
      for (final grp in g.groups)
        {
          'name': grp.name,
          'spec': _canonicalizeValue(grp.spec),
          'members': [for (final m in grp.members) _canonicalizeValue(m.toJson())],
        },
    ],
    'additions': [
      for (final a in g.additions)
        {
          'id': a.id,
          'groupName': a.groupName,
          'head': a.head,
          'member': _canonicalizeValue(a.member.toJson()),
        },
    ],
    'rules': g.rules,
    'prependRules': g.prependRules,
    'appendRules': g.appendRules,
    'proxyProviders': _canonicalizeValue(g.proxyProviders),
    'ruleProviders': _canonicalizeValue(g.ruleProviders),
    'managed': {
      'advanced': _canonicalizeValue(managed.advanced),
      'allowLan': managed.allowLan,
      'dns': _canonicalizeValue(managed.dns),
      'dnsForce': managed.dnsForce,
      'ipv6': managed.ipv6,
      'mode': managed.mode,
      'sniffer': managed.sniffer,
      'tunMtu': managed.tunMtu,
      'tunStack': managed.tunStack,
    },
    'overrides': [
      for (final o in input.overrides)
        {
          'id': o.id,
          'name': o.name,
          'kind': o.kind.id,
          'priority': o.priority,
          'content': o.content,
        },
    ],
    'nodeEngines': _canonicalizeValue({for (final e in input.nodeEngines.entries) '${e.key}': e.value}),
    'nodeHasMihomoSpec': _canonicalizeValue({for (final e in input.nodeHasMihomoSpec.entries) '${e.key}': e.value}),
    'nodeHasXrayOutbound': _canonicalizeValue({for (final e in input.nodeHasXrayOutbound.entries) '${e.key}': e.value}),
    'nodeTypes': _canonicalizeValue({for (final e in input.nodeTypes.entries) '${e.key}': e.value}),
    'availability': {
      'mihomoAvailable': input.availability.mihomoAvailable,
      'xrayPluginAvailable': input.availability.xrayPluginAvailable,
      'wgBridgeEnabled': input.availability.wgBridgeEnabled,
      'versions': _canonicalizeValue(input.availability.versions),
    },
  };
  return 'rev-${sha256.convert(utf8.encode(jsonEncode(payload))).toString()}';
}

/// Normalizes an Xray plugin configuration for semantic identity & diffing (AUD-08).
///
/// Replaces ONLY ephemeral runtime binding fields (inbound loopback ports and
/// random SOCKS5 accounts) with deterministic slot tokens, while preserving ALL
/// semantic connection fields (server address, remote port, UUID/password,
/// protocol, transport, TLS/Reality settings, UDP toggle, routing, and node order).
Map<String, Object?>? normalizeSemanticXrayPlugin(Map<String, Object?>? xrayPlugin) {
  if (xrayPlugin == null) return null;
  final copy = deepCopy(xrayPlugin);
  final inbounds = copy['inbounds'];
  if (inbounds is List) {
    for (var i = 0; i < inbounds.length; i++) {
      final inb = inbounds[i];
      if (inb is! Map) continue;
      final normInb = Map<String, Object?>.from(inb);
      normInb['listen'] = '127.0.0.1';
      normInb['port'] = '<slot:xray:$i:port>';
      final rawSettings = normInb['settings'];
      if (rawSettings is Map) {
        final normSettings = Map<String, Object?>.from(rawSettings);
        if (normSettings['accounts'] is List) {
          normSettings['accounts'] = [
            {'user': '<slot:xray:$i:user>', 'pass': '<slot:xray:$i:pass>'},
          ];
        }
        normInb['settings'] = normSettings;
      }
      inbounds[i] = normInb;
    }
  }
  return _canonicalizeValue(copy) as Map<String, Object?>;
}

String _computePlanId({
  required Map<String, Object?> canonicalConfig,
  Map<String, Object?>? canonicalXrayPlugin,
  required ManagedSettings managed,
  required Set<String> requiredCapabilities,
  required Map<String, String> backendVersions,
}) {
  // Semantic managed fields only (exclude volatile runtime bindings like mixedPort, lanUser, lanPassword).
  final semanticManaged = {
    'advanced': _canonicalizeValue(managed.advanced),
    'allowLan': managed.allowLan,
    'dns': _canonicalizeValue(managed.dns),
    'dnsForce': managed.dnsForce,
    'ipv6': managed.ipv6,
    'mode': managed.mode,
    'sniffer': managed.sniffer,
    'tunMtu': managed.tunMtu,
    'tunStack': managed.tunStack,
  };
  final payload = {
    'backendVersions': _canonicalizeValue(backendVersions),
    'config': canonicalConfig,
    'generatorVersion': planGeneratorVersion,
    'managed': semanticManaged,
    'planFormatVersion': planFormatVersion,
    'requiredCapabilities': requiredCapabilities.toList()..sort(),
    if (canonicalXrayPlugin != null) 'xrayPlugin': canonicalXrayPlugin,
  };
  return 'plan-${sha256.convert(utf8.encode(jsonEncode(payload))).toString()}';
}

void _diffValues(String path, Object? a, Object? b, List<String> diffs) {
  if (identical(a, b)) return;
  if (a is Map && b is Map) {
    final keys = {...a.keys.map((k) => '$k'), ...b.keys.map((k) => '$k')}.toList()..sort();
    for (final k in keys) {
      if (!a.containsKey(k)) {
        diffs.add('$path.$k: missing on left');
      } else if (!b.containsKey(k)) {
        diffs.add('$path.$k: missing on right');
      } else {
        _diffValues('$path.$k', a[k], b[k], diffs);
      }
    }
    return;
  }
  if (a is List && b is List) {
    if (a.length != b.length) {
      diffs.add('$path: length ${a.length} != ${b.length}');
      return;
    }
    for (var i = 0; i < a.length; i++) {
      _diffValues('$path[$i]', a[i], b[i], diffs);
    }
    return;
  }
  if (a != b) {
    diffs.add('$path: $a != $b');
  }
}
