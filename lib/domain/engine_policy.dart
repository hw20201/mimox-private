/// M2-ENG-01 (data contract §3 "引擎扩展"; D3: DATA-05): which backend runs
/// a node. Joins the node's static capability ([NodeCapability]), the
/// runtime availability of the Xray plugin and the user's choice into one
/// [EngineRun]. Pure: ProfileRepo reads the stored node and assembles the
/// capability; the generator consumes the decision.
library;

import 'engine_capability.dart';
import 'merge_patch.dart';
import 'node_identity.dart' show canonicalJson;
import 'share_link.dart' show ProxyMap;
import 'xray.dart';

/// F-PRX-12 engine choice of a node (`nodes.engine`):
/// - `auto` (default): MimoX picks. Xray when mihomo cannot run the node or
///   the node uses a transport Xray runs better ([xrayPreferred]); else mihomo.
/// - `auto:xray`: auto, and MimoX found that mihomo cannot reach the node
///   while Xray can (AppState auto fallback).
/// - `mihomo` / `xray`: the user chose.
const engineAuto = 'auto', engineAutoXray = 'auto:xray';

/// An engine value that leaves the choice to MimoX (`auto`, `auto:xray`).
bool isAutoChoice(String engine) => engine.startsWith('auto');

/// What a stored node offers the backends, as stored: its mihomo map before
/// the user's patch (null: mihomo cannot run it), that patch, its Xray
/// outbound (null: none), and the user's engine choice.
class NodeCapability {
  const NodeCapability({required this.id, required this.engine, this.mihomoSpec, this.userPatch, this.xray});
  final int id;
  final String engine;
  final ProxyMap? mihomoSpec;
  final ProxyMap? userPatch;
  final XrayOutbound? xray;
}

/// How a node runs (M2-ENG-01): on mihomo, on the Xray plugin, or nowhere.
sealed class EngineRun {
  const EngineRun();
}

class OnMihomo extends EngineRun {
  const OnMihomo();
}

class OnXray extends EngineRun {
  const OnXray(this.outbound);
  final XrayOutbound outbound;
}

class EngineBlocked extends EngineRun {
  const EngineBlocked(this.issue);
  final EngineIssue issue;
}

/// Where [c] runs. Joins its static capability (a mihomo spec; an Xray
/// outbound that matches the user's edits, [xrayForEdits]), the runtime
/// availability of the plugin ([xrayPlugin] false once the core reported it
/// missing) and the user's choice. Only the auto engines choose: `mihomo`
/// and `xray` run there or are refused, never moved to the other engine.
EngineRun decideEngine(
  NodeCapability c, {
  bool xrayPlugin = true,
  EngineIssueCode pluginIssue = EngineIssueCode.pluginMissing,
  String? pluginVersion,
}) {
  final xray = xrayForEdits(c);
  final mihomo = c.mihomoSpec != null;
  final usable = {if (mihomo) Backend.mihomo, if (xray != null && xrayPlugin) Backend.xray};
  EngineBlocked refused(Backend b, EngineIssueCode code,
          {EngineStage stage = EngineStage.static, String? field, String? resource}) =>
      EngineBlocked(EngineIssue(
          backend: b, stage: stage, code: code, nodeId: c.id, field: field, resource: resource, usable: usable));
  EngineRun onXray(XrayOutbound x) => xrayPlugin
      ? OnXray(x)
      : refused(Backend.xray, pluginIssue, stage: EngineStage.preflight, resource: pluginVersion);
  // Neither backend has anything to run, whatever the choice.
  if (!mihomo && xray == null) return refused(Backend.xray, EngineIssueCode.noRunnableBackend);
  switch (c.engine) {
    case 'mihomo':
      return mihomo ? const OnMihomo() : refused(Backend.mihomo, EngineIssueCode.engineUnsupported);
    case 'xray':
      return xray == null
          ? refused(Backend.xray, EngineIssueCode.engineUnsupported, field: _xrayRefusedField(c))
          : onXray(xray);
  }
  // auto, auto:xray (an unknown value prefers mihomo, as it always did).
  if (xray != null) {
    final prefersXray = switch (c.engine) {
      engineAutoXray => true,
      engineAuto => xrayPreferred(c.xray!),
      _ => false,
    };
    if (!mihomo) return onXray(xray);
    if (prefersXray && xrayPlugin) return OnXray(xray);
  }
  // Here mihomo can run it: without a mihomo map the node has an Xray
  // outbound and returned above.
  return const OnMihomo();
}

/// True when [c] is on the auto engine, currently runs on mihomo, and has a
/// usable Xray outbound to retry on (M2-1): reuses one decoded
/// [NodeCapability] instead of calling `canRunOnXray` and `runsOnXray` back
/// to back.
bool canRetryOnXray(NodeCapability c, {bool xrayPlugin = true}) {
  if (!xrayPlugin || c.engine != engineAuto) return false;
  if (c.mihomoSpec == null || c.xray == null) return false;
  if (xrayPreferred(c.xray!)) return false;
  return xrayForEdits(c) != null;
}

/// The outbound the plugin would run for [c] with the user's patch applied,
/// or null when Xray cannot run it as edited.
XrayOutbound? xrayForEdits(NodeCapability c) {
  final stored = c.xray, base = c.mihomoSpec;
  if (stored == null || base == null) return stored;
  final patch = c.userPatch;
  if (patch == null) return hasDialerProxy(base) ? null : stored;
  return xrayAfterEdit(base, mergePatch(base, patch), stored);
}

/// The fields of [c] that keep Xray from running it as edited (a front
/// proxy, or the edited keys Xray has no counterpart for); null when it
/// never had an Xray outbound. Field names only, never values.
String? _xrayRefusedField(NodeCapability c) {
  final base = c.mihomoSpec;
  if (c.xray == null || base == null) return null;
  final patch = c.userPatch;
  final edited = patch == null ? base : mergePatch(base, patch);
  if (hasDialerProxy(edited)) return 'dialer-proxy';
  final changed = [
    for (final k in {...base.keys, ...edited.keys})
      if (!_xrayNeutralKeys.contains(k) && canonicalJson(base[k]) != canonicalJson(edited[k])) k,
  ]..sort();
  return changed.isEmpty ? null : changed.join(', ');
}

/// Fields Xray has no counterpart for, so changing them keeps an outbound
/// that carries more than mihomo's map can (xhttp extra, ...).
const _xrayNeutralKeys = {'name', 'udp'};

/// The Xray outbound that matches [edited] (the node's mihomo map after the
/// user's change to [before]), or null when Xray cannot run it as edited —
/// mihomo runs it then. Never the old outbound for a changed node: the plugin
/// would run something other than what the user saved.
XrayOutbound? xrayAfterEdit(ProxyMap before, ProxyMap edited, XrayOutbound stored) {
  // A dialer-proxy chain only exists in mihomo.
  if (hasDialerProxy(edited)) return null;
  final changed = {
    for (final k in {...before.keys, ...edited.keys})
      if (canonicalJson(before[k]) != canonicalJson(edited[k])) k,
  }..removeAll(_xrayNeutralKeys);
  if (changed.isEmpty) return stored;
  final rebuilt = xrayOutboundFromMihomo(edited);
  if (rebuilt == null) return null;
  // Preserve Xray-only REALITY parameters (`spiderX`, `mldsa65Verify`) that
  // mihomo's map does not store, when the edited node keeps the same REALITY key.
  final oldReality = (stored['streamSettings'] as Map?)?['realitySettings'] as Map?;
  final newReality = (rebuilt['streamSettings'] as Map?)?['realitySettings'] as Map?;
  if (oldReality != null && newReality != null && oldReality['publicKey'] == newReality['publicKey']) {
    if (oldReality['spiderX'] != null && newReality['spiderX'] == null) {
      newReality['spiderX'] = oldReality['spiderX'];
    }
    if (oldReality['mldsa65Verify'] != null && newReality['mldsa65Verify'] == null) {
      newReality['mldsa65Verify'] = oldReality['mldsa65Verify'];
    }
  }
  return rebuilt;
}
