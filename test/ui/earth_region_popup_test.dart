import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/app/settings.dart';
import 'package:mimox/app/traffic_usage.dart';
import 'package:mimox/ui/capsule/popup.dart' as capsule_ui;
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/ui/earth/earth_page.dart';
import 'package:mimox/ui/earth/globe.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/theme.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

typedef _Point = ({double lat, double lon});

class _EarthSettings extends ChangeNotifier implements AppSettings {
  @override
  String get runMode => 'rule';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A name-inferred region and one synthetic node, with no core or repository IO.
class _EarthState extends ChangeNotifier implements AppState {
  static const nodeName = 'Japan popup node';

  @override
  final AppSettings settings = _EarthSettings();
  @override
  bool get busy => false;
  @override
  bool get running => false;
  @override
  CoreStatus get status => CoreStatus.idle;
  @override
  String get activeLabel => 'Synthetic region fixture';
  @override
  int get dataRevision => 60009;
  @override
  ProxyGroup get primaryGroup =>
      const ProxyGroup('Exit', 'Selector', nodeName, [nodeName]);
  @override
  List<String> leavesOf(String group) => const [nodeName];
  @override
  List<String> chainOf(String group) => const ['Exit', nodeName];
  @override
  Map<String, int> get delays => const {nodeName: 42};
  @override
  Set<String> get testing => const {};
  @override
  Traffic traffic = const Traffic(0, 0);
  @override
  final trafficStatsRevision = ValueNotifier<int>(0);
  @override
  final trafficUsage = TrafficUsageHistory.memory();
  @override
  NetStats get stats => NetStats.zero;
  @override
  List<Traffic> get trafficHistory => const [];
  @override
  Map<String, Node> get nodeByName => const {
    nodeName: Node(
      id: 60009,
      ownerProfile: 1,
      source: 'manual',
      type: 'ss',
      upstreamName: nodeName,
      fpFull: 'synthetic-region-full',
      fpCore: 'synthetic-region-core',
      mihomoSpec: '{"type":"ss","server":"192.0.2.9","port":443}',
      caps: 0,
      engine: 'mihomo',
      favorite: false,
      hidden: false,
      stale: false,
      needsReview: false,
      sortOrder: 0,
    ),
  };

  @override
  void dispose() {
    settings.dispose();
    trafficStatsRevision.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PopupObserver extends NavigatorObserver {
  capsule_ui.AnchoredPopupRoute<dynamic>? popup;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is capsule_ui.AnchoredPopupRoute<dynamic>) popup = route;
  }
}

const _front = GlobePin(id: 'front', lat: 0, lon: 0, label: 'Country 24');
const _behind = GlobePin(id: 'behind', lat: 0, lon: 180, label: 'Hidden 2');
final _anchor = find.byKey(const ValueKey('region-anchor-front'));

Future<void> _pumpGlobe(
  WidgetTester t, {
  Size size = const Size(360, 640),
  double scale = 1,
  List<GlobePin> pins = const [_front, _behind],
  _PopupObserver? observer,
  ValueNotifier<_Point>? focus,
  ValueNotifier<double>? opacity,
  Widget Function(BuildContext, String)? panel,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(t.view.reset);
  Widget globe(_Point point) => Globe(
    key: const ValueKey('globe'),
    pins: pins,
    home: (lat: 0, lon: 0),
    focus: point,
    showArc: false,
    overlayOpacity: opacity,
    popupBuilder:
        panel ??
        (context, id) => SizedBox(
          key: const ValueKey('region-panel'),
          width: 380,
          height: 220,
          child: Text('Nodes: $id'),
        ),
  );
  await t.pumpWidget(
    MaterialApp(
      theme: buildMimoTheme(Brightness.dark, space: true),
      navigatorObservers: [?observer],
      localizationsDelegates: const [MimoUiLocalizationsDelegate()],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: PrismBridge(child: child!),
      ),
      home: Scaffold(
        body: SafeArea(
          child: focus == null
              ? globe((lat: 0, lon: 0))
              : ValueListenableBuilder<_Point>(
                  valueListenable: focus,
                  builder: (context, point, _) => globe(point),
                ),
        ),
      ),
    ),
  );
  await t.pump();
}

void main() {
  for (final size in [const Size(390, 844), const Size(1200, 900)]) {
    testWidgets('telemetry updates rates without rebuilding globe at $size', (
      t,
    ) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final state = _EarthState();
      await t.pumpWidget(
        ProviderScope(
          overrides: [appStateProvider.overrideWith((ref) => state)],
          child: MaterialApp(
            theme: buildMimoTheme(Brightness.dark, space: true),
            localizationsDelegates: const [MimoUiLocalizationsDelegate()],
            builder: (context, child) => PrismBridge(child: child!),
            home: const Scaffold(body: EarthPage()),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      final globe = t.widget<Globe>(find.byType(Globe));
      state.traffic = const Traffic(123, 456);
      state.trafficStatsRevision.value++;
      await t.pump();
      expect(find.text('123 B/s'), findsOneWidget);
      expect(find.text('456 B/s'), findsOneWidget);
      expect(t.widget<Globe>(find.byType(Globe)), same(globe));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('real Earth region popup keeps badge and Prism row typography', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final observer = _PopupObserver();
    await t.pumpWidget(
      ProviderScope(
        overrides: [appStateProvider.overrideWith((ref) => _EarthState())],
        child: MaterialApp(
          theme: buildMimoTheme(Brightness.dark, space: true),
          navigatorObservers: [observer],
          localizationsDelegates: const [MimoUiLocalizationsDelegate()],
          builder: (context, child) => PrismBridge(child: child!),
          home: const Scaffold(body: EarthPage()),
        ),
      ),
    );
    // Let the actual page finish its initial layout and focus projection.
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    final capsule = find.byKey(const ValueKey('region-anchor-JP'));
    expect(capsule.hitTestable(), findsOneWidget);
    await t.tap(capsule);
    await t.pump();
    await t.pump(const Duration(milliseconds: 120));
    final route = observer.popup!;
    expect(route.animation!.status, AnimationStatus.forward);

    void expectTypography() {
      final panel = find.byType(CustomScrollView);
      final badge = find.descendant(of: panel, matching: find.text('JP'));
      final node = find.descendant(
        of: panel,
        matching: find.text(_EarthState.nodeName),
      );
      expect(badge, findsOneWidget);
      expect(node, findsOneWidget);
      final badgeContext = t.element(badge);
      final material = Theme.of(badgeContext);
      final body = material.textTheme.bodyMedium!;
      expect(
        DefaultTextStyle.of(badgeContext).style,
        body.copyWith(color: material.colorScheme.onSurface),
      );
      final badgeSpan = t
          .widget<RichText>(
            find.descendant(of: badge, matching: find.byType(RichText)),
          )
          .text;
      expect(badgeSpan.style!.fontFamily, body.fontFamily);
      expect(badgeSpan.style!.fontSize, 12);
      expect(
        badgeSpan.style!.decoration ?? TextDecoration.none,
        TextDecoration.none,
      );
      final nodeContext = t.element(node);
      final prismBody = prism.AppTextStyle.body
          .of(nodeContext)
          .copyWith(color: prism.Theme.of(nodeContext).colorScheme.onSurface);
      final nodeSpan = t
          .widget<RichText>(
            find.descendant(of: node, matching: find.byType(RichText)),
          )
          .text;
      expect(DefaultTextStyle.of(nodeContext).style, prismBody);
      expect(nodeSpan.style!.fontSize, prism.AppTextStyle.body.size);
      expect(nodeSpan.style!.fontFamily, prismBody.fontFamily);
      expect(
        nodeSpan.style!.decoration ?? TextDecoration.none,
        TextDecoration.none,
      );
    }

    expectTypography();
    await t.pump(const Duration(milliseconds: 600));
    expect(route.animation!.status, AnimationStatus.completed);
    expectTypography();
    expect(
      find.ancestor(
        of: find.byType(CustomScrollView),
        matching: find.byType(capsule_ui.PopupPanelSurface),
      ),
      findsOneWidget,
    );
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 120));
    expect(route.animation!.status, AnimationStatus.reverse);
    expectTypography();
    await t.pump(const Duration(milliseconds: 700));
    expect(find.byType(CustomScrollView), findsNothing);
    expect(capsule.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('country capsule shares marker projection and hides the back', (
    t,
  ) async {
    await _pumpGlobe(t);
    final globe = t.getRect(find.byKey(const ValueKey('globe')));
    final capsule = t.getRect(_anchor);
    expect(capsule.left, closeTo(globe.center.dx + 10, 0.01));
    expect(capsule.center.dy, closeTo(globe.center.dy, 0.01));
    expect(find.text('Hidden 2'), findsNothing);
    expect(
      find.descendant(of: _anchor, matching: find.byType(prism.LiquidGlass)),
      findsNothing,
    );
    expect(
      find.descendant(of: _anchor, matching: find.byType(prism.PressSurface)),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'native opening freezes its source until the reverse morph lands',
    (t) async {
      final observer = _PopupObserver();
      final focus = ValueNotifier<_Point>((lat: 0, lon: 0));
      addTearDown(focus.dispose);
      var builds = 0;
      await _pumpGlobe(
        t,
        observer: observer,
        focus: focus,
        panel: (context, id) {
          builds++;
          return const SizedBox(
            key: ValueKey('region-panel'),
            width: 280,
            height: 200,
            child: Text('Region nodes'),
          );
        },
      );
      expect(
        builds,
        0,
        reason: 'node panel must remain lazy during globe frames',
      );
      await t.pump(const Duration(milliseconds: 300));
      final source = t.getRect(_anchor);
      final press = await t.startGesture(source.center);
      await t.pump();
      final route = observer.popup!;
      expect(find.byKey(const ValueKey('region-panel')), findsOneWidget);
      expect(route.sourceImage, isNotNull);
      expect(route.anchorOf(), source);
      await press.up();
      focus.value = (lat: 0, lon: 70);
      await t.pump(const Duration(milliseconds: 120));
      expect(route.anchorOf(), source);
      await t.pump(const Duration(milliseconds: 600));
      expect(route.anchorOf(), source);
      final settledBuilds = builds;
      await t.pump(const Duration(seconds: 1));
      expect(
        builds,
        settledBuilds,
        reason: 'globe ticks must not rebuild the panel',
      );
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 180));
      expect(route.anchorOf(), source);
      await t.pump(const Duration(milliseconds: 700));
      expect(find.byKey(const ValueKey('region-panel')), findsNothing);
      await t.pump(const Duration(milliseconds: 100));
      expect(t.getRect(_anchor).left, isNot(closeTo(source.left, 0.1)));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'marker taps open the actual country capsule and back can reopen it',
    (t) async {
      final observer = _PopupObserver();
      await _pumpGlobe(t, observer: observer);
      final globe = t.getRect(find.byKey(const ValueKey('globe')));
      await t.tapAt(globe.center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(observer.popup!.anchorOf(), t.getRect(_anchor));
      expect(find.text('Nodes: front'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 700));
      expect(_anchor.hitTestable(), findsOneWidget);
      await t.tap(_anchor);
      await t.pump();
      await t.pump(const Duration(milliseconds: 120));
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 700));
      expect(_anchor.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'immediate cancellation before lazy content builds releases the source',
    (t) async {
      final observer = _PopupObserver();
      final focus = ValueNotifier<_Point>((lat: 0, lon: 0));
      addTearDown(focus.dispose);
      var panelBuilds = 0;
      await _pumpGlobe(
        t,
        observer: observer,
        focus: focus,
        panel: (context, id) {
          panelBuilds++;
          return const SizedBox(
            key: ValueKey('region-panel'),
            width: 280,
            height: 200,
            child: Text('Region nodes'),
          );
        },
      );
      final source = t.getRect(_anchor);
      final press = await t.startGesture(source.center);
      await press.up();
      final cancelled = observer.popup!;
      expect(panelBuilds, 0);
      expect(cancelled.anchorOf(), source);
      // maybePop consults ModalRoute.willPop, whose scope needs a first frame.
      // Direct cancellation exercises the pushed route before that lazy build.
      cancelled.navigator!.pop();
      focus.value = (lat: 0, lon: 20);
      await t.pump();
      await t.pump(const Duration(milliseconds: 700));
      expect(panelBuilds, 0);
      expect(find.byKey(const ValueKey('region-panel')), findsNothing);
      expect(_anchor.hitTestable(), findsOneWidget);
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 100));
      expect(
        (t.getRect(_anchor).center - source.center).distance,
        greaterThan(1),
        reason:
            'cancelling before the builder must release deferred globe focus',
      );
      await t.tap(_anchor);
      await t.pump();
      expect(find.byKey(const ValueKey('region-panel')), findsOneWidget);
      expect(panelBuilds, greaterThan(0));
      expect(observer.popup, isNot(same(cancelled)));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('large text stays inside narrow globe and native safe bounds', (
    t,
  ) async {
    await _pumpGlobe(t, size: const Size(280, 480), scale: 2.5);
    final globe = t.getRect(find.byKey(const ValueKey('globe')));
    expect(globe.contains(t.getRect(_anchor).topLeft), isTrue);
    expect(globe.contains(t.getRect(_anchor).bottomRight), isTrue);
    await t.tap(_anchor);
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    final panel = t.getRect(find.byKey(const ValueKey('region-panel')));
    expect(panel.left, greaterThanOrEqualTo(0));
    expect(panel.right, lessThanOrEqualTo(280));
    expect(panel.top, greaterThanOrEqualTo(24));
    expect(panel.bottom, lessThanOrEqualTo(456));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'layout fade blocks opening while globe drag and pinch still project labels',
    (t) async {
      final opacity = ValueNotifier<double>(0.5);
      addTearDown(opacity.dispose);
      await _pumpGlobe(t, opacity: opacity);
      await t.tapAt(t.getCenter(_anchor));
      await t.pump();
      expect(find.byKey(const ValueKey('region-panel')), findsNothing);
      opacity.value = 1;
      await t.pump();
      final before = t.getRect(_anchor);
      final drag = await t.startGesture(const Offset(100, 430));
      await drag.moveBy(const Offset(20, 0));
      await t.pump();
      await drag.moveBy(const Offset(20, 0));
      await t.pump();
      await drag.up();
      await t.pump();
      final after = t.getRect(_anchor);
      expect((after.center - before.center).distance, greaterThan(1));
      expect(find.byKey(const ValueKey('region-panel')), findsNothing);

      // At a non-central longitude, zoom changes the projected capsule radius.
      final globe = t.getRect(find.byKey(const ValueKey('globe')));
      final a = await t.startGesture(globe.center + const Offset(-35, 90));
      final b = await t.startGesture(globe.center + const Offset(35, 90));
      await t.pump();
      await a.moveBy(const Offset(-35, 0));
      await b.moveBy(const Offset(35, 0));
      await t.pump();
      final zoomed = t.getRect(_anchor);
      expect(
        (zoomed.center.dx - globe.center.dx).abs(),
        greaterThan(math.max(1, (after.center.dx - globe.center.dx).abs())),
      );
      await a.up();
      await b.up();
      expect(t.takeException(), isNull);
    },
  );
}
