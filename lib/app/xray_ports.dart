import 'dart:io';
import 'dart:math';

import '../domain/xray.dart';

/// Loopback socks ports and accounts for Xray nodes (SPEC §6.4: 127.0.0.1,
/// a random port and a random account per node).
///
/// A node keeps its endpoint for the life of the app, so re-applying the
/// same nodes gives the same plugin config and the core leaves the running
/// Xray process alone.
class XrayPorts {
  XrayPorts({Random? random}) : _rnd = random ?? Random.secure();
  final Random _rnd;
  final _byNode = <int, XrayEndpoint>{};

  String _token(int bytes) => List.generate(bytes, (_) => _rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  /// Endpoints for [nodeIds]; new ones get a port the OS reports free.
  Future<Map<int, XrayEndpoint>> forNodes(Iterable<int> nodeIds) async {
    final out = <int, XrayEndpoint>{};
    final taken = {for (final e in _byNode.values) e.port};
    for (final id in nodeIds) {
      var e = _byNode[id];
      if (e == null) {
        int port;
        do {
          final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
          port = s.port;
          await s.close();
        } while (!taken.add(port));
        e = XrayEndpoint(port, 'mx${_token(4)}', _token(16));
        _byNode[id] = e;
      }
      out[id] = e;
    }
    return out;
  }

  /// Forgets every endpoint (after a failed start: a port may have been
  /// taken by another program since).
  void reset() => _byNode.clear();

  /// The node whose endpoint uses [port], if any.
  int? nodeAt(int port) => _byNode.entries.where((e) => e.value.port == port).firstOrNull?.key;
}
