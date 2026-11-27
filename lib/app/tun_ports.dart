import 'dart:io';
import 'dart:math';

import '../domain/tun_plan.dart';

/// Loopback ports and one random account for the desktop TUN's listeners
/// in the user's core (M5). Stable for the life of the app: re-applying with
/// the same groups gives the same listeners, so the service config does not
/// change either.
class TunPorts {
  TunPorts({Random? random}) : _rnd = random ?? Random.secure();
  final Random _rnd;
  int? _main;
  final _byGroup = <String, int>{};
  late final String user = 'mx${_token(5)}';
  late final String pass = _token(16);

  String _token(int bytes) => List.generate(bytes, (_) => _rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  Future<int> _free(Set<int> taken) async {
    int port;
    do {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      port = s.port;
      await s.close();
    } while (!taken.add(port));
    return port;
  }

  Future<TunPlan> plan(Set<String> groups) async {
    final taken = {?_main, ..._byGroup.values};
    _main ??= await _free(taken);
    final ports = <String, int>{};
    for (final g in groups) {
      ports[g] = _byGroup[g] ??= await _free(taken);
    }
    return TunPlan(corePort: _main!, user: user, pass: pass, groupPorts: ports);
  }

  /// After a failed start: a port may have been taken since.
  void reset() {
    _main = null;
    _byGroup.clear();
  }
}
