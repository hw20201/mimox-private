import 'dart:ui' as ui;
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/ip_test.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/app/settings.dart';
import 'package:mimox/app/traffic_usage.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/common.dart';
import 'package:mimox/ui/earth/earth_page.dart';
import 'package:mimox/ui/earth/globe.dart';
import 'package:mimox/ui/earth/ip_test_button.dart';
import 'package:mimox/ui/earth/traffic_usage_panel.dart';
import 'package:mimox/ui/jelly_motion.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/profile_panels.dart';
import 'package:mimox/ui/profile_picker.dart';
import 'package:mimox/ui/theme.dart';
import 'package:mimox/ui/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

class _Settings extends ChangeNotifier implements AppSettings {
  @override
  String get runMode => 'rule';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EmptyProfiles implements ProfileRepo {
  @override
  Future<List<int>> libraryPickIds() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HomeState extends ChangeNotifier implements AppState {
  @override
  final ValueNotifier<int> trafficStatsRevision = ValueNotifier<int>(0);
  @override
  final TrafficUsageHistory trafficUsage = TrafficUsageHistory.memory();
  @override
  final AppSettings settings = _Settings();
  @override
  bool busy = false;
  @override
  bool running = false;
  @override
  CoreStatus get status =>
      CoreStatus(running ? CoreState.running : CoreState.idle);
  @override
  String get activeLabel => 'Preview profile';
  @override
  final ProfileRepo repo = _EmptyProfiles();
  @override
  List<Profile> get profiles => const [];
  @override
  Profile? get active => null;
  @override
  int get dataRevision => 91209;
  @override
  ProxyGroup get primaryGroup => const ProxyGroup(
    'Exit',
    'Selector',
    'Japan 01',
    ['Japan 01', 'Singapore 01', 'Hong Kong 01'],
  );
  @override
  List<String> leavesOf(String group) => const [
    'Japan 01',
    'Singapore 01',
    'Hong Kong 01',
  ];
  @override
  List<String> chainOf(String group) => const ['Exit', 'Japan 01'];
  @override
  Map<String, Node> get nodeByName => const {};
  @override
  Map<String, int> get delays => const {};
  @override
  Set<String> get testing => const {};
  @override
  Traffic traffic = const Traffic(15360, 2621440);
  @override
  NetStats stats = const NetStats(1048576, 25165824, 7);
  @override
  List<Traffic> get trafficHistory => const [];
  int starts = 0;
  int stops = 0;
  @override
  Future<void> connect() async => starts++;
  @override
  Future<void> disconnect() async => stops++;
  @override
  void dispose() {
    trafficStatsRevision.dispose();
    settings.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _IpSource implements IpTestSource {
  _IpSource(this.result);
  final IpTestResult result;
  int calls = 0;
  int cancels = 0;

  @override
  Future<IpTestResult> run({
    required int? proxyPort,
    required bool english,
  }) async {
    calls++;
    return result;
  }

  @override
  void cancel() => cancels++;
}

const _rates = ValueKey('earth-rates');
const _totals = ValueKey('earth-totals');

Future<_HomeState> _pump(
  WidgetTester t, {
  Size size = const Size(393, 852),
  double scale = 1,
  bool english = false,
  IpTestSource Function()? ipTestSource,
}) async {
  final state = _HomeState();
  await state.trafficUsage.record(state.stats);
  L10n.english = english;
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.view.padding = const FakeViewPadding(top: 30, bottom: 96);
  addTearDown(t.view.reset);
  addTearDown(() async {
    await t.pumpWidget(const SizedBox());
    L10n.english = false;
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        appStateProvider.overrideWith((ref) => state),
        if (ipTestSource != null)
          ipTestRequestProvider.overrideWith((ref) => ipTestSource),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildMimoTheme(Brightness.dark, space: true),
        localizationsDelegates: const [MimoUiLocalizationsDelegate()],
        builder: (context, child) => RepaintBoundary(
          key: const ValueKey('scene'),
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: PrismBridge(
              child: prism.LiquidGlassHost(enabled: true, child: child!),
            ),
          ),
        ),
        home: const Scaffold(body: EarthPage()),
      ),
    ),
  );
  await t.pump();
  await t.pump(const Duration(seconds: 2));
  await t.pump();
  return state;
}

// A hit test alone misses a globe painted outside its layout bounds.
Future<int> _brightLabelPixels(WidgetTester t, Rect rect) async {
  final scene = t.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('scene')),
  );
  final image = await scene.toImage();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    var count = 0;
    for (var y = rect.top.ceil(); y < rect.bottom.floor(); y++) {
      for (var x = rect.left.ceil(); x < rect.right.floor(); x++) {
        final i = (y * image.width + x) * 4;
        if (bytes.getUint8(i) > 185 &&
            bytes.getUint8(i + 1) > 185 &&
            bytes.getUint8(i + 2) > 185) {
          count++;
        }
      }
    }
    return count;
  } finally {
    image.dispose();
  }
}

Future<void> _capture(WidgetTester tester, String name) async {
  final root = Platform.environment['MIMOX_REVIEW_ARTIFACTS'];
  if (root == null) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('scene')),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final directory = Directory(root);
      await directory.create(recursive: true);
      await File('${directory.path}/$name.png')
          .writeAsBytes(data.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  setUpAll(() async {
    await Globe.preload();
    if (Platform.environment['MIMOX_REVIEW_ARTIFACTS'] == null) return;
    final icons = Platform.environment['MIMOX_REVIEW_ICONS'];
    if (icons != null) {
      await (FontLoader(
        'MaterialIcons',
      )..addFont(File(icons).readAsBytes().then(ByteData.sublistView))).load();
    }
    final font = Platform.environment['MIMOX_REVIEW_FONT'];
    if (font != null) {
      await (FontLoader(
        'Roboto',
      )..addFont(File(font).readAsBytes().then(ByteData.sublistView))).load();
    }
  });

  testWidgets(
    'IP panel stays open across traffic updates and shows the request snapshot',
    (t) async {
      final source = _IpSource(
        const IpTestResult(
          ip: '203.0.113.8',
          region: '日本 · 東京',
          isp: 'Example ISP',
        ),
      );
      final state = await _pump(t, ipTestSource: () => source);
      final button = find.byType(IpTestButton);
      expect(button, findsOneWidget);
      if (Platform.environment['MIMOX_REVIEW_ARTIFACTS'] != null) {
        for (var frame = 0; frame < 14; frame++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        await _capture(t, 'mimox-1.0.27-home');
      }
      await t.tap(button);
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(source.calls, 1);
      expect(find.text('203.0.113.8'), findsOneWidget);
      expect(find.text('日本 · 東京'), findsOneWidget);
      expect(find.text('Example ISP'), findsOneWidget);
      final power = t.widget<PowerOrb>(find.byType(PowerOrb));
      state.traffic = const Traffic(30720, 5242880);
      state.stats = const NetStats(2097152, 29360128, 9);
      await state.trafficUsage.record(state.stats);
      state.trafficStatsRevision.value++;
      await t.pump();
      expect(find.text('203.0.113.8'), findsOneWidget);
      expect(source.calls, 1);
      expect(t.widget<PowerOrb>(find.byType(PowerOrb)), same(power));
      final route = ModalRoute.of(t.element(find.text('203.0.113.8')))!;
      expect(route.animation!.status, AnimationStatus.completed);
      await _capture(t, 'mimox-1.0.27-ip-panel');
      await t.tap(find.byIcon(Icons.close_rounded));
      await t.pump();
      expect(route.animation!.status, AnimationStatus.reverse);
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(find.text('203.0.113.8'), findsNothing);
      expect(source.cancels, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'today opens hourly usage, selectable bars and past week/month totals',
    (t) async {
      final state = await _pump(t);
      final history = state.trafficUsage;
      final today = DateTime.now();
      const mb = 1024 * 1024;
      await history.resetCoreCounters();
      for (var d = 12; d >= 1; d--) {
        await history.record(
          NetStats((13 - d) * mb, (13 - d) * (13 - d) * mb, 0),
          observedAt: DateTime(today.year, today.month, today.day - d, 12),
        );
      }
      await history.resetCoreCounters();
      for (var h = 0; h < 8; h++) {
        await history.record(
          NetStats((h + 1) * 2 * mb, (h + 1) * (h + 1) * mb, 0),
          observedAt: DateTime(today.year, today.month, today.day, h),
        );
      }
      state.stats = NetStats.zero;
      state.trafficStatsRevision.value++;
      await t.pump();
      expect(find.text('105 MB'), findsOneWidget);
      final tile = find.byKey(_totals);
      Future<void> press(Finder button) async {
        await t.tap(button);
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        await t.pump();
      }

      await t.drag(tile, const Offset(-40, 6));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(find.text('流量记录'), findsNothing);
      await press(tile);
      final total = find.byKey(const ValueKey('usage-total'));
      String shown() => t.widget<Text>(total).data!;
      expect(find.text('流量记录'), findsOneWidget);
      expect(find.text('今天'), findsOneWidget);
      expect(shown(), '105 MB');
      await _capture(t, 'mimox-1.0.27-day');
      final hour = today.hour == 6 ? 5 : 6;
      await press(find.byKey(ValueKey('usage-bar-$hour')));
      expect(shown(), hour == 5 ? '13.0 MB' : '15.0 MB');
      await press(find.byKey(const ValueKey('usage-previous')));
      expect(find.text('昨天'), findsOneWidget);
      expect(shown(), '24.0 MB');
      await press(find.byKey(const ValueKey('usage-next')));
      expect(shown(), '105 MB');
      await press(find.text('周').first);
      expect(find.text('本周'), findsOneWidget);
      expect(
        shown(),
        fmtBytes(history.report(period: TrafficUsagePeriod.week).total),
      );
      await _capture(t, 'mimox-1.0.27-week');
      await press(find.text('月').first);
      expect(find.text('本月'), findsOneWidget);
      expect(
        shown(),
        fmtBytes(history.report(period: TrafficUsagePeriod.month).total),
      );
      await _capture(t, 'mimox-1.0.27-month');
      await press(find.byKey(const ValueKey('usage-previous')));
      expect(find.text('上月'), findsOneWidget);
      await press(find.byKey(const ValueKey('usage-previous')));
      expect(find.text('这个时段还没有流量记录'), findsOneWidget);
      await press(find.byIcon(Icons.close_rounded));
      expect(find.text('流量记录'), findsNothing);
      expect((state.starts, state.stops), (0, 0));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('large English history fits a narrow screen', (t) async {
    await _pump(t, size: const Size(320, 640), english: true, scale: 2);
    await t.tap(find.byKey(const ValueKey('traffic-usage-anchor')));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(find.text('Traffic history'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded).hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('zoomed earth paints behind the profile label', (t) async {
    await _pump(t, size: const Size(393, 760));
    for (var i = 0; i < 15; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final label = find.text('Preview profile');
    final rect = t.getRect(label);
    final before = await t.runAsync(() => _brightLabelPixels(t, rect));
    expect(before, greaterThan(20));
    final center = t.getCenter(find.byType(Globe)) + const Offset(0, 80);
    final marker = find.byKey(const ValueKey('region-anchor-JP'));
    final initialPosition = t.getCenter(marker);
    final left = await t.startGesture(center - const Offset(30, 0));
    final right = await t.startGesture(center + const Offset(30, 0));
    await t.pump();
    await left.moveBy(const Offset(-20, 0));
    await right.moveBy(const Offset(20, 0));
    await t.pump(const Duration(milliseconds: 32));
    await left.moveBy(const Offset(-130, 0));
    await right.moveBy(const Offset(130, 0));
    await t.pump(const Duration(milliseconds: 50));
    await left.moveBy(const Offset(-100, 0));
    await right.moveBy(const Offset(100, 0));
    await t.pump(const Duration(milliseconds: 32));
    await left.up();
    await right.up();
    await t.pump(const Duration(milliseconds: 50));
    expect(t.getRect(label), rect);
    final after = await t.runAsync(() => _brightLabelPixels(t, rect));
    expect((t.getCenter(marker) - initialPosition).distance, greaterThan(15));
    expect(after, greaterThan(before! * .8));
    await _capture(t, 'mimox-1.0.27-zoom');
    await t.tap(find.byType(ProfilePickerButton));
    await t.pump();
    expect(find.byType(ProfilePanelFrame), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byIcon(Icons.close_rounded));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(ProfilePanelFrame), findsNothing);
    expect(find.byType(PowerOrb).hitTestable(), findsOneWidget);
    final globe = t.state(find.byType(Globe));
    for (final size in [const Size(760, 393), const Size(393, 760)]) {
      t.view.physicalSize = size;
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      expect(t.state(find.byType(Globe)), same(globe));
      expect(find.byType(ProfilePickerButton).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    }
  });
  testWidgets('split screen keeps home controls visible and mounted', (
    t,
  ) async {
    await _pump(t);
    final controls = [
      find.byType(PowerOrb),
      find.byType(TrafficUsageButton),
      find.byType(IpTestButton),
      find.byType(ProfilePickerButton),
    ];
    final initial = controls.map(t.element).toList();
    final rates = t.element(find.byKey(_rates));
    final replaced = <String>[];
    final hidden = <String>[];
    for (final size in const [
      Size(393, 550),
      Size(393, 520),
      Size(393, 420),
      Size(393, 360),
      Size(760, 393),
      Size(1000, 700),
      Size(540, 880),
      Size(393, 852),
    ]) {
      t.view.physicalSize = size;
      await t.pump(const Duration(milliseconds: 16));
      for (var i = 0; i < controls.length; i++) {
        final element = t.element(controls[i]);
        final label = '$size ${element.widget.runtimeType}';
        if (element != initial[i]) replaced.add(label);
        element.visitAncestorElements((ancestor) {
          final widget = ancestor.widget;
          if (widget is Opacity && widget.opacity < 1) hidden.add(label);
          return widget is! EarthPage;
        });
      }
      if (size.height == 550) {
        expect(t.element(find.byKey(_rates)), same(rates));
      }
      await t.pump(const Duration(milliseconds: 16));
      expect(t.takeException(), isNull);
    }
    expect(hidden, isEmpty);
    expect(replaced, isEmpty);
    expect(find.byType(PowerOrb).hitTestable(), findsOneWidget);
  });

  testWidgets(
    'home keeps a named glass picker and puts live readouts beside power',
    (t) async {
      final state = await _pump(t);
      expect(find.text('未连接'), findsNothing);
      expect(find.text('拖动地球，点地标选择节点'), findsNothing);
      expect(
        t.widget<ProfilePickerButton>(find.byType(ProfilePickerButton)).label,
        'Preview profile',
      );
      final power = t.getRect(find.byType(PowerOrb));
      final rates = t.getRect(find.byKey(_rates));
      final totals = t.getRect(find.byKey(_totals));
      expect(rates.right, lessThan(power.left));
      expect(totals.left, greaterThan(power.right));
      expect(rates.center.dy, closeTo(power.center.dy, 1));
      final ip = t.getRect(find.byType(IpTestButton));
      expect(totals.top, closeTo(rates.top, 1));
      expect(ip.bottom, closeTo(rates.bottom, 1));
      expect(ip.left, closeTo(totals.left, 1));
      expect(ip.width, closeTo(totals.width, 1));
      expect(ip.top, greaterThan(totals.bottom));
      expect(ip.height, greaterThanOrEqualTo(48));
      expect(find.text('连接数'), findsNothing);
      expect(find.text('IP 测试'), findsOneWidget);
      final orb = t.widget<PowerOrb>(find.byType(PowerOrb));
      expect(find.text('15.0 KB/s'), findsOneWidget);
      expect(find.text('2.5 MB/s'), findsOneWidget);
      expect(find.text('25.0 MB'), findsOneWidget);
      expect(find.text('7'), findsNothing);
      final globe = t.widget<Globe>(find.byType(Globe));
      state.traffic = const Traffic(30720, 5242880);
      state.stats = const NetStats(2097152, 29360128, 9);
      await state.trafficUsage.record(state.stats);
      state.trafficStatsRevision.value++;
      await t.pump();
      expect(identical(t.widget<Globe>(find.byType(Globe)), globe), isTrue);
      expect(find.text('30.0 KB/s'), findsOneWidget);
      expect(find.text('5.0 MB/s'), findsOneWidget);
      expect(find.text('30.0 MB'), findsOneWidget);
      expect(find.text('9'), findsNothing);
      expect(t.widget<PowerOrb>(find.byType(PowerOrb)), same(orb));
      state.running = true;
      state.notifyListeners();
      await t.pump();
      expect(find.text('已连接'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  for (final size in [const Size(320, 700), const Size(393, 852)]) {
    testWidgets('small home keeps both panels readable at 2x text in $size', (
      t,
    ) async {
      await _pump(t, size: size, scale: 2, english: true);
      expect(find.byKey(_rates), findsOneWidget);
      expect(find.byKey(_totals), findsOneWidget);
      expect(t.getRect(find.byKey(_rates)).left, greaterThanOrEqualTo(0));
      expect(
        t.getRect(find.byKey(_totals)).right,
        lessThanOrEqualTo(size.width),
      );
      final picker = find.byType(ProfilePickerButton);
      expect(t.getRect(picker).right, lessThanOrEqualTo(size.width));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'dragging a glass readout springs back without starting the core',
    (t) async {
      final state = await _pump(t);
      final panel = find.byKey(_rates);
      final motion = find.descendant(
        of: panel,
        matching: find.byType(JellyMotion),
      );
      final before = t.getCenter(
        find.descendant(of: motion, matching: find.text('15.0 KB/s')),
      );
      final drag = await t.startGesture(t.getCenter(panel));
      await drag.moveBy(const Offset(35, 8));
      await t.pump();
      final held = t.getCenter(find.text('15.0 KB/s'));
      expect(held.dx, greaterThan(before.dx));
      await drag.up();
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      expect(
        (t.getCenter(find.text('15.0 KB/s')) - before).distance,
        lessThan(0.1),
      );
      expect(state.starts, 0);
      expect(state.stops, 0);
      expect(t.takeException(), isNull);
    },
  );
}
