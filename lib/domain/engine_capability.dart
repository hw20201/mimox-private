/// M2-ENG-01 (data contract §3 "引擎扩展"; D3: DATA-05): what each backend
/// can do, and why one cannot run something.
///
/// Three different facts meet when a node is placed on a backend, and they
/// are kept apart: the static capability (can this backend run these
/// parameters at all: `NodeDraft.mihomoBlocker`/`xrayBlocker` for a draft,
/// `canRunOnXray` and the mihomo spec for a stored node), the runtime
/// availability (is the plugin there, can its port listen: only the core
/// knows, and reports it with a [CoreFailure] code), and the user's engine
/// choice (`nodes.engine`). `ProfileRepo.engineRun` joins them.
library;

import '../l10n/l10n.dart';

/// A backend MimoX can put a node on. Only capabilities the code exercises
/// and tests are declared; nothing is claimed to make the table uniform.
/// There is no runtime version handshake with any backend: the versions the
/// app is built and tested with are `backendCompatVersion` (compile_plan).
enum Backend {
  /// mihomo, in the core process: routes every connection, runs its native
  /// outbounds, checks a config without applying it, reloads in place.
  mihomo(routes: true, outbounds: true, validates: true, hotReload: true),

  /// The Xray plugin (SPEC §6.4): a child process that runs only the
  /// outbounds mihomo hands it through loopback socks inbounds. It routes
  /// nothing. `xray run -test` checks a config; a change restarts the
  /// process instead of reloading it.
  xray(routes: false, outbounds: true, validates: true, hotReload: false),

  /// The single-peer WireGuard prototype (core/wgcore + core/wgbridge). It
  /// is not part of the production cores, and no node is ever placed on it:
  /// promoting it needs its own loopback, fallback and cleanup evidence.
  wireguardSinglePeer(routes: false, outbounds: true, validates: false, hotReload: false, experimental: true);

  const Backend({
    required this.routes,
    required this.outbounds,
    required this.validates,
    required this.hotReload,
    this.experimental = false,
  });

  /// Decides where every connection goes.
  final bool routes;

  /// Runs outbound connections for nodes.
  final bool outbounds;

  /// Checks a config before it runs.
  final bool validates;

  /// Takes a new config without restarting.
  final bool hotReload;

  /// Never chosen for a node in production.
  final bool experimental;

  String get label => switch (this) {
    Backend.mihomo => 'mihomo',
    Backend.xray => 'Xray',
    Backend.wireguardSinglePeer => 'WireGuard',
  };
}

/// Where in the way from the catalog to the running core a problem shows.
enum EngineStage {
  /// From the node and the user's choice alone, before anything runs.
  static,

  /// From the core's check of the config, before anything changes.
  preflight,

  /// While the core starts or reloads it.
  start;

  String get label => switch (this) {
    EngineStage.static => tr('检查节点'),
    EngineStage.preflight => tr('启动前检查'),
    EngineStage.start => tr('启动'),
  };
}

/// Stable codes: a code keeps its meaning across versions. The ones the
/// core reports are the codes of `core/engine` (CodedError).
enum EngineIssueCode {
  /// The backend the user chose cannot run the node as it is.
  engineUnsupported('engine_unsupported'),

  /// The node needs the Xray plugin and this installation has none.
  pluginMissing('plugin_missing'),

  /// A loopback port the plugin needs cannot be listened on.
  localPortUnavailable('local_port_unavailable'),

  /// The Xray plugin rejected the config.
  outboundInvalid('outbound_invalid');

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
  /// the plugin left out when it is missing): what [action] may suggest.
  /// Empty for a failure that is not about one node.
  final Set<Backend> usable;

  /// Whether trying again without changing anything can succeed: a port can
  /// be free again (the app picks a new one); everything else needs the user.
  bool get retryable => code == EngineIssueCode.localPortUnavailable;

  /// What went wrong, for [node] (its display name; null: not about one node).
  String describe([String? node]) {
    final n = node ?? (nodeId == null ? null : '#$nodeId');
    return switch (code) {
      EngineIssueCode.engineUnsupported when backend == Backend.xray =>
        field == null
            ? tr('节点「{0}」锁定由 Xray 运行，但它没有可用的 Xray 出站', [n])
            : tr('节点「{0}」锁定由 Xray 运行，但 Xray 不能运行它当前的参数（{1}）', [n, field]),
      EngineIssueCode.engineUnsupported => tr('节点「{0}」锁定由 {1} 运行，但 {1} 不能运行它', [n, backend.label]),
      EngineIssueCode.pluginMissing => n == null ? tr('配置需要 Xray 插件，但本机没有安装') : tr('节点「{0}」需要 Xray 插件运行，但本机没有安装', [n]),
      EngineIssueCode.localPortUnavailable =>
        n == null
            ? tr('Xray 插件的本机端口 {0} 无法监听（可能被其他程序占用）', [resource])
            : tr('节点「{0}」的 Xray 本机端口 {1} 无法监听（可能被其他程序占用）', [n, resource]),
      EngineIssueCode.outboundInvalid =>
        n == null ? tr('Xray 插件检查整个 Xray 配置没有通过（Xray 没有指出是哪个节点）') : tr('节点「{0}」的 Xray 出站没有通过 Xray 插件的检查', [n]),
    };
  }

  /// What the user can do about it: only a backend in [usable] is offered.
  String get action => switch (code) {
    EngineIssueCode.engineUnsupported when backend == Backend.xray =>
      usable.contains(Backend.mihomo) ? tr('把节点改为 mihomo 或自动运行，或改回 Xray 支持的参数') : tr('改回 Xray 支持的参数：现在没有其他后端能运行这个节点'),
    // Locked to mihomo: Xray can run it, or could once the plugin is there.
    EngineIssueCode.engineUnsupported =>
      usable.contains(Backend.xray) ? tr('把节点改为 Xray 或自动运行') : tr('现在没有后端能运行这个节点：安装带 Xray 插件的版本，再把节点改为 Xray 或自动运行'),
    EngineIssueCode.pluginMissing when usable.contains(Backend.mihomo) => tr('安装带 Xray 插件的版本，或把节点改为 mihomo 运行'),
    EngineIssueCode.pluginMissing when nodeId != null => tr('安装带 Xray 插件的版本：只有 Xray 能运行这个节点'),
    EngineIssueCode.pluginMissing => tr('安装带 Xray 插件的版本'),
    EngineIssueCode.localPortUnavailable => tr('再试一次，MimoX 会换一个端口'),
    EngineIssueCode.outboundInvalid when nodeId != null => tr('检查这个节点的 Xray 参数'),
    EngineIssueCode.outboundInvalid => tr('检查 Xray 节点的参数'),
  };

  /// Everything the user needs, one line each: what failed (on which node or
  /// resource), on which backend and where, and what to do.
  String explain([String? node]) => [
    describe(node),
    tr('后端：{0}　阶段：{1}', [backend.label, stage.label]),
    if (resource != null) tr('资源：{0}', [resource]),
    tr('建议：{0}', [action]),
  ].join('\n');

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
