import 'dart:io';
import 'dart:math';

import '../domain/xray.dart';

/// Loopback socks ports and accounts for Xray nodes (SPEC §6.4: 127.0.0.1,
/// a random port and a random account per node).
///
/// Bindings are tracked per deployment (M2-3): the currently serving
/// deployment and the rollbackable previous deployment keep their ports and
/// credentials intact until superseded or released. New builds reuse only
/// bindings from the currently serving deployment (so re-applying an identical
/// config avoids restarting Xray) or pending candidate allocations, never from
/// a merely rollbackable deployment, and recycle older deployments once they
/// are neither serving nor rollbackable. Credentials stay inside this runtime
/// boundary.
class XrayPorts {
  XrayPorts({Random? random}) : _rnd = random ?? Random.secure();
  final Random _rnd;

  final _deployments = <int, Map<int, XrayEndpoint>>{};
  int? _servingId;
  int? _rollbackableId;
  final _pending = <int, XrayEndpoint>{};

  int? get servingDeploymentId => _servingId;
  int? get rollbackableDeploymentId => _rollbackableId;

  String _token(int bytes) =>
      List.generate(bytes, (_) => _rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  /// Endpoints for [nodeIds]; nodes in the serving deployment (or an in-flight
  /// pending allocation) keep their endpoints, while other nodes get a fresh
  /// free port and fresh credentials that do not collide with serving or
  /// rollbackable deployments.
  Future<Map<int, XrayEndpoint>> forNodes(Iterable<int> nodeIds) async {
    final out = <int, XrayEndpoint>{};
    final serving = _servingId == null ? null : _deployments[_servingId];
    final taken = <int>{
      for (final m in _deployments.values)
        for (final e in m.values) e.port,
      for (final e in _pending.values) e.port,
    };
    for (final id in nodeIds) {
      var e = serving?[id] ?? _pending[id];
      if (e == null) {
        int port;
        do {
          final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
          port = s.port;
          await s.close();
        } while (!taken.add(port));
        e = XrayEndpoint(port, 'mx${_token(4)}', _token(16));
        _pending[id] = e;
      }
      out[id] = e;
    }
    return out;
  }

  /// Commits [bindings] to deployment [rowId] as serving, retaining
  /// [previousRowId] (if tracked) as rollbackable and recycling any older
  /// deployments that are neither serving nor rollbackable.
  void commitDeployment(int rowId, Map<int, XrayEndpoint> bindings, {int? previousRowId}) {
    _deployments[rowId] = Map.unmodifiable(bindings);
    _servingId = rowId;
    _rollbackableId =
        previousRowId != null && previousRowId != rowId && _deployments.containsKey(previousRowId)
            ? previousRowId
            : null;
    for (final id in bindings.keys) {
      _pending.remove(id);
    }
    _gc();
  }

  /// Promotes a previously tracked deployment [rowId] back to serving after a
  /// successful rollback, recycling any superseded deployment bindings.
  void restoreDeployment(int rowId) {
    if (_deployments.containsKey(rowId)) {
      _servingId = rowId;
      _rollbackableId = null;
      _gc();
    } else {
      releaseDeployments();
    }
  }

  /// Discards pending candidate allocations for [nodeIds] after a dry run or a
  /// failed attempt without disturbing serving or rollbackable deployments.
  void discardCandidate(Iterable<int> nodeIds) {
    for (final id in nodeIds) {
      _pending.remove(id);
    }
  }

  /// Releases all deployment-owned bindings when no deployment is proven
  /// serving (core stopped, cold start failed, or rollback failed).
  void releaseDeployments() {
    _servingId = null;
    _rollbackableId = null;
    _deployments.clear();
  }

  /// Forgets every endpoint (backup restore, full reset).
  void reset() {
    releaseDeployments();
    _pending.clear();
  }

  void _gc() {
    _deployments.removeWhere((id, _) => id != _servingId && id != _rollbackableId);
  }

  /// The node whose endpoint uses [port], if any (candidate, serving, or
  /// rollbackable).
  int? nodeAt(int port) {
    for (final e in _pending.entries) {
      if (e.value.port == port) return e.key;
    }
    if (_servingId case final sid?) {
      for (final e in (_deployments[sid] ?? const <int, XrayEndpoint>{}).entries) {
        if (e.value.port == port) return e.key;
      }
    }
    if (_rollbackableId case final rid?) {
      for (final e in (_deployments[rid] ?? const <int, XrayEndpoint>{}).entries) {
        if (e.value.port == port) return e.key;
      }
    }
    return null;
  }
}
