import 'dart:math' as math;
import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:acra/l10n/l10n.dart';
import 'package:acra/ui/theme.dart';
import 'package:acra/ui/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _orbSize = 144.0;
const _discRadius = _orbSize * 0.35;

Future<void> _pumpOrb(
  WidgetTester tester, {
  required bool glass,
  required bool on,
  bool busy = false,
  bool reduceMotion = false,
  VoidCallback? onTap,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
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
          // Busy deliberately keeps its small in-button indicator animating.
          await tester.pump(const Duration(milliseconds: 300));
        }
        expect(
          taps,
          0,
          reason: 'a disabled orb must not retain the old callback',
        );
      },
    );
  }

  testWidgets('press feedback is subtle and release has a bounded bounce', (
    tester,
  ) async {
    await _pumpOrb(tester, glass: true, on: false, onTap: () {});
    final icon = find.byIcon(Icons.power_settings_new_rounded);
    final restingWidth = tester.getRect(icon).width;
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PowerOrb)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final pressedScale = tester.getRect(icon).width / restingWidth;
    expect(pressedScale, closeTo(0.985, 0.002));

    await gesture.up();
    var peakScale = 1.0;
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      peakScale = math.max(
        peakScale,
        tester.getRect(icon).width / restingWidth,
      );
    }
    expect(peakScale, greaterThan(1));
    expect(peakScale, lessThanOrEqualTo(1.005));
    await tester.pumpAndSettle();
    expect(tester.getRect(icon).width / restingWidth, closeTo(1, 0.001));
    expect(tester.binding.transientCallbackCount, 0);
  });

  for (final glass in [true, false]) {
    testWidgets(
      '${glass ? 'glass' : 'solid'} drag release and cancellation never activate the orb',
      (tester) async {
        var taps = 0;
        await _pumpOrb(tester, glass: glass, on: false, onTap: () => taps++);
        final resting = tester.getCenter(find.byType(PowerOrb));
        final icon = find.byIcon(Icons.power_settings_new_rounded);
        for (final cancel in [false, true]) {
          final gesture = await tester.startGesture(resting);
          await gesture.moveBy(const Offset(80, 30));
          await tester.pump();
          final offset = tester.getCenter(icon) - resting;
          expect(offset.distance, greaterThan(1));
          expect(offset.distance, lessThanOrEqualTo(4));
          if (cancel) {
            await gesture.cancel();
          } else {
            await gesture.up();
          }
          await tester.pumpAndSettle();
          expect(taps, 0);
          expect((tester.getCenter(icon) - resting).distance, lessThan(0.01));
        }
        await tester.tapAt(resting);
        await tester.pumpAndSettle();
        expect(taps, 1, reason: 'the next deliberate tap still connects once');
      },
    );

    testWidgets(
      '${glass ? 'glass' : 'solid'} busy orb shows in-button progress and blocks a non-null callback',
      (tester) async {
        var taps = 0;
        for (final on in [false, true]) {
          await _pumpOrb(
            tester,
            glass: glass,
            on: on,
            busy: true,
            onTap: () => taps++,
          );
          expect(find.byType(prism.ActivityIndicator), findsOneWidget);
          expect(find.byIcon(Icons.power_settings_new_rounded), findsNothing);
          final center = tester.getCenter(find.byType(PowerOrb));
          await tester.tapAt(center + const Offset(_discRadius - 2, 0));
          final gesture = await tester.startGesture(center);
          await gesture.moveBy(const Offset(90, 0));
          await tester.pump(const Duration(milliseconds: 32));
          expect(
            (tester.getCenter(find.byType(prism.ActivityIndicator)) - center)
                .distance,
            lessThan(0.01),
          );
          await gesture.up();
          await tester.pump(const Duration(milliseconds: 300));
          expect(taps, 0);
        }
        await _pumpOrb(tester, glass: glass, on: true, onTap: () => taps++);
        await tester.pumpAndSettle();
        expect(find.byType(prism.ActivityIndicator), findsNothing);
        await tester.tap(find.byType(PowerOrb));
        await tester.pumpAndSettle();
        expect(taps, 1, reason: 'leaving busy restores the original action');
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }

  testWidgets(
    'dragging from a circular corner cannot pull or activate the orb',
    (tester) async {
      var taps = 0;
      await _pumpOrb(tester, glass: true, on: false, onTap: () => taps++);
      final center = tester.getCenter(find.byType(PowerOrb));
      final gesture = await tester.startGesture(
        center + const Offset(_discRadius - 2, _discRadius - 2),
      );
      await gesture.moveBy(const Offset(70, 0));
      await tester.pump();
      expect(
        (tester.getCenter(find.byIcon(Icons.power_settings_new_rounded)) -
                center)
            .distance,
        lessThan(0.01),
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(taps, 0);
    },
  );

  testWidgets('busy arriving during a press prevents a late activation', (
    tester,
  ) async {
    var taps = 0;
    await _pumpOrb(tester, glass: true, on: false, onTap: () => taps++);
    final center = tester.getCenter(find.byType(PowerOrb));
    final gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 120));
    await _pumpOrb(
      tester,
      glass: true,
      on: false,
      busy: true,
      onTap: () => taps++,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(taps, 0);
    expect(find.byType(prism.ActivityIndicator), findsOneWidget);
  });

  testWidgets(
    'one labelled button exposes state and disables its busy action',
    (tester) async {
      final wasEnglish = L10n.english;
      addTearDown(() => L10n.english = wasEnglish);
      L10n.english = true;
      var taps = 0;
      final controls = find.semantics.byPredicate((node) {
        return !node.isMergedIntoParent &&
            node.getSemanticsData().flagsCollection.isButton;
      });
      for (final on in [false, true]) {
        await _pumpOrb(tester, glass: true, on: on, onTap: () => taps++);
        await tester.pumpAndSettle();
        expect(controls.evaluate(), hasLength(1));
        final data = controls.evaluate().single.getSemanticsData();
        expect(data.label, on ? tr('断开') : tr('连接'));
        expect(data.value, on ? tr('已连接') : tr('未连接'));
        expect(
          data.flagsCollection.isToggled,
          on ? Tristate.isTrue : Tristate.isFalse,
        );
        expect(data.flagsCollection.isEnabled, Tristate.isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        tester.semantics.tap(controls);
        await tester.pumpAndSettle();
        expect(taps, on ? 2 : 1);

        await _pumpOrb(
          tester,
          glass: true,
          on: on,
          busy: true,
          onTap: () => taps++,
        );
        expect(controls.evaluate(), hasLength(1));
        final busy = controls.evaluate().single.getSemanticsData();
        expect(busy.value, tr('正在处理…'));
        expect(busy.flagsCollection.isEnabled, Tristate.isFalse);
        expect(busy.hasAction(SemanticsAction.tap), isFalse);
      }
    },
  );

  testWidgets(
    'keyboard activation remains available and is blocked while busy',
    (tester) async {
      var taps = 0;
      await _pumpOrb(tester, glass: true, on: false, onTap: () => taps++);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(taps, 1);
      await _pumpOrb(
        tester,
        glass: true,
        on: false,
        busy: true,
        onTap: () => taps++,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(taps, 1);
    },
  );

  testWidgets(
    'reduced motion removes drag and frost runs but keeps tap safety',
    (tester) async {
      var taps = 0;
      await _pumpOrb(
        tester,
        glass: true,
        on: false,
        reduceMotion: true,
        onTap: () => taps++,
      );
      final center = tester.getCenter(find.byType(PowerOrb));
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(80, 0));
      await tester.pump();
      expect(
        (tester.getCenter(find.byIcon(Icons.power_settings_new_rounded)) -
                center)
            .distance,
        lessThan(0.01),
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(taps, 0);

      await _pumpOrb(
        tester,
        glass: true,
        on: true,
        reduceMotion: true,
        onTap: () => taps++,
      );
      final frost = find.byKey(const ValueKey('orb-frost'));
      expect(tester.widget<ColoredBox>(frost).color.a, closeTo(0.42, 0.001));
      await _pumpOrb(
        tester,
        glass: true,
        on: false,
        reduceMotion: true,
        onTap: () => taps++,
      );
      expect(frost, findsNothing);
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(taps, 1);
      expect(tester.binding.transientCallbackCount, 0);

      await _pumpOrb(
        tester,
        glass: true,
        on: false,
        busy: true,
        reduceMotion: true,
      );
      await tester.pumpAndSettle();
      expect(find.byType(prism.ActivityIndicator), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );
}
