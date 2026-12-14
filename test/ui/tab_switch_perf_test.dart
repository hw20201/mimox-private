import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/ui/dock/navigation_dock.dart';
import 'package:mimox/ui/earth/earth_page.dart';
import 'package:mimox/ui/earth/globe.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/settings_page.dart';
import 'package:mimox/ui/shell.dart';
import 'package:mimox/ui/theme.dart';
import 'package:mimox/ui/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Core extends CoreController {
  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => false;
  @override
  Future<bool> start(StartRequest request) async => false;
  @override
  Future<void> stop({String? traceId}) async {}
  @override
  Future<String?> validate(String yaml) async => null;
  @override
  Future<String?> reload(String yaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
}

void main() {
  testWidgets('tab motion reuses settings and the outgoing globe paint', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({'ui.lang': 'zh'});
    final dir = Directory.systemTemp.createTempSync('mimox-tabs-');
    late AppState state;
    await t.runAsync(() async {
      state = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: _Core(),
        prefs: await SharedPreferences.getInstance(),
        dataDir: dir,
      );
    });
    t.view.physicalSize = const Size(420, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => state.db.close());
      dir.deleteSync(recursive: true);
    });
    await t.pumpWidget(
      ProviderScope(
        overrides: [appStateProvider.overrideWith((ref) => state)],
        child: MaterialApp(
          theme: buildMimoTheme(Brightness.dark, space: true),
          builder: (context, child) => PrismBridge(child: child!),
          home: const HomeShell(),
        ),
      ),
    );
    Future<void> select(int tab) async {
      final r = t.getRect(find.byType(NavigationDock));
      await t.tapAt(
        Offset(r.left + 25 + (r.width - 50) * (tab + 0.5) / 3, r.bottom - 52),
      );
      await t.pump();
    }

    // Warm both pages before sampling the same retained elements.
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final globe = t.state(find.byType(Globe));
    await select(2);
    await t.pump(const Duration(milliseconds: 500));
    final settings = find.byType(SettingsPage);
    final elements = find
        .descendant(of: settings, matching: find.byWidgetPredicate((_) => true))
        .evaluate()
        .toSet();
    final page = t.element(settings);
    await select(0);
    await t.pump(const Duration(milliseconds: 500));
    final sphere = t.renderObject<RenderCustomPaint>(
      find
          .descendant(
            of: find.byType(Globe),
            matching: find.byType(CustomPaint),
          )
          .first,
    );
    var builds = 0;
    var paints = 0;
    var shells = 0;
    final previousBuild = debugOnRebuildDirtyWidget;
    final previousPaint = debugOnProfilePaint;
    try {
      debugOnRebuildDirtyWidget = (element, built) {
        if (elements.contains(element)) builds++;
        if (element.widget is HomeShell) shells++;
      };
      debugOnProfilePaint = (object) {
        if (identical(object, sphere)) paints++;
      };
      state.notifyListeners();
      await t.pump();
      final notifyBuilds = shells;
      await select(2);
      builds = paints = 0;
      for (var i = 0; i < 15; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      debugPrint(
        '15 frames: settings rebuilds=$builds, globe paints=$paints, shell builds on notification=$notifyBuilds',
      );
      expect(t.element(settings), same(page));
      expect(builds, 0);
      expect(paints, 0);
      expect(notifyBuilds, 0);
      paints = 0;
      await select(0);
      await t.pump(const Duration(milliseconds: 100));
      expect(t.state(find.byType(Globe)), same(globe));
      expect(paints, greaterThan(0));
      await t.pump(const Duration(milliseconds: 400));
      final earth = t.state(find.byType(EarthPage));
      final power = find.descendant(
        of: find.byType(EarthPage, skipOffstage: false),
        matching: find.byType(PowerOrb, skipOffstage: false),
        skipOffstage: false,
      );
      final orb = t.state(power);
      await select(2);
      await t.pump(const Duration(milliseconds: 500));
      // Going wide changes the navigation but not Earth's set of pages.
      for (final size in [const Size(1000, 700), const Size(420, 900)]) {
        t.view.physicalSize = size;
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(t.element(settings), same(page));
        expect(
          t.state(find.byType(EarthPage, skipOffstage: false)),
          same(earth),
        );
        expect(t.state(power), same(orb));
      }
      await select(0);
      await t.pump(const Duration(milliseconds: 500));
      expect(t.state(power.hitTestable()), same(orb));
    } finally {
      debugOnRebuildDirtyWidget = previousBuild;
      debugOnProfilePaint = previousPaint;
    }
  });
}
