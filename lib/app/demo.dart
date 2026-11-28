// The 0.5-compatible window_manager API, as in desktop_shell.dart.
// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/legacy.dart';

import '../domain/share_link.dart';
import '../ui/compact_home.dart';
import '../ui/takeover.dart';
import 'app_state.dart';

/// `--demo`: a showcase run for the README's screenshots and GIF, cut off
/// from the user's own MimoX:
///
/// * settings live in memory (never written to the real settings file),
///   the database is in memory, the data folder is a temporary one;
/// * system proxy, TUN and process proxy are off, and the MimoX service is
///   never called (it belongs to the user's own MimoX);
/// * the core listens on its own port (17897), with sample nodes whose
///   servers do not exist, so nothing is proxied anywhere.
///
/// `--tour DIR` additionally walks through the pages, saves screenshots and
/// the frames of the resize animation into DIR, and quits.
bool demoMode = false;

/// The demo's settings (in memory).
const demoPrefs = <String, Object>{
  'desktop.sysProxy': false,
  'desktop.tun': false,
  'desktop.proxify': false,
  'net.mixedPort': 17897,
  'ui.mode': 'earth',
  'ui.lang': 'zh',
};

/// Tab to show (the shell follows it).
final demoTab = ValueNotifier<String?>(null);

/// Around the whole app: what the screenshots capture.
final demoBoundary = GlobalKey();
final demoNavigator = GlobalKey<NavigatorState>();

const _nodes = [
  ('香港 01', 'hk1'), ('香港 02', 'hk2'), ('日本 东京', 'jp1'), ('日本 大阪', 'jp2'), ('新加坡 01', 'sg1'),
  ('台湾 台北', 'tw1'), ('美国 洛杉矶', 'us1'), ('美国 纽约', 'us2'), ('英国 伦敦', 'uk1'), ('德国 法兰克福', 'de1'),
  ('韩国 首尔', 'kr1'), ('澳大利亚 悉尼', 'au1'),
];

/// Sample nodes (servers under example.com: they never answer), two program
/// rules, then connect.
Future<void> seedDemo(AppState s) async {
  await s.repo.addToLibrary([
    for (final (name, host) in _nodes)
      parseShareLink('trojan://demo-password@$host.example.com:443?sni=$host.example.com#${Uri.encodeComponent(name)}'),
  ]);
  for (final (name, exe) in [('Steam', 'steam.exe'), ('Discord', 'Discord.exe')]) {
    await s.processRules.add(name: name, matchKind: 'name', pattern: exe, action: 'core');
  }
  await s.refreshProfiles();
  await s.connect();
  // Plausible delays for the picture (the sample servers do not exist).
  final r = math.Random(7);
  for (final (name, _) in _nodes) {
    s.delays[name] = 40 + r.nextInt(180);
  }
  s.displayChanged();
}

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Future<void> _shot(String path, {double ratio = 0}) async {
  final b = demoBoundary.currentContext?.findRenderObject() as RenderRepaintBoundary?;
  if (b == null) return;
  final dpr = ratio > 0 ? ratio : ui.PlatformDispatcher.instance.views.first.devicePixelRatio;
  final img = await b.toImage(pixelRatio: dpr);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  if (data != null) await File(path).writeAsBytes(data.buffer.asUint8List());
}

/// One raw RGBA frame of the whole app at the screen's resolution; returns
/// its size in pixels.
Future<Size?> _raw(String path) async {
  final b = demoBoundary.currentContext?.findRenderObject() as RenderRepaintBoundary?;
  if (b == null) return null;
  final img = await b.toImage(pixelRatio: ui.PlatformDispatcher.instance.views.first.devicePixelRatio);
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final size = Size(img.width.toDouble(), img.height.toDouble());
  img.dispose();
  if (data == null) return null;
  await File(path).writeAsBytes(data.buffer.asUint8List());
  return size;
}

Future<void> _resize(Size from, Size to, int ms) async {
  const step = 30;
  final n = math.max(1, ms ~/ step);
  for (var i = 1; i <= n; i++) {
    final t = Curves.easeInOutCubic.transform(i / n);
    await windowManager.setSize(Size.lerp(from, to, t)!);
    await _wait(step);
  }
}

/// Screenshots, then the shrink-to-compact-and-back animation as frames.
Future<void> runTour(AppState s, String out) async {
  final dir = Directory(out)..createSync(recursive: true);
  final frames = Directory('${dir.path}${Platform.pathSeparator}frames')..createSync(recursive: true);
  const big = Size(1100, 720);
  await windowManager.setSize(big);
  await windowManager.center();
  await _wait(6000); // core up, globe loaded
  String p(String name) => '${dir.path}${Platform.pathSeparator}$name.png';
  await _shot(p('earth'));
  for (final tab in ['proxies', 'profiles', 'settings']) {
    demoTab.value = tab;
    await _wait(1500);
    await _shot(p(tab));
  }
  demoTab.value = 'home';
  await _wait(1500);
  final ctx = demoNavigator.currentState?.overlay?.context;
  if (ctx != null && ctx.mounted) {
    unawaited(showProgramRules(ctx, s));
    await _wait(1500);
    await _shot(p('programs'));
    demoNavigator.currentState?.pop();
    await _wait(800);
  }

  // The animation: the window shrinks in steps, pausing at each so the
  // globe can be seen gliding to its new place (side by side, stacked,
  // narrow), then into the compact card and back out. Frames are raw RGBA
  // at the screen's own resolution with their times, for a sharp GIF
  // (tools/make_demo_gif.py).
  var i = 0;
  var recording = true;
  final clock = Stopwatch()..start();
  final times = StringBuffer();
  final rec = () async {
    while (recording) {
      final t = clock.elapsedMilliseconds;
      final name = (i++).toString().padLeft(4, '0');
      final size = await _raw('${frames.path}${Platform.pathSeparator}$name.rgba');
      if (size != null) times.writeln('$name ${size.width.round()} ${size.height.round()} $t');
      await _wait(15);
    }
  }();
  Size at = big;
  Future<void> step(Size to, {int ms = 900, int hold = 1900}) async {
    await _resize(at, to, ms);
    at = to;
    await _wait(hold);
  }

  await _wait(1200);
  await step(const Size(860, 720)); // narrower, still side by side
  await step(const Size(620, 780), hold: 2400); // portrait: the globe glides to the top
  await step(const Size(470, 780)); // narrow
  await step(const Size(470, 520), hold: 2600); // small both ways: the compact card
  await _shot(p('compact'));
  final card = compactWindowSize.value ?? const Size(384, 300);
  at = card;
  await _resize(card, Size(card.width + 70, card.height + 60), 500);
  await _wait(2200); // springs back to the pages' last size
  at = await windowManager.getSize();
  await step(big, ms: 1100, hold: 2000); // and back to full size
  recording = false;
  await rec;
  await File('${frames.path}${Platform.pathSeparator}times.txt').writeAsString(times.toString());
  await s.shutdown();
  exit(0);
}
