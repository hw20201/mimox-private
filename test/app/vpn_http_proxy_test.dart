import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The VPN's HTTP proxy is pinned to the mixed port when the VPN is built, and
/// `VpnService.setHttpProxy` cannot carry credentials. Both rules live here so
/// the UI and the Android start request agree on the port.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppSettings> settings([Map<String, Object> values = const {}]) async {
    SharedPreferences.setMockInitialValues(values);
    return AppSettings(await SharedPreferences.getInstance());
  }

  test('proxy port follows the mixed port while it is open', () async {
    final s = await settings({'net.mixedPort': 18624, 'vpn.httpProxy': true});
    expect(s.mixedPortHasAuth, isFalse);
    expect(s.vpnHttpProxyPort, 18624);
  });

  test('no proxy port while the toggle is off', () async {
    final s = await settings({'net.mixedPort': 18624});
    expect(s.vpnHttpProxyPort, 0);
  });

  test('authenticated mixed port is not attached as the system proxy', () async {
    final s = await settings({
      'net.mixedPort': 18624,
      'vpn.httpProxy': true,
      'net.allowLan': true,
      'net.lanUser': 'mimo',
      'net.lanPassword': 'secret',
    });
    expect(s.mixedPortHasAuth, isTrue);
    expect(s.vpnHttpProxyPort, 0);
  });

  test('credentials are ignored while allow-lan is off', () async {
    final s = await settings({
      'net.mixedPort': 18624,
      'vpn.httpProxy': true,
      'net.lanUser': 'mimo',
      'net.lanPassword': 'secret',
    });
    expect(s.mixedPortHasAuth, isFalse);
    expect(s.vpnHttpProxyPort, 18624);
  });
}
