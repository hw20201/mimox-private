import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/theme.dart';
import 'package:mimox/ui/widgets.dart';

/// The frost amount the orb currently shows, read back from the tint alpha
/// (0 clear lens … 1 frosted); the overlay is gone at the end of the exit.
double _frost(WidgetTester t) {
  final f = find.byKey(const ValueKey('orb-frost'));
  if (f.evaluate().isEmpty) return 0;
  return t.widget<ColoredBox>(f).color.a / 0.42;
}

/// Pumps [steps] frames of 16 ms and returns the frost after each one.
Future<List<double>> _frames(WidgetTester t, int steps) async {
  final out = <double>[];
  for (var i = 0; i < steps; i++) {
    await t.pump(const Duration(milliseconds: 16));
    out.add(_frost(t));
  }
  return out;
}

double _maxStep(List<double> xs) {
  var worst = 0.0;
  for (var i = 1; i < xs.length; i++) {
    final d = (xs[i] - xs[i - 1]).abs();
    if (d > worst) worst = d;
  }
  return worst;
}

/// A 16 ms frame never moves the frost by more than this: the exit spreads 1
/// over 800 ms (0.02 a frame) and the entry eases out over 380 ms.
const _smooth = 0.06;

void main() {
  late ValueNotifier<bool> on;

  Future<void> pumpOrb(WidgetTester t) async {
    t.view.physicalSize = const Size(720, 1280);
    t.view.devicePixelRatio = 2;
    await t.pumpWidget(MaterialApp(
      theme: buildMimoTheme(Brightness.dark, space: true),
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder<bool>(
            valueListenable: on,
            builder: (context, value, _) => PowerOrb(
              glass: true,
              size: 144,
              on: value,
              busy: false,
              onTap: () => on.value = !on.value,
            ),
          ),
        ),
      ),
    ));
    await t.pump(const Duration(milliseconds: 500));
  }

  testWidgets('the clearing run falls without a jump', (t) async {
    on = ValueNotifier(true);
    await pumpOrb(t);
    expect(_frost(t), closeTo(1, 0.001));
    on.value = false;
    await t.pump(const Duration(milliseconds: 16));
    final xs = [_frost(t), ...await _frames(t, 60)];
    expect(xs.last, 0, reason: 'the exit ends fully clear');
    expect(_maxStep(xs), lessThan(_smooth));
    for (var i = 1; i < xs.length; i++) {
      expect(xs[i], lessThanOrEqualTo(xs[i - 1] + 0.001),
          reason: 'frame $i rose while clearing');
    }
  });

  testWidgets('a reversal mid-exit carries on from the shown frost', (t) async {
    on = ValueNotifier(true);
    await pumpOrb(t);
    on.value = false;
    await t.pump(const Duration(milliseconds: 16));
    final out = <double>[_frost(t), ...await _frames(t, 12)];
    // Turn it back on a fifth of a second into the exit.
    on.value = true;
    await t.pump(const Duration(milliseconds: 16));
    out.add(_frost(t));
    out.addAll(await _frames(t, 40));
    expect(_maxStep(out), lessThan(_smooth));
    expect(out.last, closeTo(1, 0.001), reason: 'it settles frosted');
  });

  testWidgets('rapid toggles stay continuous and end where they are told',
      (t) async {
    on = ValueNotifier(true);
    await pumpOrb(t);
    final out = <double>[_frost(t)];
    for (final flip in [false, true, false, true, false]) {
      on.value = flip;
      await t.pump(const Duration(milliseconds: 16));
      out.add(_frost(t));
      out.addAll(await _frames(t, 5));
    }
    out.addAll(await _frames(t, 60));
    expect(_maxStep(out), lessThan(_smooth));
    expect(out.last, 0);
  });
}
