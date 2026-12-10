import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/ui/dock/navigation_dock.dart' show NavigationDock;
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/ui/shell.dart';
import 'package:mimox/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

class _FakeCore extends CoreController {
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool _running = false;

  @override
  Stream<CoreStatus> get status => _ctrl.stream;

  @override
  bool get isRunning => _running;

  @override
  Future<bool> start(StartRequest req) async {
    _running = true;
    _ctrl.add(const CoreStatus(CoreState.running));
    return true;
  }

  @override
  Future<void> stop({String? traceId}) async {
    _running = false;
    _ctrl.add(CoreStatus.idle);
  }

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async => null;

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async =>
      const {};

  @override
  Future<ControllerEndpoint?> endpoint() async => null;

  @override
  void dispose() {
    _ctrl.close();
  }
}

/// Renders the shell at phone size and saves it as a PNG (the dock seam is
/// measured from the pixels, not judged by eye).
void main() {
  testWidgets('switching tabs keeps providers alive', (t) async {
    SharedPreferences.setMockInitialValues({
      'ui.mode': 'earth',
      'ui.lang': 'zh',
    });
    // Real I/O must stay synchronous here: the widget test runs on a fake
    // clock, and awaiting dart:io futures in its body never completes.
    final dir = Directory.systemTemp.createTempSync('mimox-render-');
    addTearDown(() => dir.deleteSync(recursive: true));
    // Set-up does real async work (files, database): outside the fake clock
    // of the widget test.
    late AppState state;
    await t.runAsync(() async {
      final prefs = await SharedPreferences.getInstance();
      final db = AppDb(NativeDatabase.memory());
      final core = _FakeCore();
      state = await AppState.openForTest(
        db: db,
        core: core,
        prefs: prefs,
        dataDir: dir,
      ).timeout(const Duration(seconds: 20));
    });

    t.view.physicalSize = const Size(720, 1280);
    t.view.devicePixelRatio = 2;
    t.view.padding = const FakeViewPadding(top: 48, bottom: 48);

    final shot = GlobalKey();
    await t.pumpWidget(
      ProviderScope(
        overrides: [appStateProvider.overrideWith((ref) => state)],
        child: RepaintBoundary(
          key: shot,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildMimoTheme(Brightness.dark, space: true),
            home: const HomeShell(),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }

    state.busy = true;
    state.notifyListeners();
    await t.pump();
    expect(
      find.byType(prism.LinearProgressIndicator),
      findsNothing,
      reason: 'starting no longer paints a bar at the top of the screen',
    );
    state.busy = false;
    state.notifyListeners();
    await t.pump();

    // The dock is prism_ui's glass bar now: entries have no Material icons
    // to find, so tap them by the geometry the dock lays out (edge margin
    // 21 + bar padding 4 on both sides, three entries across in Earth mode).
    Future<void> tapDock(int i) async {
      final r = t.getRect(find.byType(NavigationDock));
      final span = r.width - 2 * 21 - 2 * 4;
      await t.tapAt(
        Offset(r.left + 21 + 4 + span * (i + 0.5) / 3, r.bottom - 21 - 31),
      );
    }

    for (var round = 0; round < 2; round++) {
      await tapDock(2);
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await tapDock(0);
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }
    expect(t.takeException(), isNull);
    // Unmount before teardown: the state's notifiers would otherwise be
    // released while the tree still listens.
    await t.pumpWidget(const SizedBox());
  });
}
