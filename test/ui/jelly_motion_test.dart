import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:acra/ui/jelly_motion.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _surfaceKey = ValueKey('jelly-surface');

Future<void> _pumpJelly(
  WidgetTester tester, {
  bool enabled = true,
  bool reduceMotion = false,
  double maxOffset = 12,
  double maxStretch = 0.14,
  VoidCallback? onTap,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: Scaffold(
        body: Center(
          child: JellyMotion(
            enabled: enabled,
            maxOffset: maxOffset,
            maxStretch: maxStretch,
            child: prism.PressRegion(
              onTap: onTap,
              child: Container(
                key: _surfaceKey,
                width: 120,
                height: 80,
                color: Colors.blue,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Offset _center(WidgetTester tester) =>
    tester.getCenter(find.byKey(_surfaceKey));

// Measure painted geometry, rather than depending on the motion's private state.
double _stretchAlong(WidgetTester tester, Offset direction) {
  final box = tester.renderObject<RenderBox>(find.byKey(_surfaceKey));
  final center = box.size.center(Offset.zero);
  return (box.localToGlobal(center + direction) - box.localToGlobal(center))
          .distance /
      direction.distance;
}

void main() {
  testWidgets('a drag yields within its limit and stretches along the pull', (
    tester,
  ) async {
    for (final direction in [
      const Offset(1, 0),
      const Offset(0, 1),
      const Offset(1, 1),
    ]) {
      await _pumpJelly(tester, maxOffset: 9);
      await tester.pumpAndSettle();
      final resting = _center(tester);
      final gesture = await tester.startGesture(resting);
      await gesture.moveBy(direction * 80);
      await tester.pump();

      final offset = _center(tester) - resting;
      expect(offset.distance, greaterThan(1));
      expect(offset.distance, lessThanOrEqualTo(9));
      expect(
        offset.dx * direction.dy - offset.dy * direction.dx,
        closeTo(0, 0.01),
      );
      expect(_stretchAlong(tester, direction), greaterThan(1));
      expect(
        _stretchAlong(tester, Offset(-direction.dy, direction.dx)),
        lessThan(1),
      );

      await gesture.moveBy(direction * 500);
      await tester.pump();
      expect((_center(tester) - resting).distance, lessThanOrEqualTo(9));
      await gesture.up();
      await tester.pumpAndSettle();
      expect((_center(tester) - resting).distance, lessThan(0.01));
    }
  });

  testWidgets('a subtle configuration caps home stretch at 2.5 percent', (
    tester,
  ) async {
    await _pumpJelly(tester, maxOffset: 4, maxStretch: 0.025);
    final resting = _center(tester);
    final gesture = await tester.startGesture(resting);
    await gesture.moveBy(const Offset(120, 0));
    await tester.pump();
    expect((_center(tester) - resting).distance, lessThanOrEqualTo(4));
    expect(
      _stretchAlong(tester, const Offset(1, 0)),
      lessThanOrEqualTo(1.0251),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_stretchAlong(tester, const Offset(1, 0)), closeTo(1, 0.001));
  });

  testWidgets('release crosses home once and settles with no idle ticker', (
    tester,
  ) async {
    await _pumpJelly(tester);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
    final resting = _center(tester);
    final gesture = await tester.startGesture(resting);
    await gesture.moveBy(const Offset(90, 0));
    await tester.pump();
    expect(_center(tester).dx, greaterThan(resting.dx));
    await gesture.up();
    await tester.pump();

    var crossedHome = false;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (_center(tester).dx < resting.dx - 0.05) crossedHome = true;
    }
    expect(
      crossedHome,
      isTrue,
      reason: 'release must visibly spring past rest',
    );
    await tester.pumpAndSettle();
    expect((_center(tester) - resting).distance, lessThan(0.01));
    expect(_stretchAlong(tester, const Offset(1, 0)), closeTo(1, 0.001));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('drag and cancellation never activate an inner PressRegion', (
    tester,
  ) async {
    var taps = 0;
    await _pumpJelly(tester, onTap: () => taps++);
    final resting = _center(tester);
    for (final cancel in [false, true]) {
      final gesture = await tester.startGesture(resting);
      await gesture.moveBy(const Offset(75, 35));
      await tester.pump();
      expect((_center(tester) - resting).distance, greaterThan(1));
      if (cancel) {
        await gesture.cancel();
      } else {
        await gesture.up();
      }
      await tester.pumpAndSettle();
      expect(taps, 0);
      expect((_center(tester) - resting).distance, lessThan(0.01));
    }
    await tester.tapAt(resting);
    await tester.pumpAndSettle();
    expect(taps, 1, reason: 'an ordinary tap still belongs to the child');
  });

  testWidgets('re-grabbing a spring starts at its displayed position', (
    tester,
  ) async {
    await _pumpJelly(tester);
    final resting = _center(tester);
    final first = await tester.startGesture(resting);
    await first.moveBy(const Offset(90, 0));
    await tester.pump();
    await first.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final returning = _center(tester);
    expect(returning.dx, greaterThan(resting.dx));

    final second = await tester.startGesture(returning);
    await tester.pump(const Duration(milliseconds: 80));
    expect((_center(tester) - returning).distance, lessThan(0.01));
    await second.moveBy(const Offset(-60, 0));
    await tester.pump();
    expect(_center(tester).dx, lessThan(returning.dx));
    await second.cancel();
    await tester.pumpAndSettle();
    expect((_center(tester) - resting).distance, lessThan(0.01));
  });

  testWidgets('disabling a held or returning surface stops and resets motion', (
    tester,
  ) async {
    for (final releaseFirst in [false, true]) {
      await _pumpJelly(tester);
      final resting = _center(tester);
      final gesture = await tester.startGesture(resting);
      await gesture.moveBy(const Offset(85, 0));
      await tester.pump();
      expect((_center(tester) - resting).distance, greaterThan(1));
      if (releaseFirst) {
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 64));
      }
      await _pumpJelly(tester, enabled: false);
      if (!releaseFirst) await gesture.cancel();
      await tester.pumpAndSettle();
      expect((_center(tester) - resting).distance, lessThan(0.01));
      expect(tester.binding.transientCallbackCount, 0);
    }
  });

  testWidgets('reduced motion keeps drag arbitration without visible motion', (
    tester,
  ) async {
    var taps = 0;
    await _pumpJelly(tester, reduceMotion: true, onTap: () => taps++);
    final resting = _center(tester);
    final gesture = await tester.startGesture(resting);
    await gesture.moveBy(const Offset(90, 0));
    await tester.pump();
    expect((_center(tester) - resting).distance, lessThan(0.01));
    expect(_stretchAlong(tester, const Offset(1, 0)), closeTo(1, 0.001));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps, 0);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.tapAt(resting);
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets(
    'enabling reduced motion during a spring returns home immediately',
    (tester) async {
      await _pumpJelly(tester);
      final resting = _center(tester);
      final gesture = await tester.startGesture(resting);
      await gesture.moveBy(const Offset(90, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      expect((_center(tester) - resting).distance, greaterThan(1));

      await _pumpJelly(tester, reduceMotion: true);
      await tester.pumpAndSettle();
      expect((_center(tester) - resting).distance, lessThan(0.01));
      expect(tester.binding.transientCallbackCount, 0);
    },
  );
}
