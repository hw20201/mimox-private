import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/theme.dart';
import 'package:mimox/ui/widgets.dart';

const _orbSize = 144.0;
const _discRadius = _orbSize * 0.35;

Future<void> _pumpOrb(
  WidgetTester tester, {
  required bool glass,
  required bool on,
  bool busy = false,
  VoidCallback? onTap,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildMimoTheme(Brightness.dark, space: true),
      home: Scaffold(
        body: Center(
          child: PowerOrb(
            size: _orbSize,
            glass: glass,
            on: on,
            busy: busy,
            onTap: onTap,
          ),
        ),
      ),
    ),
  );
}

void main() {
  for (final glass in [true, false]) {
    for (final on in [false, true]) {
      testWidgets(
        '${glass ? 'glass' : 'solid'} ${on ? 'on' : 'off'} orb accepts taps around the visible rim',
        (tester) async {
          var taps = 0;
          await _pumpOrb(tester, glass: glass, on: on, onTap: () => taps++);
          final center = tester.getCenter(find.byType(PowerOrb));
          // Stay two logical pixels inside the painted disc, well outside the
          // central power icon. Include the four diagonal edges too.
          for (var i = 0; i < 8; i++) {
            final angle = i * math.pi / 4;
            final offset =
                Offset(math.cos(angle), math.sin(angle)) * (_discRadius - 2);
            await tester.tapAt(center + offset);
            await tester.pumpAndSettle();
            expect(taps, i + 1, reason: 'rim tap $i must activate once');
          }
        },
      );
    }
  }

  testWidgets('glass orb keeps the surrounding space and corners inactive', (
    tester,
  ) async {
    var taps = 0;
    await _pumpOrb(tester, glass: true, on: false, onTap: () => taps++);
    final center = tester.getCenter(find.byType(PowerOrb));
    final corner = _discRadius - 2;
    for (final offset in [
      Offset(_discRadius + 2, 0),
      Offset(-_discRadius - 2, 0),
      Offset(0, _discRadius + 2),
      Offset(0, -_discRadius - 2),
      Offset(corner, corner),
      Offset(-corner, corner),
      Offset(corner, -corner),
      Offset(-corner, -corner),
    ]) {
      await tester.tapAt(center + offset);
      await tester.pumpAndSettle();
    }
    expect(taps, 0);

    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(taps, 1, reason: 'the existing central activation still works');
  });

  for (final busy in [false, true]) {
    testWidgets(
      'glass orb stays disabled when its busy=$busy caller disables it',
      (tester) async {
        var taps = 0;
        await _pumpOrb(tester, glass: true, on: false, onTap: () => taps++);
        await _pumpOrb(tester, glass: true, on: false, busy: busy);
        final center = tester.getCenter(find.byType(PowerOrb));
        for (final offset in [Offset.zero, Offset(_discRadius - 2, 0)]) {
          await tester.tapAt(center + offset);
          await tester.pumpAndSettle();
        }
        expect(
          taps,
          0,
          reason: 'a disabled orb must not retain the old callback',
        );
      },
    );
  }
}
