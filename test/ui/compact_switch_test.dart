import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/compact_home.dart';
import 'package:mimox/ui/desktop_frame.dart';


void main() {
  testWidgets('pages can still push routes under CompactSwitch', (t) async {
    t.view.physicalSize = const Size(1200, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => DesktopFrame(child: CompactSwitch(compact: (_) => const Text('compact'), snapWindow: false, child: child!)),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(child: TextButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('second')))),
            child: const Text('open'),
          )),
        ),
      ),
    ));
    // Compact once (the compact panel's own navigator exists), then back.
    t.view.physicalSize = const Size(360, 320);
    await t.pump();
    t.view.physicalSize = const Size(1200, 900);
    await t.pumpAndSettle();
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
  });
}
