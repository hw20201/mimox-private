import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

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
import 'package:mimox/l10n/l10n.dart';
import 'package:mimox/ui/dock/navigation_dock.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/settings_page.dart';
import 'package:mimox/ui/shell.dart';
import 'package:mimox/ui/theme.dart';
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

Future<GlobalKey> _pump(WidgetTester t, {bool shell = false}) async {
  SharedPreferences.setMockInitialValues({'ui.lang': 'zh'});
  L10n.english = false;
  final dir = Directory.systemTemp.createTempSync('mimox-navigation-');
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
    L10n.english = false;
  });
  final shot = GlobalKey();
  await t.pumpWidget(
    ProviderScope(
      overrides: [appStateProvider.overrideWith((ref) => state)],
      child: RepaintBoundary(
        key: shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildMimoTheme(Brightness.dark, space: true),
          localizationsDelegates: const [MimoUiLocalizationsDelegate()],
          // A sentinel makes any hole exposing the window visible in pixels.
          builder: (context, child) => ColoredBox(
            color: const Color(0xFFFF00FF),
            child: PrismBridge(child: child!),
          ),
          home: shell
              ? const HomeShell()
              : const Scaffold(body: SettingsPage()),
        ),
      ),
    ),
  );
  for (var i = 0; i < 20; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  return shot;
}

Future<({int ink, int corner})> _pixels(WidgetTester t, GlobalKey key) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
  final image = await boundary.toImage();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    var ink = 0;
    // Exclude the dock: its labels stay visible even when both pages vanish.
    for (var y = 30; y < image.height - 150; y++) {
      for (var x = 20; x < image.width - 20; x++) {
        final p = (y * image.width + x) * 4;
        if (bytes.getUint8(p) > 80 &&
            bytes.getUint8(p + 1) > 80 &&
            bytes.getUint8(p + 2) > 80) {
          ink++;
        }
      }
    }
    return (
      ink: ink,
      corner:
          (bytes.getUint8(0) << 16) |
          (bytes.getUint8(1) << 8) |
          bytes.getUint8(2),
    );
  } finally {
    image.dispose();
  }
}

Future<void> _tapDock(WidgetTester t, int i) async {
  final r = t.getRect(find.byType(NavigationDock));
  final span = r.width - 2 * 21 - 2 * 4;
  await t.tapAt(Offset(r.left + 25 + span * (i + 0.5) / 3, r.bottom - 52));
  await t.pump();
}

void _expectCovered(int actual, int expected, String reason) {
  for (final shift in [16, 8, 0]) {
    // Alpha compositing can round one channel by a single 8-bit step.
    expect(
      (actual >> shift) & 0xff,
      closeTo((expected >> shift) & 0xff, 1),
      reason: reason,
    );
  }
}

void main() {
  testWidgets('settings tab changes never leave an empty body frame', (
    t,
  ) async {
    final shot = await _pump(t, shell: true);
    await _tapDock(t, 2);
    await t.pump(const Duration(milliseconds: 400));
    for (final tab in [1, 2, 1, 2]) {
      await _tapDock(t, tab);
      var elapsed = 0;
      for (final ms in [0, 50, 99, 120, 180, 299, 320]) {
        await t.pump(Duration(milliseconds: ms - elapsed));
        elapsed = ms;
        final pixels = (await t.runAsync(() => _pixels(t, shot)))!;
        expect(pixels.ink, greaterThan(0), reason: 'tab=$tab at ${ms}ms');
      }
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('quick settings tab reversals continue from the visible frame', (
    t,
  ) async {
    final shot = await _pump(t, shell: true);
    await _tapDock(t, 2);
    await t.pump(const Duration(milliseconds: 400));
    await _tapDock(t, 1);
    for (final tab in [2, 1, 2, 1]) {
      await t.pump(const Duration(milliseconds: 60));
      final before = (await t.runAsync(() => _pixels(t, shot)))!;
      await _tapDock(t, tab);
      final after = (await t.runAsync(() => _pixels(t, shot)))!;
      expect(after.ink, before.ink, reason: 'tab=$tab reset the visible frame');
    }
    await t.pump(const Duration(milliseconds: 400));
    expect(t.takeException(), isNull);
  });

  testWidgets('settings push and pop keep the window covered on every frame', (
    t,
  ) async {
    final shot = await _pump(t);
    final rest = (await t.runAsync(() => _pixels(t, shot)))!;
    for (var round = 0; round < 3; round++) {
      await t.tap(find.text('订阅'));
      await t.pump();
      for (var frame = 0; frame < 24; frame++) {
        await t.pump(const Duration(milliseconds: 16));
        final pixels = (await t.runAsync(() => _pixels(t, shot)))!;
        _expectCovered(pixels.corner, rest.corner, 'push $round frame $frame');
      }
      Navigator.of(t.element(find.text('自动更新订阅'))).pop();
      await t.pump();
      for (var frame = 0; frame < 24; frame++) {
        await t.pump(const Duration(milliseconds: 16));
        final pixels = (await t.runAsync(() => _pixels(t, shot)))!;
        _expectCovered(pixels.corner, rest.corner, 'pop $round frame $frame');
      }
    }
    expect(t.takeException(), isNull);
  });
}
