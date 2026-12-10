import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/ui/earth/globe.dart';

({double x, double y, double z}) _uncachedSun(DateTime t) {
  final u = t.toUtc();
  final doy = u.difference(DateTime.utc(u.year)).inHours / 24.0;
  final decl =
      -23.44 * math.cos(2 * math.pi / 365 * (doy + 10)) * math.pi / 180;
  final hours = u.hour + u.minute / 60 + u.second / 3600;
  final lon = -(hours - 12) * 15 * math.pi / 180;
  return (
    x: math.cos(decl) * math.sin(lon),
    y: math.sin(decl),
    z: math.cos(decl) * math.cos(lon),
  );
}

void main() {
  test('sun cache preserves whole UTC second behavior across boundaries', () {
    final instants = [
      DateTime.utc(2026, 12, 10, 7, 59, 59, 999, 999),
      DateTime.utc(2026, 12, 10, 8),
      DateTime.utc(2026, 12, 31, 23, 59, 59, 999, 999),
      DateTime.utc(2027),
      DateTime.utc(1969, 12, 31, 23, 59, 59, 999, 999),
      DateTime.utc(1970),
    ];
    for (final instant in instants) {
      expect(sunVector(instant), _uncachedSun(instant));
      final withinSecond = instant.subtract(
        Duration(
          microseconds: instant.microsecond + instant.millisecond * 1000,
        ),
      );
      expect(sunVector(withinSecond), _uncachedSun(withinSecond));
      expect(sunVector(instant.toLocal()), _uncachedSun(instant));
    }
    expect(sunVector(instants[0]), isNot(sunVector(instants[1])));
    expect(sunVector(instants[2]), isNot(sunVector(instants[3])));
    // Looking backwards must invalidate the one-entry cache as well.
    expect(sunVector(instants[0]), _uncachedSun(instants[0]));
  });
}
