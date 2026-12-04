// M2-ENG-01 fakes and samples shared by the engine tests (data contract
// DATA-05): a core whose check knows whether the Xray plugin is installed,
// and nodes for each engine capability.
import 'dart:convert';

import 'package:drift/drift.dart' show OrderingTerm;
import 'package:mimox/core_bridge/mihomo_api.dart' show ControllerEndpoint;
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/engine_policy.dart';
import 'package:mimox/domain/clash_profile.dart' show tryLoadYamlMap;
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:mimox/domain/xray.dart';

import 'm1_fakes.dart';

/// [ScriptedCore] whose check knows whether the Xray plugin is installed.
class PluginCore extends ScriptedCore {
  PluginCore(super.mihomo);
  bool plugin = true;
  final checked = <String>[];

  /// What the check answers for a config with Xray nodes (the plugin there).
  String? xrayCheck;

  /// Optional override returned for [xrayPluginProbe] (e.g. M2-5 version
  /// handshake answers `[plugin_incompatible 1.8.24]` or `[plugin_version_unknown]`).
  String? pluginProbeAnswer;

  @override
  Future<String?> validate(String configYaml) async {
    checked.add(configYaml);
    if (configYaml == xrayPluginProbe && pluginProbeAnswer != null) {
      return pluginProbeAnswer;
    }
    if (!plugin && configYaml.contains(xrayPluginKey)) {
      return '[plugin_missing] xray plugin: xray plugin is not installed';
    }
    return configYaml.contains(xrayPluginKey) && configYaml != xrayPluginProbe ? xrayCheck : null;
  }

  /// Real script calls (the shadow replays, never calls).
  int scriptRuns = 0;

  /// What a script does besides adding its rule: changes the config it
  /// returns (an override that edits, renames or removes proxies).
  void Function(Map<String, Object?> config)? scriptEdits;

  /// The next this many reloads are refused (restores included).
  int failReloads = 0;
  int _refused = 0;

  /// Armed: once the next config with Xray nodes (one containing
  /// [failAttachOn]) is loaded, the controller lookup after the applier's
  /// own (AppState attaching to the deployment the applier committed)
  /// fails, and [failReloads] becomes [thenFailReloads].
  bool failAttach = false;
  String failAttachOn = xrayPluginKey;
  int thenFailReloads = 0;

  /// The armed lookup finds no controller instead of failing.
  bool noEndpoint = false;
  int _lookups = -1;

  /// Once: the next reload waits for it (a switch held inside the core).
  Future<void> Function()? beforeReload;

  /// Every config a reload loaded, in order.
  final reloaded = <String>[];

  @override
  Future<String?> reload(String configYaml) async {
    if (beforeReload case final hold?) {
      beforeReload = null;
      await hold();
    }
    if (failReloads == 0) {
      final err = await super.reload(configYaml);
      if (err == null) reloaded.add(configYaml);
      if (err == null && failAttach && configYaml.contains(failAttachOn)) {
        failAttach = false;
        _lookups = 0;
      }
      return err;
    }
    failReloads--;
    return 'injected: reload ${++_refused} refused';
  }

  @override
  Future<ControllerEndpoint?> endpoint() async {
    if (_lookups >= 0 && ++_lookups == 2) {
      _lookups = -1;
      failReloads = thenFailReloads;
      if (noEndpoint) return null;
      throw StateError('injected: attaching to the committed deployment failed');
    }
    return super.endpoint();
  }

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async {
    if (request['method'] != 'script') return super.call(request);
    scriptRuns++;
    final cfg = Map<String, Object?>.from(jsonDecode(jsonEncode(request['config'])) as Map);
    final out = {
      ...cfg,
      'rules': ['DOMAIN,script.example.com,DIRECT', ...(cfg['rules'] as List)],
    };
    scriptEdits?.call(out);
    return {
      'config': out,
      'logs': ['run $scriptRuns'],
    };
  }
}

const trojanTcp = 'trojan://pw@m.example.com:443?sni=m.example.com&type=tcp#M-trojan';
const vlessXhttp =
    'vless://b831381d-6324-4d53-ad4f-8cda48b30811@x.example.com:443?encryption=none&security=tls&sni=x.example.com&type=xhttp&path=%2Fx&mode=auto#X-xhttp';
const vlessKcp = 'vless://b831381d-6324-4d53-ad4f-8cda48b30811@k.example.com:2053?encryption=none&type=kcp#K-kcp';
const realityTcp =
    'vless://b831381d-6324-4d53-ad4f-8cda48b30811@r.example.com:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=6ba85179e30d4fc2&type=tcp#R-reality';

/// A node both engines can run, as an import stores it.
NodeInput dual(String link, {String engine = engineAuto}) =>
    NodeInput(parseShareLink(link), xray: xrayOutboundFromLink(link), engine: engine);

/// A node only Xray runs (mihomo has no mKCP): no mihomo spec.
NodeInput xrayOnly(String link, {String engine = engineAuto}) {
  final out = xrayOutboundFromLink(link);
  return NodeInput(
    xraySummary(out, name: 'K-kcp'),
    xray: out,
    xrayOnly: true,
    engine: engine,
  );
}

/// A node only mihomo runs (MimoX never puts socks5 on Xray).
NodeInput mihomoOnly() => NodeInput({'name': 'M-socks', 'type': 'socks5', 'server': 's.example.com', 'port': 1080});

Map<String, Object?> configOf(String yaml) => Map<String, Object?>.from(tryLoadYamlMap(yaml)!);

List<String> proxyNames(String yaml) => [for (final p in (configOf(yaml)['proxies'] as List)) '${(p as Map)['name']}'];

Map<String, Object?> proxyNamed(String yaml, String name) =>
    Map<String, Object?>.from((configOf(yaml)['proxies'] as List).cast<Map>().singleWhere((p) => p['name'] == name));

/// Everything in the catalog a failed attempt must leave as it was.
Future<String> catalogSnapshot(AppDb db) async => jsonEncode({
  'nodes': [
    for (final n in await (db.select(db.nodes)..orderBy([(n) => OrderingTerm.asc(n.id)])).get())
      [n.id, n.engine, n.mihomoSpec, n.xrayOutbound, n.userPatch, n.sortOrder],
  ],
  'selections': [for (final s in await db.select(db.selections).get()) s.toJson()],
  'picks': [for (final p in await db.select(db.libraryPicks).get()) p.toJson()],
});
