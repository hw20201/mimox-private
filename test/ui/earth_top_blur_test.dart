import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/earth/earth_top_blur.dart';
import 'package:mimox/ui/page_chrome.dart';
import 'package:mimox/ui/theme.dart';

Widget _host({double top = 24, bool reduce = false, Widget? globe}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(
          padding: EdgeInsets.only(top: top),
          disableAnimations: reduce,
        ),
        child: Stack(
          children: [
            if (globe != null) Positioned.fill(child: globe),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: top + 64,
              child: const EarthTopBlur(),
            ),
          ],
        ),
      ),
    );

void main() {
  testWidgets('frost stays in the header and passes taps and drags through', (
    t,
  ) async {
    var taps = 0;
    var movement = 0.0;
    await t.pumpWidget(
      _host(
        globe: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          onPanUpdate: (event) => movement += event.delta.dx,
        ),
      ),
    );
    expect(find.byType(BackdropGroup), findsOneWidget);
    final filters = find.byType(BackdropFilter);
    expect(filters, findsNWidgets(MimoEdgeBlur.bands));
    expect(t.getBottomLeft(filters.last).dy, 88);
    await t.tapAt(const Offset(20, 40));
    await t.dragFrom(const Offset(20, 40), const Offset(100, 0));
    expect(taps, 1);
    expect(movement, greaterThan(0));
  });

  testWidgets('safe-area tint eases to clear even without backdrop filters', (
    t,
  ) async {
    for (final top in [0.0, 36.0]) {
      await t.pumpWidget(_host(top: top, reduce: true));
      expect(find.byType(BackdropFilter), findsNothing);
      final box = t.widget<DecoratedBox>(find.byType(DecoratedBox));
      final gradient =
          (box.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(gradient.begin, Alignment.topCenter);
      expect(gradient.end, Alignment.bottomCenter);
      expect(gradient.stops!.first, top / (top + 64));
      expect(gradient.stops!.last, 1);
      for (var i = 0; i <= 8; i++) {
        expect(
          gradient.colors[i],
          spaceShade.bg.withValues(
            alpha: .9 * (1 - Curves.easeInOut.transform(i / 8)),
          ),
        );
      }
    }
  });
}
