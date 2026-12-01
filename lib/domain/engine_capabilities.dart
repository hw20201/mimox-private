import '../l10n/l10n.dart';

/// Canonical node engine preference values stored in `nodes.engine`.
const enginePrefAuto = 'auto';
const enginePrefAutoXray = 'auto:xray';
const enginePrefMihomo = 'mihomo';
const enginePrefXray = 'xray';
const enginePrefWgBridge = 'wgbridge';

/// Declared capabilities of a routing/outbound backend (data-contract §3, D3).
class EngineCapability {
  const EngineCapability({
    required this.id,
    required this.minVersion,
    required this.canRoute,
    required this.canOutbound,
    required this.canValidate,
    required this.supportsHotReload,
    this.experimental = false,
  });

  final String id;
  final String minVersion;
  final bool canRoute;
  final bool canOutbound;
  final bool canValidate;
  final bool supportsHotReload;

  /// Experimental prototypes (such as single-peer `wgbridge`) must never
  /// silently replace production routing paths (D3).
  final bool experimental;

  Map<String, Object?> toJson() => {
        'id': id,
        'minVersion': minVersion,
        'canRoute': canRoute,
        'canOutbound': canOutbound,
        'canValidate': canValidate,
        'supportsHotReload': supportsHotReload,
        'experimental': experimental,
      };
}

/// Built-in backend capability declarations for MimoX.
class EngineRegistry {
  const EngineRegistry._();

  static const mihomo = EngineCapability(
    id: 'mihomo',
    minVersion: '1.19.0',
    canRoute: true,
    canOutbound: true,
    canValidate: true,
    supportsHotReload: true,
    experimental: false,
  );

  static const xray = EngineCapability(
    id: 'xray',
    minVersion: '1.8.0',
    canRoute: false,
    canOutbound: true,
    canValidate: true,
    supportsHotReload: true,
    experimental: false,
  );

  /// Standalone WireGuard single-peer prototype (`core/wgbridge`).
  /// Opt-in only; never silently promoted to default routing (ARCHITECTURE §3, D3).
  static const wgbridge = EngineCapability(
    id: 'wgbridge',
    minVersion: '0.1.0-proto',
    canRoute: false,
    canOutbound: true,
    canValidate: false,
    supportsHotReload: false,
    experimental: true,
  );

  static const List<EngineCapability> all = [mihomo, xray, wgbridge];

  static EngineCapability? byId(String id) {
    for (final cap in all) {
      if (cap.id == id) return cap;
    }
    return null;
  }
}

/// Runtime availability of optional plugin/experimental backends during compilation.
class BackendAvailability {
  const BackendAvailability({
    this.mihomoAvailable = true,
    this.xrayPluginAvailable = true,
    this.wgBridgeEnabled = false,
    this.versions = const {'mihomo': '1.19.0', 'xray': '1.8.0'},
  });

  final bool mihomoAvailable;
  final bool xrayPluginAvailable;
  final bool wgBridgeEnabled;
  final Map<String, String> versions;
}

/// Resolution result for a single node's execution engine (DATA-05, D3).
class EngineResolution {
  const EngineResolution({
    required this.nodeId,
    required this.nodeName,
    required this.requestedEngine,
    required this.resolvedBackend,
    required this.manualLock,
    this.errorCode,
    this.field,
    this.reason,
  });

  final int nodeId;
  final String nodeName;

  /// Stored user/auto preference: 'auto' | 'auto:xray' | 'mihomo' | 'xray' | 'wgbridge'
  final String requestedEngine;

  /// Effective backend ('mihomo' | 'xray' | 'wgbridge') or null if unusable.
  final String? resolvedBackend;
  final bool manualLock;
  final String? errorCode;
  final String? field;
  final String? reason;

  bool get ok => resolvedBackend != null && errorCode == null;
}

/// Resolves which backend executes a node without ever silently overriding a
/// manual engine lock or silently promoting an experimental prototype (D3 / DATA-05).
EngineResolution resolveNodeEngine({
  required int nodeId,
  required String nodeName,
  required String requestedEngine,
  required bool hasMihomoSpec,
  required bool hasXrayOutbound,
  required String nodeType,
  required BackendAvailability availability,
}) {
  final eng = requestedEngine.trim().isEmpty ? enginePrefAuto : requestedEngine.trim();

  // Manual lock: mihomo
  if (eng == enginePrefMihomo) {
    if (!availability.mihomoAvailable) {
      return EngineResolution(
        nodeId: nodeId,
        nodeName: nodeName,
        requestedEngine: eng,
        resolvedBackend: null,
        manualLock: true,
        errorCode: 'BACKEND_UNAVAILABLE',
        field: 'engine',
        reason: tr('节点「{0}」已锁定由 mihomo 运行，但 mihomo 内核不可用', [nodeName]),
      );
    }
    if (!hasMihomoSpec) {
      return EngineResolution(
        nodeId: nodeId,
        nodeName: nodeName,
        requestedEngine: eng,
        resolvedBackend: null,
        manualLock: true,
        errorCode: 'MANUAL_ENGINE_UNSUPPORTED',
        field: 'engine',
        reason: tr('节点「{0}」已手动锁定 mihomo，但该节点仅支持 Xray 运行', [nodeName]),
      );
    }
    return EngineResolution(
      nodeId: nodeId,
      nodeName: nodeName,
      requestedEngine: eng,
      resolvedBackend: 'mihomo',
      manualLock: true,
    );
  }

  // Manual lock: xray
  if (eng == enginePrefXray) {
    if (!availability.xrayPluginAvailable) {
      return EngineResolution(
        nodeId: nodeId,
        nodeName: nodeName,
        requestedEngine: eng,
        resolvedBackend: null,
        manualLock: true,
        errorCode: 'PLUGIN_MISSING',
        field: 'xray',
        reason: tr('节点「{0}」已锁定由 Xray 运行，但缺少 Xray 插件程序', [nodeName]),
      );
    }
    if (!hasXrayOutbound) {
      return EngineResolution(
        nodeId: nodeId,
        nodeName: nodeName,
        requestedEngine: eng,
        resolvedBackend: null,
        manualLock: true,
        errorCode: 'MANUAL_ENGINE_UNSUPPORTED',
        field: 'engine',
        reason: tr('节点「{0}」已手动锁定 Xray，但 Xray 不支持该协议组合（{1}）', [nodeName, nodeType]),
      );
    }
    return EngineResolution(
      nodeId: nodeId,
      nodeName: nodeName,
      requestedEngine: eng,
      resolvedBackend: 'xray',
      manualLock: true,
    );
  }

  // Experimental prototype: wgbridge (must be explicitly enabled & WireGuard)
  if (eng == 'wgbridge') {
    if (!availability.wgBridgeEnabled) {
      return EngineResolution(
        nodeId: nodeId,
        nodeName: nodeName,
        requestedEngine: eng,
        resolvedBackend: null,
        manualLock: true,
        errorCode: 'EXPERIMENTAL_DISABLED',
        field: 'engine',
        reason: tr('节点「{0}」指定了实验性 wgbridge 后端，当前未启用', [nodeName]),
      );
    }
    if (nodeType.toLowerCase() != 'wireguard') {
      return EngineResolution(
        nodeId: nodeId,
        nodeName: nodeName,
        requestedEngine: eng,
        resolvedBackend: null,
        manualLock: true,
        errorCode: 'MANUAL_ENGINE_UNSUPPORTED',
        field: 'type',
        reason: tr('实验性 wgbridge 仅支持 WireGuard 节点，不支持 {0}', [nodeType]),
      );
    }
    return EngineResolution(
      nodeId: nodeId,
      nodeName: nodeName,
      requestedEngine: eng,
      resolvedBackend: 'wgbridge',
      manualLock: true,
    );
  }

  // Auto / auto:xray
  final preferXray = eng == enginePrefAutoXray || !hasMihomoSpec;
  if (preferXray) {
    if (hasXrayOutbound && availability.xrayPluginAvailable) {
      return EngineResolution(
        nodeId: nodeId,
        nodeName: nodeName,
        requestedEngine: eng,
        resolvedBackend: 'xray',
        manualLock: false,
      );
    }
    if (!hasMihomoSpec) {
      return EngineResolution(
        nodeId: nodeId,
        nodeName: nodeName,
        requestedEngine: eng,
        resolvedBackend: null,
        manualLock: false,
        errorCode: availability.xrayPluginAvailable ? 'UNSUPPORTED_COMBINATION' : 'PLUGIN_MISSING',
        field: 'xray',
        reason: availability.xrayPluginAvailable
            ? tr('节点「{0}」无法由当前可用后端运行', [nodeName])
            : tr('节点「{0}」需要 Xray 插件，但当前环境缺少 Xray 插件', [nodeName]),
      );
    }
    // Auto fallback to mihomo if Xray plugin is missing and node has valid mihomoSpec
    return EngineResolution(
      nodeId: nodeId,
      nodeName: nodeName,
      requestedEngine: eng,
      resolvedBackend: 'mihomo',
      manualLock: false,
    );
  }

  if (!availability.mihomoAvailable) {
    return EngineResolution(
      nodeId: nodeId,
      nodeName: nodeName,
      requestedEngine: eng,
      resolvedBackend: null,
      manualLock: false,
      errorCode: 'BACKEND_UNAVAILABLE',
      field: 'engine',
      reason: tr('节点「{0}」缺少可用的 mihomo 后端', [nodeName]),
    );
  }

  return EngineResolution(
    nodeId: nodeId,
    nodeName: nodeName,
    requestedEngine: eng,
    resolvedBackend: 'mihomo',
    manualLock: false,
  );
}
