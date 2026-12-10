import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_tiles.dart';
import 'package:mimox/ui/theme.dart';

Widget _host(Widget child, {Brightness brightness = Brightness.dark}) =>
    MaterialApp(
      theme: buildMimoTheme(brightness, space: brightness == Brightness.dark),
      home: Scaffold(
        body: PrismBridge(
          child: Center(child: SizedBox(width: 360, child: child)),
        ),
      ),
    );

PrismSwitchTile _tile(bool value, ValueChanged<bool>? onChanged) =>
    PrismSwitchTile(
      title: const Text('Lightweight mode'),
      subtitle: const Text('Keep VPN running'),
      value: value,
      onChanged: onChanged,
    );

Switch _control(WidgetTester t) => t.widget<Switch>(find.byType(Switch));

Color _track(WidgetTester t, [Set<WidgetState> interaction = const {}]) {
  final control = _control(t);
  return control.trackColor!.resolve({
    if (control.value) WidgetState.selected,
    if (control.onChanged == null) WidgetState.disabled,
    ...interaction,
  })!;
}

void _expectNeutral(Color color) {
  expect(color.r, color.g);
  expect(color.g, color.b);
}

void main() {
  testWidgets('standalone glass switch retains native keyboard toggling', (
    t,
  ) async {
    var value = false;
    final changes = <bool>[];
    await t.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => MimoSwitch(
            value: value,
            onChanged: (next) {
              changes.add(next);
              setState(() => value = next);
            },
          ),
        ),
      ),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pumpAndSettle();
    expect(changes, [true]);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pumpAndSettle();
    expect(changes, [true, false]);
    expect(t.takeException(), isNull);
  });

  testWidgets('tile has one keyboard stop and long press resets separately', (
    t,
  ) async {
    var value = false;
    var resets = 0;
    final changes = <bool>[];
    await t.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => PrismSwitchTile(
            title: const Text('Override'),
            value: value,
            onChanged: (next) {
              changes.add(next);
              setState(() => value = next);
            },
            onLongPress: () => resets++,
          ),
        ),
      ),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pumpAndSettle();
    expect(changes, [true]);
    final focused = FocusManager.instance.primaryFocus;
    expect(focused, isNotNull);
    expect(Focus.of(t.element(find.byType(Switch))).canRequestFocus, isFalse);
    await t.longPress(find.text('Override'));
    await t.pumpAndSettle();
    expect(resets, 1);
    expect(changes, [true]);
    expect(value, isTrue);
    expect(t.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('value controls switch colour in $brightness', (t) async {
      for (final value in [false, true]) {
        await t.pumpWidget(_host(_tile(value, (_) {}), brightness: brightness));
        await t.pumpAndSettle();
        final primary = Theme.of(t.element(find.byType(Switch)))
            .colorScheme
            .primary;
        expect(_control(t).value, value);
        expect(find.byType(prism.Switch), findsNothing);
        final resting = _track(t);
        if (value) {
          expect(resting, primary.withValues(alpha: .68));
        } else {
          _expectNeutral(resting);
          expect(resting, isNot(primary));
        }
        for (final state in [
          WidgetState.hovered,
          WidgetState.pressed,
          WidgetState.focused,
        ]) {
          expect(_track(t, {state}), resting);
          expect(
            _control(t).overlayColor!.resolve({state}),
            Colors.transparent,
          );
        }
      }
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('row taps and control taps each change the value once', (
    t,
  ) async {
    var value = false;
    final changes = <bool>[];
    await t.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            return _tile(value, (next) {
              changes.add(next);
              setState(() => value = next);
            });
          },
        ),
      ),
    );

    await t.tap(find.text('Lightweight mode'));
    await t.pumpAndSettle();
    expect(changes, [true]);
    expect(_control(t).value, isTrue);

    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(changes, [true, false]);
    expect(_control(t).value, isFalse);
    _expectNeutral(_track(t));
    expect(t.takeException(), isNull);
  });

  testWidgets('thumb drags switch in each direction without a second row tap', (
    t,
  ) async {
    var value = false;
    final changes = <bool>[];
    await t.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            return _tile(value, (next) {
              changes.add(next);
              setState(() => value = next);
            });
          },
        ),
      ),
    );

    await t.drag(find.byType(Switch), const Offset(60, 0));
    await t.pumpAndSettle();
    expect(changes, [true]);
    expect(_control(t).value, isTrue);

    await t.drag(find.byType(Switch), const Offset(-60, 0));
    await t.pumpAndSettle();
    expect(changes, [true, false]);
    expect(_control(t).value, isFalse);
    _expectNeutral(_track(t));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'rapid toggles settle off without a hovered or pressed blue-off',
    (t) async {
      var value = false;
      final changes = <bool>[];
      await t.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              return _tile(value, (next) {
                changes.add(next);
                setState(() => value = next);
              });
            },
          ),
        ),
      );
      final off = _track(t);
      for (var i = 0; i < 6; i++) {
        await t.tap(find.byType(Switch));
        await t.pump(const Duration(milliseconds: 40));
      }
      await t.pumpAndSettle();
      expect(changes, [true, false, true, false, true, false]);
      expect(_control(t).value, isFalse);
      expect(_track(t), off);

      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(t.getCenter(find.byType(Switch)));
      await t.pumpAndSettle();
      expect(_track(t, {WidgetState.hovered}), off);
      await mouse.removePointer();

      final press = await t.startGesture(t.getCenter(find.byType(Switch)));
      await t.pump(const Duration(milliseconds: 350));
      expect(changes, hasLength(6));
      expect(_track(t, {WidgetState.pressed}), off);
      expect(find.byType(prism.LiquidGlass), findsOneWidget);
      await press.cancel();
      await t.pumpAndSettle();
      expect(changes, hasLength(6));
      expect(_track(t), off);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('disabled on and off keep their value and disabled semantics', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    try {
      for (final value in [false, true]) {
        await t.pumpWidget(_host(_tile(value, null)));
        await t.pumpAndSettle();
        final data = t
            .getSemantics(find.byType(PrismSwitchTile))
            .getSemanticsData();
        expect(data.label, contains('Lightweight mode'));
        expect(data.label, contains('Keep VPN running'));
        expect(data.flagsCollection.isToggled, isNot(Tristate.none));
        expect(
          data.flagsCollection.isToggled,
          value ? Tristate.isTrue : Tristate.isFalse,
        );
        expect(data.flagsCollection.isEnabled, isNot(Tristate.none));
        expect(data.flagsCollection.isEnabled, Tristate.isFalse);
        expect(data.hasAction(SemanticsAction.tap), isFalse);
        expect(_control(t).onChanged, isNull);
        if (!value) _expectNeutral(_track(t));

        await t.tap(find.text('Lightweight mode'));
        await t.tap(find.byType(Switch));
        await t.drag(find.byType(Switch), const Offset(60, 0));
        await t.pumpAndSettle();
        expect(_control(t).value, value);
      }
      expect(t.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('one labelled switch semantics node toggles only once', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    try {
      var value = false;
      final changes = <bool>[];
      await t.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              return _tile(value, (next) {
                changes.add(next);
                setState(() => value = next);
              });
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      // Merged descendants stay in Flutter's internal semantics tree, but are
      // not independent accessibility targets. Count exposed controls/actions.
      final controls = find.semantics.byPredicate((node) {
        return !node.isMergedIntoParent &&
            node.getSemanticsData().flagsCollection.isToggled != Tristate.none;
      });
      final tapTargets = find.semantics.byPredicate((node) {
        return !node.isMergedIntoParent &&
            node.getSemanticsData().hasAction(SemanticsAction.tap);
      });
      expect(controls.evaluate(), hasLength(1));
      expect(tapTargets.evaluate(), hasLength(1));
      final data = controls.evaluate().single.getSemanticsData();
      expect(data.label, contains('Lightweight mode'));
      expect(data.label, contains('Keep VPN running'));
      expect(data.flagsCollection.isToggled, Tristate.isFalse);
      expect(data.flagsCollection.isEnabled, Tristate.isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);

      t.semantics.tap(controls);
      await t.pumpAndSettle();
      expect(changes, [true]);
      expect(controls.evaluate(), hasLength(1));
      expect(tapTargets.evaluate(), hasLength(1));
      expect(
        controls.evaluate().single.getSemanticsData().flagsCollection.isToggled,
        Tristate.isTrue,
      );
      expect(t.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
