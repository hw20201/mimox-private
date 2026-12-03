import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:yaml/yaml.dart';

import '../l10n/l10n.dart';
import 'clash_profile.dart' show plain;
import 'engine_capability.dart' show EngineIssue;
import 'generator.dart';
import 'member_ref.dart';
import 'overrides.dart';
import 'xray.dart';

/// M2-PLAN-01 (data contract §3): a compile of one frozen input gives a
/// semantic plan that can be compared, apart from its runtime bindings.
///
/// The existing path (ConfigApplier.build) keeps generating and deploying.
/// Next to it, the input it used is frozen, every script's real output is
/// recorded once, and a shadow compile replays both; the two results are
/// compared as plans. Nothing here changes what is deployed.

/// Format of [SemanticPlan.body] and of what [planId] digests.
/// 2: the backend compatibility version is part of the digest.
/// 3: the frozen input carries why a node cannot run (GenNode.unavailable).
const planFormatVersion = 3;

/// Bumped whenever generation, the managed layer or the overrides change
/// what one input compiles to. Part of every plan id.
const generatorVersion = 'mimox-gen-1';

/// The backends the generator writes for (data contract §3: part of every
/// plan id): the mihomo pinned in core/go.mod and the Xray core pinned in
/// plugins/xray/go.mod. A compile-time identifier, not a capability
/// registry (that is D3) and not the version a running core reports (that
/// belongs to materialization). A test keeps it equal to both pins.
const backendCompatVersion = 'mihomo/v1.19.34+xray-core/v1.260327.0';

// ---------------------------------------------------------------- canonical

/// The canonical form: map keys as strings in sorted order (mihomo reads
/// keys by name), every list in its own order (rules, group members,
/// proxies and overrides are ordered).
Object? canonical(Object? v) {
  if (v is Map) {
    final entries = [for (final e in v.entries) MapEntry('${e.key}', e.value)]
      ..sort((a, b) => a.key.compareTo(b.key));
    return <String, Object?>{
      for (final e in entries) e.key: canonical(e.value),
    };
  }
  if (v is List) return [for (final x in v) canonical(x)];
  return v;
}

String canonicalJson(Object? v) =>
    jsonEncode(canonical(v), toEncodable: (o) => '$o');

String digestOf(Object? v) =>
    sha256.convert(utf8.encode(canonicalJson(v))).toString();

bool canonicalEquals(Object? a, Object? b) =>
    canonicalJson(a) == canonicalJson(b);

/// Paths (no values: a value may be a credential) where [a] and [b] differ,
/// at most [limit].
List<String> diffPaths(Object? a, Object? b, {int limit = 20}) {
  final out = <String>[];
  void walk(Object? x, Object? y, String path) {
    if (out.length >= limit) return;
    if (x is Map && y is Map) {
      final keys = {
        ...x.keys.map((k) => '$k'),
        ...y.keys.map((k) => '$k'),
      }.toList()..sort();
      for (final k in keys) {
        final inX = x.keys.any((e) => '$e' == k),
            inY = y.keys.any((e) => '$e' == k);
        final p = path.isEmpty ? k : '$path.$k';
        if (inX != inY) {
          out.add(inX ? '$p (only before)' : '$p (only after)');
        } else {
          walk(
            x[x.keys.firstWhere((e) => '$e' == k)],
            y[y.keys.firstWhere((e) => '$e' == k)],
            p,
          );
        }
        if (out.length >= limit) return;
      }
      return;
    }
    if (x is List && y is List) {
      if (x.length != y.length) {
        out.add('$path (length ${x.length} → ${y.length})');
        return;
      }
      for (var i = 0; i < x.length; i++) {
        walk(x[i], y[i], '$path[$i]');
        if (out.length >= limit) return;
      }
      return;
    }
    if (canonicalJson(x) != canonicalJson(y)) {
      out.add(path.isEmpty ? '(root)' : path);
    }
  }

  walk(canonical(a), canonical(b), '');
  return out;
}

// ---------------------------------------------------------------- frozen input

Map<String, Object?> managedToJson(ManagedSettings m) => {
  'mixedPort': m.mixedPort,
  'allowLan': m.allowLan,
  'lanUser': m.lanUser,
  'lanPassword': m.lanPassword,
  'ipv6': m.ipv6,
  'mode': m.mode,
  'tunStack': m.tunStack,
  'tunMtu': m.tunMtu,
  'dns': m.dns,
  'dnsForce': m.dnsForce,
  'sniffer': m.sniffer,
  'advanced': m.advanced,
};

ManagedSettings managedFromJson(Map<String, Object?> j) => ManagedSettings(
  mixedPort: j['mixedPort'] as int,
  allowLan: j['allowLan'] as bool,
  lanUser: j['lanUser'] as String?,
  lanPassword: j['lanPassword'] as String?,
  ipv6: j['ipv6'] as bool,
  mode: j['mode'] as String,
  tunStack: j['tunStack'] as String,
  tunMtu: j['tunMtu'] as int,
  dns: (j['dns'] as Map?)?.cast<String, Object?>(),
  dnsForce: j['dnsForce'] as bool,
  sniffer: j['sniffer'] as bool,
  advanced: (j['advanced'] as Map).cast<String, Object?>(),
);

Map<String, Object?> genInputToJson(GenInput i) => {
  'baseExtra': i.baseExtra,
  'notes': [
    for (final n in i.notes) {'layer': n.layer, 'message': n.message},
  ],
  'nodes': [
    for (final n in i.nodes)
      {
        'id': n.id,
        'spec': n.spec,
        'displayName': n.displayName,
        'stale': n.stale,
        'xray': n.xray,
        'unavailable': n.unavailable?.toJson(),
      },
  ],
  'groups': [
    for (final g in i.groups)
      {
        'name': g.name,
        'spec': g.spec,
        'members': [for (final m in g.members) m.toJson()],
      },
  ],
  'rules': i.rules,
  'prependRules': i.prependRules,
  'appendRules': i.appendRules,
  'proxyProviders': i.proxyProviders,
  'ruleProviders': i.ruleProviders,
  'additions': [
    for (final a in i.additions)
      {
        'id': a.id,
        'groupName': a.groupName,
        'member': a.member.toJson(),
        'head': a.head,
      },
  ],
  'managed': managedToJson(i.managed),
};

Map<String, Object?> _map(Object? v) => (v as Map).cast<String, Object?>();
List<String> _strings(Object? v) => [for (final x in v as List) x as String];

GenInput genInputFromJson(Map<String, Object?> j, {ManagedSettings? managed}) =>
    GenInput(
      baseExtra: _map(j['baseExtra']),
      notes: [
        for (final n in j['notes'] as List)
          GenIssue(_map(n)['layer'] as String, _map(n)['message'] as String),
      ],
      nodes: [
        for (final n in (j['nodes'] as List).map(_map))
          GenNode(
            id: n['id'] as int,
            spec: _map(n['spec']),
            displayName: n['displayName'] as String,
            stale: n['stale'] as bool,
            xray: n['xray'] == null ? null : _map(n['xray']),
            unavailable: n['unavailable'] == null ? null : EngineIssue.fromJson(_map(n['unavailable'])),
          ),
      ],
      groups: [
        for (final g in (j['groups'] as List).map(_map))
          GenGroup(
            name: g['name'] as String,
            spec: _map(g['spec']),
            members: [
              for (final m in g['members'] as List) MemberRef.fromJson(_map(m)),
            ],
          ),
      ],
      rules: _strings(j['rules']),
      prependRules: _strings(j['prependRules']),
      appendRules: _strings(j['appendRules']),
      proxyProviders: {
        for (final e in _map(j['proxyProviders']).entries) e.key: _map(e.value),
      },
      ruleProviders: {
        for (final e in _map(j['ruleProviders']).entries) e.key: _map(e.value),
      },
      additions: [
        for (final a in (j['additions'] as List).map(_map))
          GroupAddition(
            id: a['id'] as int,
            groupName: a['groupName'] as String,
            member: MemberRef.fromJson(_map(a['member'])),
            head: a['head'] as bool,
          ),
      ],
      managed: managed ?? managedFromJson(_map(j['managed'])),
    );

/// What a compile reads, copied at one point: the generator input, the
/// managed settings, the overrides in their stored order and the profile
/// name scripts see. Later edits to the objects the old path holds cannot
/// reach it; every [input] is a fresh copy.
///
/// The managed settings are kept once ([managed]); [input] always carries
/// them, so [withManaged] changes every later compile, with or without
/// overrides.
class FrozenCompile {
  FrozenCompile._(
    this._input,
    this._managed,
    this._overrides,
    this.profileName,
  );

  /// Freezes [input] and [managed] now; the overrides and the profile name
  /// are known later on the old path ([withOverrides]).
  factory FrozenCompile.freeze(
    GenInput input,
    ManagedSettings managed, {
    List<OverrideItem> overrides = const [],
    String profileName = '',
  }) {
    final i = plain(genInputToJson(input)) as Map<String, Object?>
      ..remove('managed');
    final m = plain(managedToJson(managed)) as Map<String, Object?>;
    return FrozenCompile._build(i, m, _overridesToJson(overrides), profileName);
  }

  factory FrozenCompile._build(
    Map<String, Object?> i,
    Map<String, Object?> m,
    List<Map<String, Object?>> o,
    String profileName,
  ) => FrozenCompile._(i, m, o, profileName);

  final Map<String, Object?> _input;
  final Map<String, Object?> _managed;
  final List<Map<String, Object?>> _overrides;
  final String profileName;

  /// Digest of everything frozen (credentials included only as a digest).
  /// Computed when first read (off the UI isolate in the shadow).
  late final String digest = digestOf({
    'format': planFormatVersion,
    'input': _input,
    'managed': _managed,
    'overrides': _overrides,
    'profile': profileName,
  });

  FrozenCompile withOverrides(
    List<OverrideItem> overrides,
    String profileName,
  ) => FrozenCompile._build(
    _input,
    _managed,
    _overridesToJson(overrides),
    profileName,
  );

  /// The same input with other managed settings (other runtime bindings).
  FrozenCompile withManaged(ManagedSettings managed) => FrozenCompile._build(
    _input,
    plain(managedToJson(managed)) as Map<String, Object?>,
    _overrides,
    profileName,
  );

  ManagedSettings get managed =>
      managedFromJson(plain(_managed) as Map<String, Object?>);

  GenInput get input =>
      genInputFromJson(plain(_input) as Map<String, Object?>, managed: managed);

  List<OverrideItem> get overrides => [
    for (final o in _overrides)
      OverrideItem(
        id: o['id'] as int,
        name: o['name'] as String,
        kind: OverrideKind.byId(o['kind'] as String),
        content: o['content'] as String,
        priority: o['priority'] as int,
      ),
  ];

  bool get hasScripts =>
      _overrides.any((o) => o['kind'] == OverrideKind.script.id);

  static List<Map<String, Object?>> _overridesToJson(
    List<OverrideItem> items,
  ) => [
    for (final o in items)
      {
        'id': o.id,
        'name': o.name,
        'kind': o.kind.id,
        'content': o.content,
        'priority': o.priority,
      },
  ];
}

// ---------------------------------------------------------------- script tape

/// A recorded script call did not match what the shadow asked for.
class TapeMiss implements Exception {
  TapeMiss(this.message);
  final String message;
  @override
  String toString() => 'TapeMiss: $message';
}

/// One real script call on the old path, in call order.
class ScriptRecord {
  ScriptRecord(this.seq, this.inputDigest, this.outcome);

  /// 0-based position in the call order.
  final int seq;

  /// Digest of (script, config it got, profile name); null when the input
  /// could not be digested (the call can then never be replayed).
  final String? inputDigest;

  /// What the real run returned (a copy); null when it could not be kept.
  final ScriptOutcome? outcome;
}

/// Records every real script call of the old path, in order, so a shadow
/// compile replays those outputs instead of running a script again (a
/// script may have side effects or answer differently each time).
///
/// Each call is its own record: two calls with the same script and the same
/// input are two records, never one overwriting the other. A replay is a
/// [ReplaySession] with its own cursor from the first record.
class ScriptTape {
  final _records = <ScriptRecord>[];

  /// Real script calls recorded (each one ran exactly once).
  int get length => _records.length;
  bool get isEmpty => _records.isEmpty;
  List<ScriptRecord> get records => List.unmodifiable(_records);

  static String _key(
    String js,
    Map<String, Object?> config,
    String profileName,
  ) => digestOf({'js': js, 'config': config, 'profile': profileName});

  static ScriptOutcome _copy(ScriptOutcome o) => ScriptOutcome(
    config: o.config == null ? null : deepCopy(o.config!),
    logs: [...o.logs],
    error: o.error,
  );

  /// Runs [real] and records the call. Recording never changes the real
  /// run: it runs exactly once and its outcome is returned as is, even when
  /// recording fails (that record then misses on replay).
  ScriptRunner record(ScriptRunner real) => (js, config, profileName) async {
    String? key;
    try {
      key = _key(js, config, profileName);
    } catch (_) {}
    final out = await real(js, config, profileName);
    ScriptOutcome? kept;
    try {
      kept = _copy(out);
    } catch (_) {}
    // Override scripts run one after another; the order is the call order.
    _records.add(ScriptRecord(_records.length, key, kept));
    return out;
  };

  /// A new replay from the first record.
  ReplaySession session() => ReplaySession._(this);
}

/// One replay of a [ScriptTape]: call n gets record n, and only if its
/// input is the recorded one. Never runs anything.
class ReplaySession {
  ReplaySession._(this._tape);
  final ScriptTape _tape;
  int _cursor = 0;

  /// Records handed out so far.
  int get consumed => _cursor;

  ScriptRunner get runner => (js, config, profileName) async {
    final n = _cursor;
    if (n >= _tape._records.length) {
      throw TapeMiss(
        'script call #${n + 1}: the old path made only ${_tape._records.length}',
      );
    }
    final r = _tape._records[n];
    if (r.inputDigest == null || r.outcome == null) {
      throw TapeMiss('script call #${n + 1}: not recorded');
    }
    if (r.inputDigest != ScriptTape._key(js, config, profileName)) {
      throw TapeMiss(
        'script call #${n + 1}: input differs from the recorded call',
      );
    }
    _cursor++;
    return ScriptTape._copy(r.outcome!);
  };
}

// ---------------------------------------------------------------- compile

/// Result of [compileFrozen]: mirrors ConfigApplier.build without the
/// database (no orphan marks) and without running scripts itself.
class FrozenOutcome {
  FrozenOutcome.ok(this.gen) : layer = null, error = null;
  FrozenOutcome.fail(this.layer, this.error, this.gen);
  final GenResult gen;
  final String? layer;
  final String? error;
  bool get ok => layer == null;
}

/// Compiles [f]: generation, overrides (scripts through [script]), the
/// checks after overrides. [xray] as in [generateConfig].
///
/// [afterGenerate] runs right after generation, before the override layer
/// (the shadow switches to the language the old path's outcome was
/// settled in there).
Future<FrozenOutcome> compileFrozen(
  FrozenCompile f, {
  Map<int, XrayEndpoint>? xray,
  ScriptRunner? script,
  required String staticLayer,
  required String overrideLayer,
  required String finalLayer,
  void Function()? afterGenerate,
}) async {
  final gen = generateConfig(f.input, xrayEndpoints: xray);
  afterGenerate?.call();
  if (!gen.ok) {
    return FrozenOutcome.fail(
      staticLayer,
      gen.errors.map((e) => e.message).join('\n'),
      gen,
    );
  }
  final items = f.overrides;
  if (items.isEmpty) return FrozenOutcome.ok(gen);
  final OverrideResult res;
  try {
    res = await applyOverrides(
      gen.config,
      items,
      profileName: f.profileName,
      script: script,
    );
  } on OverrideError catch (e) {
    return FrozenOutcome.fail(overrideLayer, '$e', gen);
  }
  finalizeConfig(gen, res.config, f.managed);
  if (!gen.ok) {
    return FrozenOutcome.fail(
      finalLayer,
      gen.errors.map((e) => e.message).join('\n'),
      gen,
    );
  }
  return FrozenOutcome.ok(gen);
}

// ---------------------------------------------------------------- semantic plan

/// Marks where a runtime binding goes in [SemanticPlan.body]: a map whose
/// only key is [slotKey]. The config's own keys named [slotKey] (or
/// [slotKey] followed by `~`) get one more `~` in the body, so no map from
/// the config is ever taken for a slot; [SemanticPlan.materialize] takes it
/// off again.
const slotKey = 'x-mimox-slot';

bool _slotLike(String k) =>
    k.startsWith(slotKey) &&
    k.substring(slotKey.length).split('').every((c) => c == '~');

Object? _escapeSlots(Object? v) {
  if (v is Map) {
    return <String, Object?>{
      for (final e in v.entries)
        (_slotLike('${e.key}') ? '${e.key}~' : '${e.key}'): _escapeSlots(
          e.value,
        ),
    };
  }
  if (v is List) return [for (final x in v) _escapeSlots(x)];
  return v;
}

String _unescapeKey(String k) =>
    k != slotKey && _slotLike(k) ? k.substring(0, k.length - 1) : k;

Object? _unescapeSlots(Object? v) {
  if (v is Map) {
    return <String, Object?>{
      for (final e in v.entries)
        _unescapeKey('${e.key}'): _unescapeSlots(e.value),
    };
  }
  if (v is List) return [for (final x in v) _unescapeSlots(x)];
  return v;
}

/// The Xray nodes of a result in plugin order: (node id, proxy name).
List<(int, String)> xrayNodesOf(GenResult g) => [
  for (final id in g.xrayNodeIds)
    if (g.nameByNodeId[id] case final name?) (id, name),
];

/// A deployed config split into its meaning and its runtime bindings.
///
/// Bindings are found only at fixed, typed places (never by searching the
/// text for a port): the managed ports and LAN authentication at the top,
/// and for each Xray node its proxy's port, username and password and the
/// matching plugin inbound's port and account. Everything else is the plan.
class SemanticPlan {
  SemanticPlan._(this.body, this.bindings, this.unbound)
    : planId = digestOf({
        'format': planFormatVersion,
        'generator': generatorVersion,
        'backend': backendCompatVersion,
        'plan': body,
      });

  factory SemanticPlan.extract(
    Map<String, Object?> config,
    List<(int, String)> xrayNodes,
  ) {
    final body = _escapeSlots(config) as Map<String, Object?>;
    final bindings = <String, Object?>{};
    final unbound = <String>[];

    Object? bind(String id, Object? value) {
      final raw = _unescapeSlots(value);
      if (bindings.containsKey(id) && !canonicalEquals(bindings[id], raw)) {
        unbound.add('$id (two different values)');
        return value;
      }
      bindings[id] = raw;
      return {slotKey: id};
    }

    for (final (key, slot) in const [
      ('mixed-port', 'managed.mixed-port'),
      ('port', 'managed.port'),
      ('socks-port', 'managed.socks-port'),
      ('authentication', 'managed.authentication'),
    ]) {
      if (body.containsKey(key)) body[key] = bind(slot, body[key]);
    }

    final proxies = body['proxies'] is List
        ? body['proxies'] as List
        : const [];
    final plugin = body[xrayPluginKey] is Map
        ? body[xrayPluginKey] as Map
        : null;
    final inbounds = plugin?['inbounds'] is List
        ? plugin!['inbounds'] as List
        : const [];
    for (final (i, (id, name)) in xrayNodes.indexed) {
      final p = proxies.whereType<Map>().where(
        (p) =>
            p['name'] == name &&
            '${p['type']}' == 'socks5' &&
            p['server'] == '127.0.0.1',
      );
      if (p.length != 1) {
        unbound.add('xray.$id (proxy "$name" not found once)');
        continue;
      }
      final proxy = p.single;
      proxy['port'] = bind('xray.$id.port', proxy['port']);
      proxy['username'] = bind('xray.$id.user', proxy['username']);
      proxy['password'] = bind('xray.$id.pass', proxy['password']);
      final inbound = i < inbounds.length && inbounds[i] is Map
          ? inbounds[i] as Map
          : null;
      if (inbound == null || inbound['tag'] != 'in-${i + 1}') {
        unbound.add('xray.$id (plugin inbound in-${i + 1} not found)');
        continue;
      }
      inbound['port'] = bind('xray.$id.port', inbound['port']);
      final accounts = (inbound['settings'] as Map?)?['accounts'];
      if (accounts is List && accounts.length == 1 && accounts.single is Map) {
        final a = accounts.single as Map;
        a['user'] = bind('xray.$id.user', a['user']);
        a['pass'] = bind('xray.$id.pass', a['pass']);
      } else {
        unbound.add('xray.$id (plugin account not found)');
      }
    }
    return SemanticPlan._(
      canonical(body) as Map<String, Object?>,
      bindings,
      unbound,
    );
  }

  /// The config without its bindings: slots where they go.
  final Map<String, Object?> body;

  /// Slot id → value.
  final Map<String, Object?> bindings;

  /// Bindings that could not be located where they belong; their values
  /// stay in [body] (so [planId] then depends on them).
  final List<String> unbound;

  /// Digest of the plan format, the generator and backend compatibility
  /// versions and [body].
  final String planId;

  /// The config again, with [with_] (default: the extracted values) in
  /// the slots. Throws when a slot has no value.
  Map<String, Object?> materialize([Map<String, Object?>? with_]) {
    final values = with_ ?? bindings;
    Object? fill(Object? v) {
      if (v is Map) {
        if (v.length == 1 && v.containsKey(slotKey)) {
          final id = v[slotKey] as String;
          if (!values.containsKey(id)) {
            throw StateError('no value for binding $id');
          }
          return plain(values[id]);
        }
        return <String, Object?>{
          for (final e in v.entries) _unescapeKey('${e.key}'): fill(e.value),
        };
      }
      if (v is List) return [for (final x in v) fill(x)];
      return v;
    }

    return fill(body) as Map<String, Object?>;
  }
}

/// Checks runtime bindings on their own (no values in the result): ports
/// in range and not shared, Xray accounts present, LAN authentication a
/// list of `user:password` with both parts set.
List<String> verifyBindings(Map<String, Object?> b) {
  final issues = <String>[];
  final ports = <int, String>{};
  for (final e in b.entries) {
    if (e.key == 'managed.authentication') {
      final v = e.value;
      if (v is! List || v.isEmpty) {
        issues.add('${e.key}: not a list of accounts');
        continue;
      }
      for (final (i, a) in v.indexed) {
        final colon = a is String ? a.indexOf(':') : -1;
        if (colon < 0) {
          issues.add('${e.key}[$i]: not user:password');
        } else if (colon == 0) {
          issues.add('${e.key}[$i]: empty user');
        } else if (colon == (a as String).length - 1) {
          issues.add('${e.key}[$i]: empty password');
        }
      }
    } else if (e.key.endsWith('port')) {
      final v = e.value;
      if (v is! int || v < 1 || v > 65535) {
        issues.add('${e.key}: not a port');
        continue;
      }
      if (ports[v] case final other?) {
        issues.add('${e.key}: same port as $other');
      }
      ports[v] = e.key;
    } else if (e.key.endsWith('.user') || e.key.endsWith('.pass')) {
      if (e.value is! String || (e.value as String).isEmpty) {
        issues.add('${e.key}: empty');
      }
    }
  }
  return issues;
}

/// The plan of a generated result (its YAML is what the old path deploys).
SemanticPlan planOf(GenResult g) => SemanticPlan.extract(
  plain(loadYaml(g.yaml!)) as Map<String, Object?>,
  xrayNodesOf(g),
);

// ---------------------------------------------------------------- shadow

/// A failed compile without its text: the failing layer and a digest of
/// the error (an error may quote a rule, a script message or a value).
/// Two failures are the same failure when their fingerprints are equal.
String failureFingerprint(String layer, String? error) =>
    digestOf({'layer': layer, 'error': error ?? ''}).substring(0, 16);

/// How the shadow compile compared with the old path for one build.
class ShadowReport {
  ShadowReport({
    required this.inputDigest,
    this.oldPlanId,
    this.newPlanId,
    this.oldLayer,
    this.newLayer,
    this.oldFailure,
    this.newFailure,
    this.differences = const [],
    this.bindingsEqual = true,
    this.roundTrip = true,
    this.bindingIndependence = BindingIndependence.notChecked,
    this.checkedBindings = const [],
    this.compatReason,
    this.unbound = const [],
    this.bindingIssues = const [],
    this.unperturbed = const [],
    this.scriptsRecorded = 0,
    this.scriptsReplayed = 0,
    this.error,
  });

  final String inputDigest;

  /// The plan of each side; null when that side did not compile.
  final String? oldPlanId;
  final String? newPlanId;

  /// The failing layer on each side (null: that side compiled).
  final String? oldLayer;
  final String? newLayer;

  /// [failureFingerprint] of each side's failure (null: it compiled).
  final String? oldFailure;
  final String? newFailure;

  /// Paths where the two plans differ (no values).
  final List<String> differences;
  final bool bindingsEqual;

  /// The old config comes back exactly from its plan and bindings.
  final bool roundTrip;
  final BindingIndependence bindingIndependence;

  /// Which bindings [bindingIndependence] covers: 'managed' (ports, LAN
  /// authentication) and 'xray' (local endpoints and accounts).
  final List<String> checkedBindings;

  /// Why the plan cannot be shown to be independent of the bindings, so the
  /// config stays on the compatible path (bound as it is, never rebound).
  final String? compatReason;

  /// Bindings that could not be located where they belong (their values
  /// stay in the plan). Never ignored: [bindingsValid] is false.
  final List<String> unbound;

  /// What [verifyBindings] found in the old path's bindings.
  final List<String> bindingIssues;

  /// Bindings the independence check was meant to move but which came out
  /// the same: the check did not happen for them, so nothing is proven.
  final List<String> unperturbed;

  /// Script calls recorded on the old path (each one a real run, in order).
  final int scriptsRecorded;

  /// Recorded calls the shadow compile replayed.
  final int scriptsReplayed;

  /// The shadow itself failed (a replay miss, an exception).
  final String? error;

  bool get bothCompiled => oldPlanId != null && newPlanId != null;

  /// Both sides compiled to one plan. Two failures never make a same plan.
  bool get samePlan => bothCompiled && oldPlanId == newPlanId;

  /// Both sides failed, in the same layer with the same error (compared by
  /// fingerprint). Not a pass: there is no plan to agree on.
  bool get failedAlike =>
      error == null &&
      oldLayer != null &&
      oldLayer == newLayer &&
      oldFailure != null &&
      oldFailure == newFailure;

  /// Plan consistency: both sides compiled the same plan with the same
  /// bindings, the old config comes back from them, and the shadow replayed
  /// every recorded script call.
  bool get planConsistent =>
      error == null &&
      samePlan &&
      differences.isEmpty &&
      bindingsEqual &&
      roundTrip &&
      scriptsReplayed == scriptsRecorded;

  /// Binding validity, apart from the plan: every binding found where it
  /// belongs, and each one valid on its own.
  bool get bindingsValid => unbound.isEmpty && bindingIssues.isEmpty;

  /// Binding independence was proven, or there is a stated reason it could
  /// not be (a compatible-path config).
  bool get independenceSettled =>
      unperturbed.isEmpty &&
      switch (bindingIndependence) {
        BindingIndependence.proven => true,
        BindingIndependence.dependent => false,
        BindingIndependence.notChecked => compatReason != null,
      };

  /// The full pass: a compiled plan, consistent, with valid bindings and
  /// settled independence. Never true when either side failed.
  bool get agrees => planConsistent && bindingsValid && independenceSettled;

  @override
  String toString() {
    if (agrees) return 'shadow plan agrees ($oldPlanId)';
    if (failedAlike) {
      return 'shadow failed alike: $oldLayer (failure $oldFailure)';
    }
    return 'shadow plan differs: ${[if (error != null) error, if (oldLayer != newLayer) 'outcome ${oldLayer ?? 'compiled'} → ${newLayer ?? 'compiled'}', if (oldLayer != null && oldLayer == newLayer && oldFailure != newFailure) 'failure $oldLayer: $oldFailure → $newFailure', if (bothCompiled && oldPlanId != newPlanId) 'plan $oldPlanId → $newPlanId', ...differences, if (!bindingsEqual) 'bindings', if (!roundTrip) 'round trip', if (scriptsReplayed != scriptsRecorded) 'replayed $scriptsReplayed of $scriptsRecorded script calls', if (bindingIndependence == BindingIndependence.dependent) 'plan depends on bindings', for (final u in unbound) 'unbound $u', for (final i in bindingIssues) 'invalid binding $i', for (final u in unperturbed) 'not perturbed $u', if (bothCompiled && bindingIndependence == BindingIndependence.notChecked && compatReason == null) 'binding independence not checked'].join('; ')}';
  }
}

enum BindingIndependence {
  /// Compiled again with every checked binding moved (each one seen to
  /// change): the same plan.
  proven,

  /// The plan changed with the bindings.
  dependent,

  /// Not checked: the config failed, or scripts could see the bindings.
  notChecked,
}

/// Other values for every binding (ports moved, credentials changed).
ManagedSettings perturbManaged(ManagedSettings m) => ManagedSettings(
  mixedPort: m.mixedPort == 65535 ? 1024 : m.mixedPort + 1,
  allowLan: m.allowLan,
  lanUser: m.lanUser,
  lanPassword: m.lanUser == null
      ? m.lanPassword
      : '${m.lanPassword ?? ''}-other',
  ipv6: m.ipv6,
  mode: m.mode,
  tunStack: m.tunStack,
  tunMtu: m.tunMtu,
  dns: m.dns,
  dnsForce: m.dnsForce,
  sniffer: m.sniffer,
  advanced: {
    ...m.advanced,
    for (final k in const ['port', 'socks-port'])
      if (m.advanced[k] case final int p) k: p == 65535 ? 1025 : p + 1,
  },
);

Map<int, XrayEndpoint> perturbXray(
  Iterable<int> nodeIds,
  Map<int, XrayEndpoint>? xray,
) => {
  for (final (i, id) in nodeIds.indexed)
    id: XrayEndpoint(
      xray?[id] == null ? 30000 + i : (xray![id]!.port + 1000) % 64511 + 1024,
      '${xray?[id]?.user ?? 'check'}-other',
      '${xray?[id]?.pass ?? 'check'}-other',
    ),
};

/// One shadow comparison as plain data, so it can run on another isolate:
/// the UI isolate only freezes the input and records the scripts;
/// compiling, parsing and comparing happen elsewhere and never delay a
/// deployment.
class ShadowJob {
  ShadowJob({
    required this.frozen,
    required this.tape,
    required this.oldGen,
    required this.oldLayer,
    this.oldError,
    required this.xray,
    required this.staticLayer,
    required this.overrideLayer,
    required this.finalLayer,
    required this.english,
    bool? outcomeEnglish,
  }) : outcomeEnglish = outcomeEnglish ?? english;
  final FrozenCompile frozen;
  final ScriptTape tape;
  final GenResult? oldGen;
  final String? oldLayer;

  /// The old path's error text (fingerprinted, never reported).
  final String? oldError;
  final Map<int, XrayEndpoint>? xray;
  final String staticLayer, overrideLayer, finalLayer;

  /// The UI language (L10n.english) the old path generated in, frozen in
  /// the same synchronous step as the input. A new isolate does not inherit
  /// L10n, so the language travels as data.
  final bool english;

  /// The language when the old path settled its outcome (after the last
  /// script call): an override or final-check error is worded in it. Equal
  /// to [english] unless the language changed during the build.
  final bool outcomeEnglish;

  /// Compares in the frozen languages. On the calling isolate L10n.english
  /// is set only while the comparison runs and is put back afterwards.
  Future<ShadowReport> run() => shadowCompare(
    frozen: frozen,
    tape: tape,
    oldGen: oldGen,
    oldLayer: oldLayer,
    oldError: oldError,
    xray: xray,
    staticLayer: staticLayer,
    overrideLayer: overrideLayer,
    finalLayer: finalLayer,
    english: english,
    outcomeEnglish: outcomeEnglish,
  );

  /// [run] on another isolate. Never throws: a failure is the report's error.
  Future<ShadowReport> runIsolated() => Isolate.run(run).catchError(
    (Object e) => ShadowReport(
      inputDigest: '',
      oldLayer: oldLayer,
      error: 'shadow isolate: $e',
    ),
  );
}

/// Compares the old path's result with a compile of [frozen] that replays
/// [tape] from its first call. [oldGen], [oldLayer] and [oldError] are what
/// the old path produced (null layer: it compiled). The independence check
/// replays the tape again from its first call, in a session of its own.
///
/// [english] is the language generation ran in and [outcomeEnglish] the
/// one the old outcome was worded in (null: the current L10n.english).
/// L10n.english is set for the compiles and always put back.
/// Never throws: a failure is [ShadowReport.error].
Future<ShadowReport> shadowCompare({
  required FrozenCompile frozen,
  required ScriptTape tape,
  required GenResult? oldGen,
  required String? oldLayer,
  String? oldError,
  required Map<int, XrayEndpoint>? xray,
  required String staticLayer,
  required String overrideLayer,
  required String finalLayer,
  ManagedSettings Function(ManagedSettings) perturb = perturbManaged,
  bool? english,
  bool? outcomeEnglish,
}) async {
  final callerEnglish = L10n.english;
  final generateIn = english ?? callerEnglish;
  final settleIn = outcomeEnglish ?? generateIn;
  var replayed = 0;
  try {
    Future<(FrozenOutcome, ReplaySession)> compile(
      FrozenCompile f,
      Map<int, XrayEndpoint>? x,
    ) async {
      final session = tape.session();
      L10n.english = generateIn;
      try {
        final out = await compileFrozen(
          f,
          xray: x,
          script: session.runner,
          staticLayer: staticLayer,
          overrideLayer: overrideLayer,
          finalLayer: finalLayer,
          afterGenerate: () => L10n.english = settleIn,
        );
        return (out, session);
      } finally {
        L10n.english = callerEnglish;
      }
    }

    final FrozenOutcome shadow;
    try {
      final (out, session) = await compile(frozen, xray);
      shadow = out;
      replayed = session.consumed;
    } on TapeMiss catch (e) {
      return ShadowReport(
        inputDigest: frozen.digest,
        oldLayer: oldLayer,
        error: '$e',
        scriptsRecorded: tape.length,
        scriptsReplayed: replayed,
      );
    }
    final oldOk = oldLayer == null && oldGen?.yaml != null;
    if (!oldOk || !shadow.ok) {
      final oldL = oldOk ? null : (oldLayer ?? 'unknown');
      return ShadowReport(
        inputDigest: frozen.digest,
        oldPlanId: oldOk ? planOf(oldGen!).planId : null,
        newPlanId: shadow.ok ? planOf(shadow.gen).planId : null,
        oldLayer: oldL,
        newLayer: shadow.layer,
        oldFailure: oldL == null ? null : failureFingerprint(oldL, oldError),
        newFailure: shadow.layer == null
            ? null
            : failureFingerprint(shadow.layer!, shadow.error),
        scriptsRecorded: tape.length,
        scriptsReplayed: replayed,
      );
    }
    final oldConfig = plain(loadYaml(oldGen!.yaml!)) as Map<String, Object?>;
    final oldPlan = SemanticPlan.extract(oldConfig, xrayNodesOf(oldGen));
    final newPlan = planOf(shadow.gen);
    final roundTrip = canonicalEquals(oldPlan.materialize(), oldConfig);

    // Scripts saw the compile's input: with Xray nodes that holds their local
    // endpoints, so a script could have used them anywhere. Such a config is
    // not rebound; it keeps the compatible path (bound as it is), and only
    // the managed bindings (which no script sees) are checked.
    final xrayIds = [for (final (id, _) in xrayNodesOf(oldGen)) id];
    String? compat = frozen.hasScripts && xrayIds.isNotEmpty
        ? 'a script override can read the Xray local endpoints'
        : null;
    final checked = [
      'managed',
      if (compat == null && xrayIds.isNotEmpty) 'xray',
    ];
    var independence = BindingIndependence.notChecked;
    var unperturbed = const <String>[];
    try {
      final (perturbed, _) = await compile(
        frozen.withManaged(perturb(frozen.managed)),
        compat == null ? perturbXray(xrayIds, xray) : xray,
      );
      if (!perturbed.ok) {
        independence = BindingIndependence.dependent;
      } else {
        final moved = planOf(perturbed.gen);
        if (moved.planId != newPlan.planId) {
          independence = BindingIndependence.dependent;
        } else {
          // A same plan proves nothing unless the bindings really moved.
          bool covered(String id) =>
              (id.startsWith('managed.') && checked.contains('managed')) ||
              (id.startsWith('xray.') && checked.contains('xray'));
          unperturbed = [
            for (final e in newPlan.bindings.entries)
              if (covered(e.key) &&
                  (!moved.bindings.containsKey(e.key) ||
                      canonicalEquals(moved.bindings[e.key], e.value)))
                e.key,
          ];
          independence =
              unperturbed.isEmpty && newPlan.bindings.keys.any(covered)
              ? BindingIndependence.proven
              : BindingIndependence.notChecked;
        }
      }
    } on TapeMiss {
      // A script got another input (or call order) when only the bindings
      // moved: it sees a runtime binding.
      compat ??= 'a script override sees a runtime binding';
    }
    return ShadowReport(
      inputDigest: frozen.digest,
      oldPlanId: oldPlan.planId,
      newPlanId: newPlan.planId,
      differences: diffPaths(oldPlan.body, newPlan.body),
      bindingsEqual: canonicalEquals(oldPlan.bindings, newPlan.bindings),
      roundTrip: roundTrip,
      bindingIndependence: independence,
      checkedBindings: independence == BindingIndependence.notChecked
          ? const []
          : checked,
      compatReason: compat,
      unbound: oldPlan.unbound,
      bindingIssues: verifyBindings(oldPlan.bindings),
      unperturbed: unperturbed,
      scriptsRecorded: tape.length,
      scriptsReplayed: replayed,
    );
  } catch (e) {
    return ShadowReport(
      inputDigest: frozen.digest,
      oldLayer: oldLayer,
      error: '$e',
      scriptsRecorded: tape.length,
      scriptsReplayed: replayed,
    );
  }
}
