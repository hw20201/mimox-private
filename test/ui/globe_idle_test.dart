import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/earth/globe.dart';
import 'package:mimox/ui/theme.dart';

CustomPainter _painter(WidgetTester tester) => tester
    .widgetList<CustomPaint>(
      find.descendant(
        of: find.byType(Globe),
        matching: find.byType(CustomPaint),
      ),
    )
    .firstWhere((paint) => paint.painter != null)
    .painter!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(Globe.preload);

  for (final hz in [60, 120]) {
    testWidgets('idle paints at 30Hz while arrival and drag keep $hz Hz', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildMimoTheme(Brightness.dark, space: true),
          home: const Scaffold(body: Globe(pins: [], showArc: false)),
        ),
      );
      final painter = _painter(tester);
      var notifications = 0;
      void onRepaint() => notifications++;
      painter.addListener(onRepaint);
      final frame = Duration(microseconds: 1000000 ~/ hz);
      Future<void> frames(int count) async {
        for (var i = 0; i < count; i++) {
          await tester.pump(frame);
        }
      }

      // The 1.2-second reveal and cross-fade must stay on every display frame.
      await frames(hz ~/ 2);
      expect(notifications, hz ~/ 2);
      await frames(hz * 2);
      notifications = 0;
      await frames(hz);
      expect(notifications, inInclusiveRange(29, 31));

      // A held drag immediately restores full-rate paints, even without motion.
      final drag = await tester.startGesture(const Offset(100, 400));
      await drag.moveBy(const Offset(40, 0));
      await tester.pump(frame);
      notifications = 0;
      await frames(hz ~/ 2);
      expect(notifications, hz ~/ 2);
      await drag.up();
      painter.removeListener(onRepaint);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
