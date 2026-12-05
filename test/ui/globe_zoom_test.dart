import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/earth/globe.dart';
import 'package:mimox/ui/theme.dart';

/// The globe's drawn height, measured from the rendered pixels: the
/// vertical extent of the bright disc in the centre column. The viewport is
/// taller than it is wide, so a zoomed disc is not clipped here.
Future<double> _discHeight(WidgetTester t) async {
  final boundary =
      t.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
  final image = await boundary.toImage();
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final w = image.width, h = image.height, x = w ~/ 2;
  var top = -1, bottom = -1;
  for (var y = 0; y < h; y++) {
    final i = (y * w + x) * 4;
    final lum = data!.getUint8(i) + data.getUint8(i + 1) + data.getUint8(i + 2);
    if (lum > 60) {
      if (top < 0) top = y;
      bottom = y;
    }
  }
  return top < 0 ? 0 : (bottom - top).toDouble();
}

void main() {
  testWidgets('pinching the globe makes it bigger', (t) async {
    t.view.physicalSize = const Size(360, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildMimoTheme(Brightness.dark, space: true),
        home: Scaffold(
          body: RepaintBoundary(
            key: const Key('shot'),
            child: const Globe(pins: [], showArc: false),
          ),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 100));
    late double before, after;
    await t.runAsync(() async => before = await _discHeight(t));

    // Two fingers, pulling apart from the centre: 60 px to 140 px apart.
    final a = await t.startGesture(const Offset(150, 360));
    final b = await t.startGesture(const Offset(210, 360));
    await t.pump();
    await a.moveBy(const Offset(-40, 0));
    await b.moveBy(const Offset(40, 0));
    await t.pump();
    await a.up();
    await b.up();
    await t.pump(const Duration(milliseconds: 100));

    await t.runAsync(() async => after = await _discHeight(t));
    expect(before, greaterThan(0));
    expect(after, greaterThan(before * 1.3),
        reason: 'pinch out should enlarge the globe ($before -> $after)');
  });
}
