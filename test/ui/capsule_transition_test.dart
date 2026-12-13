import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/ip_test.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/app/traffic_usage.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/ui/earth/ip_test_button.dart';
import 'package:mimox/ui/earth/traffic_usage_panel.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/profile_panels.dart';
import 'package:mimox/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _shot = ValueKey('capsule-motion-frame');
const _button = ValueKey('capsule-source');
const _viewport = Size(360, 640);
const _frameStep = Duration(milliseconds: 16);
const _tileSize = 16;

typedef _Pixels = ({Uint8List rgba, int width, int height});
typedef _Difference = ({double mean, double worstTile});

Future<_Pixels> _capture(WidgetTester t, {String? name}) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
  final image = await boundary.toImage();
  try {
    final raw = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    if (name != null) {
      final dir = Directory('artifacts/capsule-motion');
      await dir.create(recursive: true);
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('${dir.path}/$name.png').writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    }
    return (
      rgba: Uint8List.fromList(
        raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
      ),
      width: image.width,
      height: image.height,
    );
  } finally {
    image.dispose();
  }
}

Future<_Pixels> _frame(WidgetTester t, {String? name}) async =>
    (await t.runAsync(() => _capture(t, name: name)))!;

// Mean absolute error per RGB channel, in 8-bit levels (0..255), not a
// percentage. Alpha is excluded because the opaque Scaffold never changes it.
// Also inspect 16x16 tiles: otherwise a local glyph/rim jump can disappear in
// the mean of the much larger, unchanged page. Tiles are weighted equally only
// for worstTile; mean is weighted by each tile's actual pixel count.
_Difference _difference(_Pixels a, _Pixels b, Rect area) {
  expect((a.width, a.height), (b.width, b.height));
  final region = area.intersect(
    Rect.fromLTWH(0, 0, a.width.toDouble(), a.height.toDouble()),
  );
  expect(region.isEmpty, isFalse);
  var sum = 0;
  var channels = 0;
  var worstTile = 0.0;
  for (
    var top = region.top.floor();
    top < region.bottom.ceil();
    top += _tileSize
  ) {
    for (
      var left = region.left.floor();
      left < region.right.ceil();
      left += _tileSize
    ) {
      final bottom = math.min(top + _tileSize, region.bottom.ceil());
      final right = math.min(left + _tileSize, region.right.ceil());
      var tileSum = 0;
      var tileChannels = 0;
      for (var y = top; y < bottom; y++) {
        for (var x = left; x < right; x++) {
          final p = (y * a.width + x) * 4;
          for (var c = 0; c < 3; c++) {
            tileSum += (a.rgba[p + c] - b.rgba[p + c]).abs();
            tileChannels++;
          }
        }
      }
      sum += tileSum;
      channels += tileChannels;
      worstTile = math.max(worstTile, tileSum / tileChannels);
    }
  }
  return (mean: sum / channels, worstTile: worstTile);
}

void _expectContinuous(
  _Pixels before,
  _Pixels after,
  Rect area, {
  required String reason,
  required double meanTolerance,
  required double tileTolerance,
}) {
  final difference = _difference(before, after, area);
  debugPrint(
    'CAPSULE_DIFF $reason: '
    'mean=${difference.mean.toStringAsFixed(3)},'
    'worstTile=${difference.worstTile.toStringAsFixed(3)}',
  );
  expect(difference.mean, lessThanOrEqualTo(meanTolerance), reason: reason);
  expect(
    difference.worstTile,
    lessThanOrEqualTo(tileTolerance),
    reason: '$reason (local glyph/glass contour)',
  );
}

Rect _sourceArea(WidgetTester t) => t
    .getRect(find.byKey(_button))
    .inflate(8)
    .intersect(Offset.zero & _viewport);

ModalRoute<dynamic> _panelRoute(WidgetTester t) {
  expect(find.byType(ProfilePanelFrame), findsOneWidget);
  return ModalRoute.of(t.element(find.byType(ProfilePanelFrame)))!;
}

Future<void> _expectRestored(
  WidgetTester t,
  _Pixels rest,
  Rect sourceArea, {
  required String reason,
}) async {
  await t.pumpAndSettle(_frameStep);
  expect(find.byType(ProfilePanelFrame), findsNothing);
  expect(find.text('View nodes').hitTestable(), findsOneWidget);
  expect(Navigator.of(t.element(find.byKey(_button))).canPop(), isFalse);
  expect(t.takeException(), isNull);
  // At rest there is no intentional movement. Allow only sub-level rounding
  // from rebuilding the glass layers, much less than a moved glyph or contour.
  _expectContinuous(
    rest,
    await _frame(t),
    sourceArea,
    reason: reason,
    meanTolerance: 0.25,
    tileTolerance: 1,
  );
}

typedef _SourceState = ({bool visible, double top, String label});
const _initialSource = (visible: true, top: 24.0, label: 'View nodes');

Future<void> _pump(
  WidgetTester t, {
  ValueNotifier<_SourceState>? source,
  ValueNotifier<Color>? background,
}) async {
  final live = source ?? ValueNotifier(_initialSource);
  final backdrop = background ?? ValueNotifier(spaceShade.bg);
  if (background == null) addTearDown(backdrop.dispose);
  if (source == null) addTearDown(live.dispose);
  t.view.physicalSize = _viewport;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    RepaintBoundary(
      key: _shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildMimoTheme(Brightness.dark, space: true),
        localizationsDelegates: const [MimoUiLocalizationsDelegate()],
        builder: (context, child) => PrismBridge(
          child: prism.LiquidGlassHost(enabled: true, child: child!),
        ),
        home: ValueListenableBuilder<Color>(
          valueListenable: backdrop,
          builder: (_, color, child) =>
              Scaffold(backgroundColor: color, body: child),
          child: ValueListenableBuilder<_SourceState>(
            valueListenable: live,
            builder: (_, value, _) => Padding(
              padding: EdgeInsets.fromLTRB(24, value.top, 24, 24),
              child: Align(
                alignment: Alignment.topRight,
                child: !value.visible
                    ? const SizedBox.shrink()
                    : ProfilePanelButton(
                        key: _button,
                        enabled: true,
                        label: value.label,
                        icon: Icons.expand_more_rounded,
                        popupBuilder: (_) => ProfilePanelFrame(
                          title: 'Nodes',
                          child: ListView.builder(
                            itemCount: 20,
                            itemBuilder: (_, i) => Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text('Node $i'),
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle(_frameStep);
  expect(
    find.descendant(
      of: find.byKey(_button),
      matching: find.byType(prism.LiquidGlass),
    ),
    findsWidgets,
  );
}

void main() {
  testWidgets('open panel admits a little light without washing out the list', (
    t,
  ) async {
    final background = ValueNotifier<Color>(Colors.black);
    addTearDown(background.dispose);
    await _pump(t, background: background);
    await t.tap(find.text('View nodes'));
    await t.pumpAndSettle(_frameStep);
    final route = _panelRoute(t);
    expect(route.opaque, isFalse);
    expect(route.animation!.isCompleted, isTrue);
    final inside = t.getRect(find.byType(ProfilePanelFrame)).deflate(24);
    expect(inside.contains(t.getCenter(find.text('Node 0'))), isTrue);
    final black = await _frame(t);
    background.value = Colors.white;
    await t.pumpAndSettle(_frameStep);
    final white = await _frame(t);
    final outside = _difference(
      black,
      white,
      const Rect.fromLTWH(0, 560, 10, 72),
    );
    expect(outside.mean, greaterThan(100));
    final tint = _difference(black, white, inside);
    debugPrint(
      'PANEL_TINT mean=${tint.mean} worst=${tint.worstTile} outside=${outside.mean}',
    );
    expect(tint.mean, greaterThan(1));
    expect(tint.worstTile, lessThanOrEqualTo(26));
  });

  testWidgets('capsule settles before handing the glass back to its button', (
    t,
  ) async {
    await _pump(t);
    final area = _sourceArea(t);
    final rest = await _frame(t, name: 'rest');
    await t.tap(find.text('View nodes'));
    await t.pumpAndSettle(_frameStep);
    final route = _panelRoute(t);
    expect(route.animation!.status, AnimationStatus.completed);
    Navigator.of(t.element(find.byType(ProfilePanelFrame))).pop();
    await t.pump();

    final duration = route.reverseTransitionDuration;
    final beforeEnd = duration - const Duration(milliseconds: 1);
    var elapsed = Duration.zero;
    var previous = await _frame(t);
    final samples = <String>[];
    while (elapsed + _frameStep < beforeEnd) {
      await t.pump(_frameStep);
      elapsed += _frameStep;
      final pixels = await _frame(t);
      if (duration - elapsed <= const Duration(milliseconds: 160)) {
        final toRest = _difference(pixels, rest, area);
        final step = _difference(pixels, previous, area);
        samples.add(
          '${elapsed.inMilliseconds}ms:'
          'rest=${toRest.mean.toStringAsFixed(3)},'
          'step=${step.mean.toStringAsFixed(3)},'
          'tile=${step.worstTile.toStringAsFixed(3)}',
        );
      }
      previous = pixels;
    }
    await t.pump(beforeEnd - elapsed);
    final last = await _frame(t, name: 'return-last');
    expect(route.animation!.isDismissed, isFalse);
    debugPrint('CAPSULE_RETURN ${samples.join(' | ')}');
    await t.pump(const Duration(milliseconds: 2));
    final returned = await _frame(t, name: 'return-handoff');

    // The final moving frame can still be a subpixel away from the exact
    // source raster; the handoff assertion below checks the actual seam.
    final lastToRest = _difference(last, rest, area);
    debugPrint(
      'CAPSULE_HANDOFF_PREVIOUS '
      'mean=${lastToRest.mean.toStringAsFixed(3)},'
      'worstTile=${lastToRest.worstTile.toStringAsFixed(3)}',
    );
    _expectContinuous(
      last,
      returned,
      area,
      reason: 'route removal must not replace a different-sized capsule',
      // The final 1ms can still be one filtered pixel away from the source
      // raster; the seam budget is intentionally tighter than a visible
      // geometry replacement but allows the 16ms sampling quantization.
      meanTolerance: 0.5,
      tileTolerance: 2,
    );
    await _expectRestored(t, rest, area, reason: 'completed return');
  });

  testWidgets('settled content fades continuously when closing begins', (
    t,
  ) async {
    await _pump(t);
    await t.tap(find.text('View nodes'));
    await t.pumpAndSettle(_frameStep);
    final before = await _frame(t);
    Navigator.of(t.element(find.byType(ProfilePanelFrame))).pop();
    await t.pump();
    _expectContinuous(
      before,
      await _frame(t),
      Offset.zero & _viewport,
      reason: 'settled panel to first closing frame',
      meanTolerance: 0.5,
      tileTolerance: 2,
    );
    await t.pump(const Duration(milliseconds: 2));
    _expectContinuous(
      before,
      await _frame(t),
      Offset.zero & _viewport,
      reason: 'settled panel after 2ms of closing',
      meanTolerance: 1,
      tileTolerance: 12,
    );
    await t.pumpAndSettle(_frameStep);
  });

  for (final openingMs in [48, 144, 320]) {
    testWidgets('closing at ${openingMs}ms preserves the same visible frame', (
      t,
    ) async {
      await _pump(t);
      final area = _sourceArea(t);
      final rest = await _frame(t);
      await t.tap(find.text('View nodes'));
      await t.pump();
      await t.pump(Duration(milliseconds: openingMs));
      final route = _panelRoute(t);
      expect(route.animation!.status, AnimationStatus.forward);
      expect(route.animation!.value, allOf(greaterThan(0), lessThan(1)));
      final before = await _frame(t, name: 'reverse-$openingMs-before');
      // Prove that the scene changed before comparing it: two blank or
      // unchanged screenshots must not make continuity look successful.
      expect(
        _difference(rest, before, Offset.zero & _viewport).worstTile,
        greaterThan(3),
        reason: 'the real glass popup must have visibly started opening',
      );
      Navigator.of(t.element(find.byType(ProfilePanelFrame))).pop();
      await t.pump(); // Change direction without advancing the fake clock.
      expect(route.animation!.status, AnimationStatus.reverse);
      final after = await _frame(t, name: 'reverse-$openingMs-after');
      // With zero elapsed time neither position nor content may change. The
      // half-level global / two-level local budgets allow compositing rounding
      // only. Tile checks retain sensitivity when most of the page is static.
      _expectContinuous(
        before,
        after,
        Offset.zero & _viewport,
        reason: 'opening $openingMs ms -> closing at the same timestamp',
        meanTolerance: 0.5,
        tileTolerance: 2,
      );
      // Sample just AFTER the direction change too: a renderer that freezes
      // only its first reverse frame must not hide a discontinuity here.
      await t.pump(const Duration(microseconds: 10));
      _expectContinuous(
        after,
        await _frame(t),
        Offset.zero & _viewport,
        reason: 'opening $openingMs ms -> next 10us of return',
        meanTolerance: 0.5,
        tileTolerance: 2,
      );
      await t.pump(const Duration(microseconds: 1990));
      final returning = await _frame(t);
      await _expectRestored(
        t,
        rest,
        area,
        reason: 'interrupted opening at $openingMs ms returns its source',
      );
      // At 2ms the high-speed expansion can legitimately move several pixels.
      // Compare against its uninterrupted motion, not an arbitrary still-frame
      // tolerance; a sudden reset of geometry or velocity must fail this check.
      await t.tap(find.text('View nodes'));
      await t.pump();
      await t.pump(Duration(milliseconds: openingMs + 2));
      _expectContinuous(
        returning,
        await _frame(t),
        Offset.zero & _viewport,
        reason: 'opening $openingMs ms carries its momentum into return',
        meanTolerance: 1,
        tileTolerance: 15,
      );
      Navigator.of(t.element(find.byType(ProfilePanelFrame))).pop();
      await t.pumpAndSettle(_frameStep);
    });
  }

  testWidgets(
    'moving and relabeling a hidden source updates the landing frame',
    (t) async {
      final source = ValueNotifier<_SourceState>(_initialSource);
      addTearDown(source.dispose);
      await _pump(t, source: source);
      await t.tap(find.text('View nodes'));
      await t.pumpAndSettle(_frameStep);
      source.value = (visible: true, top: 180, label: 'Updated nodes');
      await t.pumpAndSettle(_frameStep);
      final area = _sourceArea(t);
      final route = _panelRoute(t);
      Navigator.of(t.element(find.byType(ProfilePanelFrame))).pop();
      await t.pump();
      await t.pump(
        route.reverseTransitionDuration - const Duration(milliseconds: 1),
      );
      final before = await _frame(t);
      await t.pump(const Duration(milliseconds: 2));
      _expectContinuous(
        before,
        await _frame(t),
        area,
        reason: 'updated source geometry and glyphs agree at handoff',
        meanTolerance: 0.5,
        tileTolerance: 2,
      );
      await t.pumpAndSettle(_frameStep);
      expect(find.text('Updated nodes').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('removing the source dismisses without recreating its glyph', (
    t,
  ) async {
    final source = ValueNotifier<_SourceState>(_initialSource);
    addTearDown(source.dispose);
    await _pump(t, source: source);
    await t.tap(find.text('View nodes'));
    await t.pumpAndSettle(_frameStep);
    source.value = (visible: false, top: 24, label: 'View nodes');
    await t.pumpAndSettle(_frameStep);
    expect(find.byType(ProfilePanelFrame), findsNothing);
    expect(find.text('View nodes'), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final removed in [false, true]) {
    testWidgets(
      'source ${removed ? 'removal' : 'update'} during pop stays continuous',
      (t) async {
        final source = ValueNotifier<_SourceState>(_initialSource);
        addTearDown(source.dispose);
        await _pump(t, source: source);
        final area = _sourceArea(t)
            .inflate(40)
            .intersect(Offset.zero & _viewport);
        await t.tap(find.text('View nodes'));
        await t.pumpAndSettle(_frameStep);
        final route = _panelRoute(t);
        Navigator.of(t.element(find.byType(ProfilePanelFrame))).pop();
        await t.pump();
        await t.pump(const Duration(milliseconds: 80));
        expect(route.animation!.status, AnimationStatus.reverse);
        expect(route.isActive, isFalse, reason: 'a popping route still paints');
        source.value = (visible: !removed, top: 24, label: 'Updated nodes');
        await t.pump();
        await t.pump(
          route.reverseTransitionDuration - const Duration(milliseconds: 81),
        );
        final before = await _frame(t);
        expect(route.animation!.isDismissed, isFalse);
        await t.pump(const Duration(milliseconds: 2));
        _expectContinuous(
          before,
          await _frame(t),
          area,
          reason: 'source changed during reverse: removed=$removed',
          meanTolerance: 0.5,
          tileTolerance: 2,
        );
        await t.pumpAndSettle(_frameStep);
        expect(find.byType(ProfilePanelFrame), findsNothing);
        expect(
          find.text('Updated nodes').hitTestable(),
          removed ? findsNothing : findsOneWidget,
        );
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('returned capsule reopens with fresh live content and glass', (
    t,
  ) async {
    await _pump(t);
    final area = _sourceArea(t);
    final rest = await _frame(t);
    ModalRoute<dynamic>? previousRoute;
    for (var cycle = 0; cycle < 3; cycle++) {
      await t.tap(find.text('View nodes'));
      await t.pumpAndSettle(_frameStep);
      final route = _panelRoute(t);
      expect(identical(route, previousRoute), isFalse);
      expect(route.animation!.status, AnimationStatus.completed);
      final list = find.descendant(
        of: find.byType(ProfilePanelFrame),
        matching: find.byType(ListView),
      );
      final scrollable = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      final position = t.state<ScrollableState>(scrollable).position;
      expect(
        position.pixels,
        0,
        reason: 'cycle $cycle has fresh panel content',
      );
      await t.drag(list, const Offset(0, -180));
      await t.pumpAndSettle(_frameStep);
      expect(
        position.pixels,
        greaterThan(0),
        reason: 'cycle $cycle has live input, not a stale popup snapshot',
      );
      if (cycle == 0) {
        await t.tap(find.byIcon(Icons.close_rounded));
      } else if (cycle == 1) {
        await t.binding.handlePopRoute();
      } else {
        await t.tapAt(const Offset(4, 630));
      }
      await _expectRestored(
        t,
        rest,
        area,
        reason: 'cycle $cycle releases its route and restores its glass',
      );
      previousRoute = route;
    }
  });

  for (final ipButton in [true, false]) {
    testWidgets(
      'rounded-rect ${ipButton ? 'IP' : 'traffic'} tile eases corners back before handoff',
      (t) async {
        final state = _TileState();
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
        });
        t.view.physicalSize = _viewport;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        const tileKey = ValueKey('rect-tile');
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              appStateProvider.overrideWith((_) => state),
              ipTestRequestProvider.overrideWith(
                (_) =>
                    () => _StaticIp(),
              ),
            ],
            child: RepaintBoundary(
              key: _shot,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildMimoTheme(Brightness.dark, space: true),
                localizationsDelegates: const [MimoUiLocalizationsDelegate()],
                builder: (context, child) => PrismBridge(
                  child: prism.LiquidGlassHost(enabled: true, child: child!),
                ),
                home: Scaffold(
                  body: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF1F4E8C), Color(0xFF0A1020)],
                      ),
                    ),
                    child: Align(
                      alignment: Alignment.bottomRight,
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: SizedBox(
                          key: tileKey,
                          width: 112,
                          height: 56,
                          child: ipButton
                              ? const IpTestButton()
                              : const TrafficUsageButton(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle(_frameStep);
        final area = t
            .getRect(find.byKey(tileKey))
            .inflate(8)
            .intersect(Offset.zero & _viewport);
        final rest = await _frame(t);
        await t.tap(find.byKey(tileKey));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        await t.pump();
        final close = find.byIcon(Icons.close_rounded);
        expect(close, findsOneWidget);
        final route = ModalRoute.of(t.element(close))!;
        expect(route.animation!.status, AnimationStatus.completed);
        await t.tap(close);
        await t.pump();

        final duration = route.reverseTransitionDuration;
        final beforeEnd = duration - const Duration(milliseconds: 1);
        var elapsed = Duration.zero;
        var previous = await _frame(t);
        var worstStepTile = 0.0;
        final samples = <String>[];
        while (elapsed + _frameStep < beforeEnd) {
          await t.pump(_frameStep);
          elapsed += _frameStep;
          final pixels = await _frame(t);
          if (duration - elapsed <= const Duration(milliseconds: 112)) {
            final toRest = _difference(pixels, rest, area);
            final step = _difference(pixels, previous, area);
            worstStepTile = math.max(worstStepTile, step.worstTile);
            samples.add(
              '${elapsed.inMilliseconds}ms:'
              'rest=${toRest.mean.toStringAsFixed(3)}/${toRest.worstTile.toStringAsFixed(2)},'
              'step=${step.mean.toStringAsFixed(3)}/${step.worstTile.toStringAsFixed(2)}',
            );
          }
          previous = pixels;
        }
        await t.pump(beforeEnd - elapsed);
        final last = await _frame(t);
        expect(route.animation!.isDismissed, isFalse);
        debugPrint(
          'RECT_TILE_${ipButton ? 'IP' : 'TRAFFIC'} ${samples.join(' | ')}',
        );
        await t.pump(const Duration(milliseconds: 2));
        final returned = await _frame(t);
        _expectContinuous(
          last,
          returned,
          area,
          reason: 'rounded-rect ${ipButton ? 'IP' : 'traffic'} tile handoff',
          meanTolerance: 0.5,
          tileTolerance: 2,
        );
        expect(
          worstStepTile,
          lessThanOrEqualTo(22),
          reason: 'final capsule-to-rect frames must ease smoothly',
        );
        _expectContinuous(
          rest,
          returned,
          area,
          reason: 'restored rounded-rect tile matches initial rest',
          meanTolerance: 0.25,
          tileTolerance: 1,
        );

        // Also verify mid-open dismissal returns cleanly to the rounded rect.
        await t.tap(find.byKey(tileKey));
        await t.pump();
        await t.pump(const Duration(milliseconds: 64));
        Navigator.of(t.element(find.byKey(tileKey))).pop();
        await t.pump();
        final midRoute = ModalRoute.of(
          t.element(ipButton ? find.text('IP 测试').last : find.text('流量记录')),
        )!;
        await t.pump(
          midRoute.reverseTransitionDuration - const Duration(milliseconds: 1),
        );
        final midLast = await _frame(t);
        await t.pump(const Duration(milliseconds: 2));
        final midReturned = await _frame(t);
        _expectContinuous(
          midLast,
          midReturned,
          area,
          reason: 'interrupted rounded-rect tile handoff',
          meanTolerance: 0.5,
          tileTolerance: 2,
        );
        await t.pumpAndSettle(_frameStep);
      },
    );
  }
}

class _TileState extends ChangeNotifier implements AppState {
  @override
  final ValueNotifier<int> trafficStatsRevision = ValueNotifier<int>(0);
  @override
  final TrafficUsageHistory trafficUsage = TrafficUsageHistory.memory();
  @override
  bool busy = false;
  @override
  bool running = false;
  @override
  CoreStatus get status => CoreStatus.idle;
  @override
  void dispose() {
    trafficStatsRevision.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StaticIp implements IpTestSource {
  @override
  Future<IpTestResult> run({
    required int? proxyPort,
    required bool english,
  }) async => const IpTestResult(ip: '203.0.113.8', region: 'JP');

  @override
  void cancel() {}
}
