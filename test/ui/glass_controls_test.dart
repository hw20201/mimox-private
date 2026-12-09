import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:mimox/ui/dock/navigation_dock.dart' as dock;
import 'package:mimox/ui/glass.dart';
import 'package:mimox/ui/prism_glyphs.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/theme.dart';

Widget _host(Widget child) => MaterialApp(
  theme: buildMimoTheme(Brightness.dark, space: true),
  home: Scaffold(
    body: PrismBridge(
      child: prism.LiquidGlassScope(
        enabled: true,
        quality: prism.LiquidGlassQuality.standard,
        child: Center(child: SizedBox(width: 260, child: child)),
      ),
    ),
  ),
);

GlassSegments<String> _segments(ValueChanged<String>? onChanged) =>
    GlassSegments(
      segments: const [
        GlassSegment('rule', 'Rule'),
        GlassSegment('global', 'Global'),
        GlassSegment('direct', 'Direct'),
      ],
      selected: 'rule',
      onChanged: onChanged,
    );

const _inkShot = ValueKey('mode-ink-shot');

Future<int> _selectedInk(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_inkShot));
  final image = await boundary.toImage();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    var red = 0;
    // Only the first label: the glass rim and the other destinations stay out.
    for (var y = 12; y < 28; y++) {
      for (var x = 20; x < 65; x++) {
        red = math.max(red, bytes.getUint8((y * image.width + x) * 4));
      }
    }
    return red;
  } finally {
    image.dispose();
  }
}

void main() {
  testWidgets('selected text eases back instead of dimming on the last frame', (
    t,
  ) async {
    await t.pumpWidget(
      _host(RepaintBoundary(key: _inkShot, child: _segments((_) {}))),
    );
    await t.pumpAndSettle();
    final resting = (await t.runAsync(() => _selectedInk(t)))!;
    final gesture = await t.startGesture(t.getCenter(find.text('Rule')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final held = (await t.runAsync(() => _selectedInk(t)))!;
    expect(held, greaterThan(resting + 20));
    await gesture.up();
    final samples = <int>[held];
    for (var i = 0; i < 35; i++) {
      await t.pump(const Duration(milliseconds: 16));
      samples.add((await t.runAsync(() => _selectedInk(t)))!);
    }
    final largestDrop = [
      for (var i = 1; i < samples.length; i++) samples[i - 1] - samples[i],
    ].reduce(math.max);
    expect(largestDrop, lessThan(14), reason: 'Ink frames: $samples');
    expect(samples.last, closeTo(resting, 2));
    expect(t.takeException(), isNull);
  });

  testWidgets('mode apply keeps its moving lens when input becomes busy', (
    t,
  ) async {
    var selected = 'rule';
    var busy = false;
    late StateSetter update;
    await t.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return GlassSegments<String>(
              segments: const [
                GlassSegment('rule', 'Rule'),
                GlassSegment('global', 'Global'),
                GlassSegment('direct', 'Direct'),
              ],
              selected: selected,
              onChanged: busy
                  ? null
                  : (value) => update(() {
                      selected = value;
                      busy = true;
                    }),
            );
          },
        ),
      ),
    );
    final bar = t.state(find.byType(dock.FloatingNavigationBar));
    final gesture = await t.startGesture(t.getCenter(find.text('Global')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await t.pump();
    expect(selected, 'global');
    expect(t.state(find.byType(dock.FloatingNavigationBar)), same(bar));
    expect(find.byType(prism.LiquidGlass), findsNWidgets(2));
    update(() => busy = false);
    await t.pumpAndSettle();
    expect(t.state(find.byType(dock.FloatingNavigationBar)), same(bar));
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'navigation and modes share the same resting and lifted renderer',
    (t) async {
      await t.pumpWidget(
        _host(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              dock.NavigationDock(
                destinations: const [
                  dock.NavigationDockDestination(
                    glyph: DockGlyphs.home,
                    label: 'Home',
                  ),
                  dock.NavigationDockDestination(
                    glyph: DockGlyphs.settings,
                    label: 'Settings',
                  ),
                ],
                selectedIndex: 0,
                onSelected: (_) {},
              ),
              _segments((_) {}),
            ],
          ),
        ),
      );
      expect(find.byType(dock.FloatingNavigationBar), findsNWidgets(2));
      expect(find.byType(prism.LiquidGlass), findsNWidgets(2));
      final navigation = await t.startGesture(t.getCenter(find.text('Home')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(prism.LiquidGlass), findsNWidgets(3));
      await navigation.up();
      await t.pumpAndSettle();
      expect(find.byType(prism.LiquidGlass), findsNWidgets(2));
      final modes = await t.startGesture(t.getCenter(find.text('Rule')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(prism.LiquidGlass), findsNWidgets(3));
      await modes.up();
      await t.pumpAndSettle();
      expect(find.byType(prism.LiquidGlass), findsNWidgets(2));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('vertical scroll over an unselected mode cancels the selection', (
    t,
  ) async {
    final changes = <String>[];
    await t.pumpWidget(_host(_segments(changes.add)));
    final gesture = await t.startGesture(t.getCenter(find.text('Global')));
    await gesture.moveBy(const Offset(0, -80));
    await gesture.up();
    await t.pumpAndSettle();
    expect(changes, isEmpty);
    expect(find.byType(prism.LiquidGlass), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('inline labels and icons fill and centre in the mode track', (
    t,
  ) async {
    for (final height in [40.0, 44.0]) {
      for (final icon in [null, Icons.alt_route_rounded]) {
        await t.pumpWidget(
          _host(
            GlassSegments<String>(
              segments: [
                GlassSegment('rule', 'Rule', icon: icon),
                const GlassSegment('global', 'Global'),
                const GlassSegment('direct', 'Direct'),
              ],
              selected: 'rule',
              height: height,
              onChanged: (_) {},
            ),
          ),
        );
        final centre = t.getCenter(find.byType(GlassSegments<String>)).dy;
        expect(t.getCenter(find.text('Rule')).dy, closeTo(centre, 0.1));
        if (icon != null) {
          expect(t.getCenter(find.byIcon(icon)).dy, closeTo(centre, 0.1));
        }
        expect(t.takeException(), isNull);
      }
    }
  });

  testWidgets('segments use dock glass and tapping selects once', (t) async {
    final changes = <String>[];
    await t.pumpWidget(_host(_segments(changes.add)));
    expect(find.byType(dock.FloatingNavigationBar), findsOneWidget);
    expect(find.byType(prism.LiquidGlass), findsOneWidget);
    await t.tap(find.text('Rule'));
    await t.tap(find.text('Global'));
    await t.pumpAndSettle();
    expect(changes, ['global']);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'segment dragging commits on release and cancel commits nothing',
    (t) async {
      final changes = <String>[];
      await t.pumpWidget(_host(_segments(changes.add)));
      final gesture = await t.startGesture(t.getCenter(find.text('Rule')));
      await gesture.moveTo(t.getCenter(find.text('Direct')));
      await t.pump();
      expect(changes, isEmpty);
      await gesture.up();
      await t.pumpAndSettle();
      expect(changes, ['direct']);
      changes.clear();
      final cancelled = await t.startGesture(t.getCenter(find.text('Rule')));
      await cancelled.moveTo(t.getCenter(find.text('Global')));
      await cancelled.cancel();
      await t.pumpAndSettle();
      expect(changes, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('disabled segments ignore input and recover when enabled', (
    t,
  ) async {
    final changes = <String>[];
    await t.pumpWidget(_host(_segments(null)));
    await t.tap(find.text('Global'));
    await t.drag(find.byType(GlassSegments<String>), const Offset(120, 0));
    await t.pumpAndSettle();
    expect(changes, isEmpty);
    await t.pumpWidget(_host(_segments(changes.add)));
    await t.tap(find.text('Global'));
    await t.pumpAndSettle();
    expect(changes, ['global']);
    expect(t.takeException(), isNull);
  });

  testWidgets('settings slider snaps taps and disabled slider ignores input', (
    t,
  ) async {
    final changes = <double>[];
    Widget slider(ValueChanged<double>? onChanged) => GlassSlider(
      value: 0,
      min: 0,
      max: 10,
      divisions: 10,
      onChanged: onChanged,
    );
    await t.pumpWidget(_host(slider(changes.add)));
    final rect = t.getRect(find.byType(GlassSlider));
    await t.tapAt(Offset(rect.left + rect.width * 0.75, rect.center.dy));
    await t.pumpAndSettle();
    expect(changes.single, 8);
    changes.clear();
    await t.pumpWidget(_host(slider(null)));
    await t.drag(find.byType(GlassSlider), const Offset(100, 0));
    await t.tapAt(rect.center);
    await t.pumpAndSettle();
    expect(changes, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets('vertical scrolling does not change the settings slider', (
    t,
  ) async {
    final changes = <double>[];
    await t.pumpWidget(
      _host(GlassSlider(value: 5, min: 0, max: 10, onChanged: changes.add)),
    );
    final gesture = await t.startGesture(t.getCenter(find.byType(GlassSlider)));
    await gesture.moveBy(const Offset(0, -80));
    await gesture.up();
    await t.pumpAndSettle();
    expect(changes, isEmpty);
    expect(t.takeException(), isNull);
  });
}
