import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:acra/app/update_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'private repository does not trigger anonymous GitHub Release checks',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final updates = UpdateController(prefs);

      expect(UpdateController.releaseChecksAvailable, isFalse);
      expect(await updates.check(), isNull);
      expect(updates.error, contains('GitHub Actions artifacts'));
      await updates.checkAfterConnect(1080);
      expect(updates.lastChecked, isNull);
    },
  );
}
