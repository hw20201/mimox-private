import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/app/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// AppSettings is owned by AppState, not by the provider: disposing a
/// container must leave it usable, or the next container throws
/// "A AppSettings was used after being disposed" (ProviderException).
void main() {
  test('settingsProvider does not dispose the notifier AppState owns', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings(prefs);

    final first = ProviderContainer(overrides: [
      settingsProvider.overrideWith((ref) => settings),
    ]);
    expect(first.read(settingsProvider), same(settings));
    first.dispose();

    final second = ProviderContainer(overrides: [
      settingsProvider.overrideWith((ref) => settings),
    ]);
    expect(() => second.read(settingsProvider), returnsNormally);
    // Still a live notifier, not a disposed one (addListener asserts).
    void listener() {}
    expect(() => settings.addListener(listener), returnsNormally);
    settings.removeListener(listener);
    second.dispose();
  });
}
