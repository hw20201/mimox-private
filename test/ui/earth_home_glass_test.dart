import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/app/settings.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/earth/earth_page.dart';
import 'package:mimox/ui/earth/globe.dart';
import 'package:mimox/ui/jelly_motion.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/profile_picker.dart';
import 'package:mimox/ui/theme.dart';
import 'package:mimox/ui/widgets.dart';

class _Settings extends ChangeNotifier implements AppSettings {
  @override
  String get runMode => 'rule';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HomeState extends ChangeNotifier implements AppState {
  @override
  final trafficStatsRevision = ValueNotifier<int>(0);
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

const _rates = ValueKey('earth-rates');
const _totals = ValueKey('earth-totals');

Future<_HomeState> _pump(
  WidgetTester t, {
  Size size = const Size(393, 852),
  double scale = 1,
  bool english = false,
}) async {
  final state = _HomeState();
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
      overrides: [appStateProvider.overrideWith((ref) => state)],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildMimoTheme(Brightness.dark, space: true),
        localizationsDelegates: const [MimoUiLocalizationsDelegate()],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: PrismBridge(child: child!),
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

void main() {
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
      expect(totals.center.dy, closeTo(power.center.dy, 1));
      expect(find.text('15.0 KB/s'), findsOneWidget);
      expect(find.text('2.5 MB/s'), findsOneWidget);
      expect(find.text('25.0 MB'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      final globe = t.widget<Globe>(find.byType(Globe));
      state.traffic = const Traffic(30720, 5242880);
      state.stats = const NetStats(2097152, 29360128, 9);
      state.trafficStatsRevision.value++;
      await t.pump();
      expect(identical(t.widget<Globe>(find.byType(Globe)), globe), isTrue);
      expect(find.text('30.0 KB/s'), findsOneWidget);
      expect(find.text('5.0 MB/s'), findsOneWidget);
      expect(find.text('30.0 MB'), findsOneWidget);
      expect(find.text('9'), findsOneWidget);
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
