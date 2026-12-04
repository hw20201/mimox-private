/// M2-ENG-01 (data contract §3 "引擎扩展"; D3: DATA-05): what each backend
/// can do, and why one cannot run something.
///
/// Three different facts meet when a node is placed on a backend, and they
/// are kept apart: the static capability (can this backend run these
/// parameters at all: `NodeDraft.mihomoBlocker`/`xrayBlocker` for a draft,
/// `canRunOnXray` and the mihomo spec for a stored node), the runtime
/// availability (is the plugin there, can its port listen: only the core
/// knows, and reports it with a [CoreFailure] code), and the user's engine
/// choice (`nodes.engine`). `decideEngine` (engine_policy.dart) joins them;
/// engine_issue_presenter.dart words them for the user.
library;

/// A backend MimoX can put a node on. What it can run is decided per node
/// (engine_policy.dart), not declared here as flags.
/// There is no runtime version handshake with any backend: the versions the
/// app is built and tested with are `backendCompatVersion` (compile_plan).
enum Backend {
  /// mihomo, in the core process: routes every connection, runs its native
  /// outbounds, checks a config without applying it, reloads in place.
  mihomo,

  /// The Xray plugin (SPEC §6.4): a child process that runs only the
  /// outbounds mihomo hands it through loopback socks inbounds. It routes
  /// nothing. `xray run -test` checks a config; a change restarts the
  /// process instead of reloading it.
  xray;

  String get label => switch (this) {
    Backend.mihomo => 'mihomo',
    Backend.xray => 'Xray',
  };
}

/// Where in the way from the catalog to the running core a problem shows.
enum EngineStage {
  /// From the node and the user's choice alone, before anything runs.
  static,

  /// From the core's check of the config, before anything changes.
  preflight,

  /// While the core starts or reloads it.
  start,
}

/// Stable codes: a code keeps its meaning across versions. The ones the
/// core reports are the codes of `core/engine` (CodedError).
enum EngineIssueCode {
  /// The backend the user chose cannot run the node as it is.
  engineUnsupported('engine_unsupported'),

  /// The node needs the Xray plugin and this installation has none.
  pluginMissing('plugin_missing'),

  /// The installed Xray plugin reported a version outside the supported range.
  pluginIncompatible('plugin_incompatible'),

  /// The installed Xray plugin passed config check but its version could not be
  /// identified (running in compatibility mode).
  pluginVersionUnknown('plugin_version_unknown'),

  /// A loopback port the plugin needs cannot be listened on.
  localPortUnavailable('local_port_unavailable'),

  /// The Xray plugin rejected the config.
  outboundInvalid('outbound_invalid'),

  /// No backend can run the node, whatever the choice: it has neither a
  /// mihomo map nor an Xray outbound (an Xray-only record stored without
  /// its outbound before NodeInput refused that). App-only, like
  /// [engineUnsupported].
  noRunnableBackend('no_runnable_backend');

  const EngineIssueCode(this.code);
  final String code;
}

/// Why a backend cannot run something. Holds ids, field names and local
/// addresses only: never credentials, UUIDs, keys, subscription URLs or the
/// plugin's loopback accounts.
class EngineIssue {
  const EngineIssue({
    required this.backend,
    required this.stage,
    required this.code,
    this.nodeId,
    this.resource,
    this.field,
    this.usable = const {},
  });

  final Backend backend;
  final EngineStage stage;
  final EngineIssueCode code;

  /// The node it is about.
  final int? nodeId;

  /// The local resource it is about ("127.0.0.1:20001").
  final String? resource;

  /// The node field (path) that makes the backend refuse ("dialer-proxy").
  final String? field;

  /// The backends that can run the node now (its static capability, with
  /// the plugin left out when it is missing): the backends the user may
  /// be offered.
  /// Empty for a failure that is not about one node.
  final Set<Backend> usable;

  /// Whether trying again without changing anything can succeed: a port can
  /// be free again (the app picks a new one); everything else needs the user.
  bool get retryable => code == EngineIssueCode.localPortUnavailable;

  /// As frozen with a compile input (compile_plan): every field, by stable
  /// name or code.
  Map<String, Object?> toJson() => {
    'backend': backend.name,
    'stage': stage.name,
    'code': code.code,
    'nodeId': nodeId,
    'resource': resource,
    'field': field,
    'usable': [for (final b in usable) b.name],
  };

  /// The inverse of [toJson]. A name or code this version does not know
  /// throws: a frozen reason is never read as a different one.
  factory EngineIssue.fromJson(Map<String, Object?> j) => EngineIssue(
    backend: Backend.values.byName(j['backend'] as String),
    stage: EngineStage.values.byName(j['stage'] as String),
    code: EngineIssueCode.values.firstWhere((c) => c.code == j['code']),
    nodeId: j['nodeId'] as int?,
    resource: j['resource'] as String?,
    field: j['field'] as String?,
    usable: {for (final b in j['usable'] as List) Backend.values.byName(b as String)},
  );

  @override
  String toString() =>
      '${code.code}(${backend.name}, ${stage.name}${nodeId == null ? '' : ', node $nodeId'}'
      '${resource == null ? '' : ', $resource'}${field == null ? '' : ', $field'})';
}

/// A config that passes every check of the core's preflight except the
/// one for the Xray plugin, which it needs: the core answers `[plugin_missing]`
/// exactly when the plugin is not there (core/engine TestPluginProbe).
const xrayPluginProbe = 'mode: rule\nrules:\n  - MATCH,DIRECT\nx-mimox-xray: {}\n';

/// The code (and its one parameter) the core put in front of an error text:
/// "[code] ..." or "[code resource] ..." (core/engine CodedError). An error
/// without one, or with a code this version does not know, has none.
class CoreFailure {
  const CoreFailure(this.code, this.resource);
  final EngineIssueCode code;
  final String? resource;

  static final _prefix = RegExp(r'^\[([a-z_]+)(?: ([^\]\s]+))?\] ');

  static CoreFailure? parse(String? error) {
    final m = error == null ? null : _prefix.firstMatch(error);
    if (m == null) return null;
    for (final c in EngineIssueCode.values) {
      if (c.code == m[1]) return CoreFailure(c, m[2]);
    }
    return null;
  }
}
