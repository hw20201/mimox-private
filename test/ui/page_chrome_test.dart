import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/page_chrome.dart';
import 'package:mimox/ui/prism_bar.dart';
import 'package:mimox/ui/theme.dart';

Widget _host(Widget child) => MaterialApp(
  theme: buildMimoTheme(Brightness.dark, space: true),
  home: child,
);

void main() {
  testWidgets('keyboard focus is revealed below floating header', (t) async {
    final controller = ScrollController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await t.pumpWidget(
      _host(
        Builder(
          builder: (context) => MimoPageScaffold(
            appBar: mimoBar(context, 'Focus header'),
            body: Builder(
              builder: (context) => ListView(
                controller: controller,
                padding: MimoPageInsets.padding(context),
                children: [
                  Focus(
                    focusNode: focus,
                    child: const SizedBox(
                      height: 48,
                      child: Text('Focus target'),
                    ),
                  ),
                  const SizedBox(height: 1200),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    controller.jumpTo(40);
    await t.pump();
    expect(
      t.getTopLeft(find.text('Focus target')).dy,
      lessThan(t.getBottomLeft(find.text('Focus header')).dy),
    );
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(
      t.getTopLeft(find.text('Focus target')).dy,
      greaterThanOrEqualTo(t.getBottomLeft(find.text('Focus header')).dy),
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('first item clears bar then scrolls beneath the local fade', (
    t,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var taps = 0;
    await t.pumpWidget(
      _host(
        Builder(
          builder: (context) => MimoPageScaffold(
            appBar: mimoBar(
              context,
              'Header',
              actions: [
                IconButton(
                  onPressed: () => taps++,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
            body: Builder(
              builder: (context) => ListView.builder(
                controller: controller,
                padding: MimoPageInsets.padding(
                  context,
                  const EdgeInsets.all(12),
                ),
                itemCount: 100,
                itemBuilder: (_, i) =>
                    SizedBox(height: 60, child: Text('Item $i')),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final header = t.getRect(find.text('Header'));
    final first = t.getRect(find.text('Item 0'));
    expect(first.top, greaterThan(header.bottom));
    // At rest the edge tint is fully faded: no backdrop filter is built.
    expect(t.widget<MimoEdgeBlur>(find.byType(MimoEdgeBlur)).strength, 0);
    expect(find.byType(BackdropFilter), findsNothing);
    controller.jumpTo(48);
    await t.pump();
    final edge = find.byType(MimoEdgeBlur);
    expect(t.widget<MimoEdgeBlur>(edge).strength, 1);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(t.getBottomLeft(edge).dy, first.top - 12);
    expect(
      find.ancestor(of: find.text('Header'), matching: edge),
      findsNothing,
    );
    expect(t.getRect(find.text('Item 0')).top, lessThan(header.bottom));
    await t.tap(find.byIcon(Icons.add));
    expect(taps, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('scrolling ink fades continuously and clears at the bar edge', (
    t,
  ) async {
    final controller = ScrollController(initialScrollOffset: 64);
    addTearDown(controller.dispose);
    final key = GlobalKey();
    for (final brightness in Brightness.values) {
      final dark = brightness == Brightness.dark;
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            scaffoldBackgroundColor: dark ? Colors.black : Colors.white,
          ),
          home: MediaQuery(
            data: const MediaQueryData(padding: EdgeInsets.only(top: 40)),
            child: RepaintBoundary(
              key: key,
              child: MimoPageChrome(
                header: const SizedBox(height: 52),
                child: ListView(
                  controller: controller,
                  padding: EdgeInsets.zero,
                  children: [
                    // A vertical ink edge crosses every row of the header.
                    Row(
                      children: [
                        SizedBox(
                          width: 40,
                          height: 1200,
                          child: ColoredBox(
                            color: dark ? Colors.white : Colors.black,
                          ),
                        ),
                        Expanded(
                          child: SizedBox(
                            height: 1200,
                            child: ColoredBox(
                              color: dark ? Colors.black : Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
      final pixels = (await t.runAsync(() async {
        final image = await boundary.toImage();
        try {
          return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        } finally {
          image.dispose();
        }
      }))!;
      int contrast(int y) {
        final edge = (y * boundary.size.width.toInt() + 40) * 4;
        return (pixels.getUint8(edge) - pixels.getUint8(edge - 4)).abs();
      }

      expect(contrast(66), inInclusiveRange(5, 30));
      for (var y = 67; y <= 92; y++) {
        expect(
          contrast(y) - contrast(y - 1),
          inInclusiveRange(-1, 18),
          reason: 'row $y',
        );
      }
      expect(contrast(92), 255);
      expect(contrast(93), 255);
    }
  });

  testWidgets('edge tint fades in with the first scroll and clears at top', (
    t,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await t.pumpWidget(
      _host(
        MimoPageChrome(
          header: const SizedBox(height: 56, child: Text('H')),
          child: Builder(
            builder: (context) => ListView.builder(
              controller: controller,
              padding: MimoPageInsets.padding(context),
              itemCount: 60,
              itemBuilder: (_, i) =>
                  SizedBox(height: 48, child: Text('Row $i')),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.widget<MimoEdgeBlur>(find.byType(MimoEdgeBlur)).strength, 0);
    controller.jumpTo(12);
    await t.pump();
    expect(t.widget<MimoEdgeBlur>(find.byType(MimoEdgeBlur)).strength, .5);
    controller.jumpTo(40);
    await t.pump();
    expect(t.widget<MimoEdgeBlur>(find.byType(MimoEdgeBlur)).strength, 1);
    controller.jumpTo(0);
    await t.pump();
    expect(t.widget<MimoEdgeBlur>(find.byType(MimoEdgeBlur)).strength, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets('nested vertical lists do not drive the header blur', (t) async {
    final outer = ScrollController();
    final inner = ScrollController();
    addTearDown(outer.dispose);
    addTearDown(inner.dispose);
    await t.pumpWidget(
      _host(
        MimoPageChrome(
          header: const SizedBox(height: 56, child: Text('H')),
          child: Builder(
            builder: (context) => ListView(
              controller: outer,
              padding: MimoPageInsets.padding(context),
              children: [
                SizedBox(
                  height: 240,
                  child: ListView.builder(
                    controller: inner,
                    itemCount: 40,
                    itemExtent: 40,
                    itemBuilder: (_, i) => Text('Inner $i'),
                  ),
                ),
                const SizedBox(height: 1200),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    inner.jumpTo(80);
    await t.pump();
    expect(t.widget<MimoEdgeBlur>(find.byType(MimoEdgeBlur)).strength, 0);
    outer.jumpTo(30);
    await t.pump();
    expect(t.widget<MimoEdgeBlur>(find.byType(MimoEdgeBlur)).strength, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'root header remeasures with text scale and preserves bottom clearance',
    (t) async {
      var scale = 1.0;
      late StateSetter update;
      await t.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  bottomNavigationBar: const SizedBox(
                    height: 72,
                    child: Text('Dock'),
                  ),
                  body: MimoPageChrome(
                    header: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('Root', style: TextStyle(fontSize: 24)),
                    ),
                    child: Builder(
                      builder: (context) => ListView(
                        padding: MimoPageInsets.padding(
                          context,
                          const EdgeInsets.all(8),
                        ),
                        children: const [
                          SizedBox(height: 70, child: Text('First')),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      expect(
        t.getTopLeft(find.text('First')).dy,
        greaterThan(t.getBottomLeft(find.text('Root')).dy),
        reason: 'Header clearance must exist on the first frame',
      );
      await t.pumpAndSettle();
      final before = t.getTopLeft(find.text('First')).dy;
      update(() => scale = 2);
      await t.pumpAndSettle();
      expect(t.getTopLeft(find.text('First')).dy, greaterThan(before));
      expect(
        t.getTopLeft(find.text('First')).dy,
        greaterThan(t.getBottomLeft(find.text('Root')).dy),
      );
      final chrome = t.getRect(find.byType(MimoPageChrome));
      expect(
        chrome.bottom,
        lessThanOrEqualTo(t.getTopLeft(find.text('Dock')).dy),
      );
      expect(t.takeException(), isNull);
    },
  );

  for (final scenario in [
    (size: const Size(360, 800), scale: 1.0, inset: 280.0, resize: null),
    (size: const Size(800, 360), scale: 2.0, inset: 150.0, resize: true),
  ]) {
    testWidgets(
      'bottom action clears IME and last field stays reachable: $scenario',
      (t) async {
        final controller = ScrollController();
        final lastFocus = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(lastFocus.dispose);
        t.view.physicalSize = scenario.size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetViewInsets);
        const barKey = ValueKey('form-bottom-bar');
        const submitKey = ValueKey('form-submit');
        var submitted = 0;
        await t.pumpWidget(
          _host(
            Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scenario.scale)),
                child: Builder(
                  builder: (context) => MimoPageScaffold(
                    appBar: mimoBar(context, 'Form'),
                    resizeToAvoidBottomInset: scenario.resize,
                    bottomBlur: true,
                    bottomNavigationBar: SafeArea(
                      key: barKey,
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: FilledButton(
                          key: submitKey,
                          onPressed: () => submitted++,
                          child: const Text('Submit'),
                        ),
                      ),
                    ),
                    body: Builder(
                      builder: (context) => ListView(
                        controller: controller,
                        padding: MimoPageInsets.padding(
                          context,
                          const EdgeInsets.all(16),
                        ),
                        children: [
                          const SizedBox(height: 900),
                          Focus(
                            focusNode: lastFocus,
                            child: const Text('Last field'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(
          t.getRect(find.byKey(barKey)).bottom,
          closeTo(scenario.size.height, .01),
        );

        t.view.viewInsets = FakeViewPadding(bottom: scenario.inset);
        await t.pumpAndSettle();
        final keyboardTop = scenario.size.height - scenario.inset;
        final bar = t.getRect(find.byKey(barKey));
        expect(bar.bottom, closeTo(keyboardTop, .01));
        expect(
          t.getRect(find.byKey(submitKey)).bottom,
          lessThanOrEqualTo(keyboardTop),
        );
        expect(
          t.getRect(find.byType(MimoPageChrome)).bottom,
          closeTo(bar.top, .01),
        );
        controller.jumpTo(controller.position.maxScrollExtent);
        await t.pumpAndSettle();
        // In the short landscape viewport the trailing padding can push the
        // last row slightly under the header at max scroll. Keyboard focus
        // must reveal it within the remaining space above the lifted action.
        lastFocus.requestFocus();
        await t.pumpAndSettle();
        final field = t.getRect(find.text('Last field'));
        expect(field.bottom, lessThanOrEqualTo(bar.top));
        expect(
          field.top,
          greaterThanOrEqualTo(t.getBottomLeft(find.text('Form')).dy),
        );
        expect(find.text('Last field').hitTestable(), findsOneWidget);
        await t.tap(find.byKey(submitKey));
        expect(submitted, 1);
        expect(t.takeException(), isNull);

        t.view.viewInsets = const FakeViewPadding();
        await t.pumpAndSettle();
        expect(
          t.getRect(find.byKey(barKey)).bottom,
          closeTo(scenario.size.height, .01),
        );
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'explicit resize false leaves bottom bar at screen bottom with IME',
    (t) async {
      t.view.physicalSize = const Size(360, 800);
      t.view.devicePixelRatio = 1;
      t.view.viewInsets = const FakeViewPadding(bottom: 280);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetViewInsets);
      const barKey = ValueKey('unlifted-bottom-bar');
      await t.pumpWidget(
        _host(
          Builder(
            builder: (context) => MimoPageScaffold(
              appBar: mimoBar(context, 'Form'),
              resizeToAvoidBottomInset: false,
              bottomNavigationBar: const SizedBox(
                key: barKey,
                height: 56,
                child: Text('Submit'),
              ),
              body: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.getRect(find.byKey(barKey)).bottom, 800);
      expect(t.getRect(find.byType(MimoPageChrome)).bottom, 744);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'list edges follow scroll extents without consuming list gestures',
    (t) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await t.pumpWidget(
        _host(
          Scaffold(
            body: SizedBox(
              height: 240,
              child: MimoScrollEdges(
                child: ListView.builder(
                  controller: controller,
                  itemCount: 100,
                  itemExtent: 48,
                  itemBuilder: (_, i) => Text('Row $i'),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(ShaderMask), findsOneWidget);
      expect(find.byType(MimoEdgeBlur), findsNothing);
      await t.drag(find.byType(ListView), const Offset(0, -120));
      await t.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      expect(find.byType(ShaderMask), findsOneWidget);
      controller.jumpTo(controller.position.maxScrollExtent);
      await t.pumpAndSettle();
      expect(find.byType(ShaderMask), findsOneWidget);
      expect(find.byType(MimoEdgeBlur), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
