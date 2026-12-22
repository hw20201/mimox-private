import 'package:flutter_test/flutter_test.dart';
import 'package:acra/app/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'new TUN MTU values accept both limits and reject values outside them',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings(prefs);

      await settings.setTunMtu(1280);
      expect(settings.tunMtu, 1280);
      await settings.setTunMtu(9000);
      expect(settings.tunMtu, 9000);
      expect(() => settings.setTunMtu(1279), throwsArgumentError);
      expect(() => settings.setTunMtu(9001), throwsArgumentError);
      expect(settings.tunMtu, 9000);
    },
  );

  test(
    'legacy out-of-range or malformed values normalize durably to 1500',
    () async {
      for (final legacy in <Object>[1279, 9001, 'not-an-integer']) {
        SharedPreferences.setMockInitialValues({'tun.mtu': legacy});
        final prefs = await SharedPreferences.getInstance();
        final settings = AppSettings(prefs);
        expect(settings.tunMtu, 1500);
        await settings.normalizeLegacyTunMtu();
        expect(prefs.getInt('tun.mtu'), 1500);
      }
    },
  );

  test(
    'backup import normalizes an invalid historical MTU before storing',
    () async {
      SharedPreferences.setMockInitialValues({'tun.mtu': 1280});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings(prefs);
      await settings.import({'tun.mtu': 9001});
      expect(settings.tunMtu, 1500);
      expect(prefs.getInt('tun.mtu'), 1500);
    },
  );
}
