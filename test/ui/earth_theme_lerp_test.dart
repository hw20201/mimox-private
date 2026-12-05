import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/theme.dart';

/// The shell animates between the page theme and the earth chrome theme; the
/// two must be interpolable or every switch between the home and another page
/// flashes a "Failed to interpolate TextStyles" error in a debug build.
void main() {
  test('the earth chrome theme interpolates with the page theme', () {
    for (final brightness in Brightness.values) {
      final base = buildMimoTheme(brightness);
      // What Theme.of() hands widgets: the theme localized by MaterialApp.
      final page = ThemeData.localize(base, base.typography.geometryThemeFor(ScriptCategory.englishLike));
      final earth = earthChromeTheme(page);
      expect(() => ThemeData.lerp(earth, page, 0.5), returnsNormally);
      expect(() => ThemeData.lerp(page, earth, 0.5), returnsNormally);
    }
  });
}
