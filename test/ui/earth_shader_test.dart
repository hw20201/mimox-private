import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/ui/theme.dart';

const _canvasSize = 128;
const _globeRadius = 48.0;

Future<ui.Image> _decodeAsset(String path, {int? targetWidth}) async {
  final data = await rootBundle.load(path);
  final codec = await ui.instantiateImageCodec(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    targetWidth: targetWidth,
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

Future<ui.Image> _renderEarth(
  ui.FragmentShader shader,
  ui.Image day,
  ui.Image nightClouds,
  double reveal, {
  double lon = 0,
  double lat = 0,
  ({double x, double y, double z}) sun = (x: 0, y: 0, z: 1),
  double alpha = 1,
  bool sphere = false,
}) async {
  const center = ui.Offset(_canvasSize / 2, _canvasSize / 2);
  shader
    ..setFloat(0, center.dx)
    ..setFloat(1, center.dy)
    ..setFloat(2, _globeRadius)
    ..setFloat(3, lon * math.pi / 180)
    ..setFloat(4, lat * math.pi / 180)
    ..setFloat(5, sun.x)
    ..setFloat(6, sun.y)
    ..setFloat(7, sun.z)
    ..setFloat(8, 0)
    // Keep the original 4096x2048 geographic shelf radius even though day is
    // decoded at targetWidth 2048.
    ..setFloat(9, 1 / 4096)
    ..setFloat(10, 1 / 2048)
    ..setFloat(11, reveal)
    ..setImageSampler(0, day, filterQuality: ui.FilterQuality.medium)
    ..setImageSampler(1, nightClouds, filterQuality: ui.FilterQuality.medium);

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  if (sphere) {
    // The same loading sphere used below the production appear cross-fade.
    canvas.drawCircle(
      center,
      _globeRadius * 1.22,
      ui.Paint()
        ..shader =
            RadialGradient(
              colors: [
                Mimo.indigo.withValues(alpha: 0.35),
                Mimo.violet.withValues(alpha: 0.10),
                const Color(0x00000000),
              ],
              stops: const [0.78, 0.88, 1],
            ).createShader(
              ui.Rect.fromCircle(center: center, radius: _globeRadius * 1.22),
            ),
    );
    canvas.drawCircle(
      center,
      _globeRadius,
      ui.Paint()
        ..shader =
            const RadialGradient(
              center: Alignment(-0.35, -0.4),
              radius: 1.1,
              colors: [Color(0xFF1E2A5E), Color(0xFF0A0F2C)],
            ).createShader(
              ui.Rect.fromCircle(center: center, radius: _globeRadius),
            ),
    );
  }
  if (alpha < 1) {
    canvas.saveLayer(
      ui.Rect.fromCircle(center: center, radius: _globeRadius * 1.12),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF).withValues(alpha: alpha),
    );
  }
  // Match the intended production clip. Pixels outside this circle must stay
  // transparent even though the fragment shader contains an atmosphere halo.
  canvas.drawCircle(center, _globeRadius * 1.10, ui.Paint()..shader = shader);
  if (alpha < 1) canvas.restore();
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(_canvasSize, _canvasSize);
  } finally {
    picture.dispose();
  }
}

Future<ByteData> _rgba(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) {
    throw StateError('earth shader output did not expose RGBA pixels');
  }
  return data;
}

int _offset(int x, int y) => (y * _canvasSize + x) * 4;

int _alphaAt(ByteData data, int x, int y) => data.getUint8(_offset(x, y) + 3);

int _rgbAt(ByteData data, int x, int y) {
  final i = _offset(x, y);
  return data.getUint8(i) + data.getUint8(i + 1) + data.getUint8(i + 2);
}

int _differentPixels(ByteData a, ByteData b) {
  var count = 0;
  for (var i = 0; i < a.lengthInBytes; i += 4) {
    if (a.getUint8(i) != b.getUint8(i) ||
        a.getUint8(i + 1) != b.getUint8(i + 1) ||
        a.getUint8(i + 2) != b.getUint8(i + 2) ||
        a.getUint8(i + 3) != b.getUint8(i + 3)) {
      count++;
    }
  }
  return count;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('earth shader compiles and samples the packed 2K texture', () async {
    ui.FragmentShader? shader;
    ui.Image? day;
    ui.Image? nightClouds;
    ui.Image? oceanReveal;
    ui.Image? fullReveal;
    try {
      // Do not call Globe.preload(): it deliberately catches failures and
      // selects the dot-globe fallback. This direct load is the shader gate.
      final program = await ui.FragmentProgram.fromAsset('shaders/earth.frag');
      shader = program.fragmentShader();
      const contract = {
        'uCenter': (0, 2),
        'uRadius': (2, 1),
        'uView': (3, 2),
        'uSun': (5, 3),
        'uTime': (8, 1),
        'uTexel': (9, 2),
        'uReveal': (11, 1),
      };
      for (final entry in contract.entries) {
        for (var i = 0; i < entry.value.$2; i++) {
          expect(
            shader.getUniformFloat(entry.key, i).shaderIndex,
            entry.value.$1 + i,
          );
        }
        expect(
          () => shader!.getUniformFloat(entry.key, entry.value.$2),
          throwsRangeError,
        );
      }

      day = await _decodeAsset('assets/earth/day.jpg', targetWidth: 2048);
      nightClouds = await _decodeAsset('assets/earth/night_clouds.png');
      expect(day.width, 2048);
      expect(day.height, 1024);
      expect(nightClouds.width, 2048);
      expect(nightClouds.height, 1024);

      // Validate the binary packing contract before it reaches the sampler:
      // R=night, G=clouds, B=0, and opaque alpha. Scan all decoded pixels so a
      // few coincident sample points cannot hide a bad or empty channel.
      final packed = await _rgba(nightClouds);
      var hasNightSignal = false;
      var hasCloudSignal = false;
      var hasIndependentChannels = false;
      var opaque = true;
      var blueIsZero = true;
      for (var i = 0; i < packed.lengthInBytes; i += 4) {
        final r = packed.getUint8(i);
        final g = packed.getUint8(i + 1);
        final b = packed.getUint8(i + 2);
        final a = packed.getUint8(i + 3);
        hasNightSignal = hasNightSignal || r != 0;
        hasCloudSignal = hasCloudSignal || g != 0;
        hasIndependentChannels = hasIndependentChannels || r != g;
        opaque = opaque && a == 255;
        blueIsZero = blueIsZero && b == 0;
      }
      expect(hasNightSignal, isTrue, reason: 'packed R channel is empty');
      expect(hasCloudSignal, isTrue, reason: 'packed G channel is empty');
      expect(
        hasIndependentChannels,
        isTrue,
        reason: 'packed night/cloud channels are not independent',
      );
      expect(opaque, isTrue, reason: 'packed texture alpha must be opaque');
      expect(blueIsZero, isTrue, reason: 'packed texture B must be zero');

      // Binding both samplers and drawing through the runtime effect catches
      // sampler-index/type mistakes that a compile-only check cannot catch.
      oceanReveal = await _renderEarth(shader, day, nightClouds, 0);
      fullReveal = await _renderEarth(shader, day, nightClouds, 1);
      final oceanPixels = await _rgba(oceanReveal);
      final fullPixels = await _rgba(fullReveal);

      expect(
        _rgbAt(oceanPixels, _canvasSize ~/ 2, _canvasSize ~/ 2),
        greaterThan(0),
        reason: 'shader did not render a colored disc',
      );
      for (final point in const [(0, 0), (127, 0), (0, 127), (127, 127)]) {
        expect(
          _alphaAt(oceanPixels, point.$1, point.$2),
          0,
          reason: 'shader output leaked outside the drawCircle clip',
        );
      }
      expect(
        _differentPixels(oceanPixels, fullPixels),
        greaterThan(0),
        reason: 'uReveal=0 and uReveal=1 rendered identical output',
      );
    } finally {
      fullReveal?.dispose();
      oceanReveal?.dispose();
      nightClouds?.dispose();
      day?.dispose();
      shader?.dispose();
    }
  });

  test('fixed view, sun, reveal and alpha render matrix', () async {
    // Optional local captures keep the pre-change output outside app assets.
    // This test always renders the real shader; comparison is opt-in because
    // no second, permanently frozen shader or platform-specific golden ships.
    const outputPath = String.fromEnvironment('EARTH_SHADER_OUTPUT');
    const baselinePath = String.fromEnvironment('EARTH_SHADER_BASELINE');
    for (final path in [outputPath, baselinePath]) {
      if (path.isNotEmpty) {
        expect(path.startsWith('.dart_tool/'), isTrue);
        expect(path.split('/'), isNot(contains('..')));
      }
    }
    final output = outputPath.isEmpty ? null : Directory(outputPath);
    await output?.create(recursive: true);
    final program = await ui.FragmentProgram.fromAsset('shaders/earth.frag');
    final shader = program.fragmentShader();
    final day = await _decodeAsset('assets/earth/day.jpg', targetWidth: 2048);
    final nightClouds = await _decodeAsset('assets/earth/night_clouds.png');
    const views = [
      (lon: -150.0, lat: -35.0),
      (lon: 0.0, lat: 0.0),
      (lon: 110.0, lat: 18.0),
    ];
    final suns = [
      (x: 0.0, y: 0.0, z: 1.0),
      (x: 1.0, y: 0.0, z: 0.0),
      (x: -0.4, y: 0.3, z: -math.sqrt(0.75)),
    ];
    const steps = [0.0, 0.5, 1.0];
    var frames = 0;
    var changedFrames = 0;
    var changedChannels = 0;
    var maxDelta = 0;
    var totalDelta = 0;
    try {
      for (var vi = 0; vi < views.length; vi++) {
        for (var si = 0; si < suns.length; si++) {
          for (var ri = 0; ri < steps.length; ri++) {
            for (var ai = 0; ai < steps.length; ai++) {
              for (final sphere in [false, true]) {
                final name =
                    'view${vi}_sun${si}_reveal${ri}_alpha${ai}_${sphere ? 'sphere' : 'clear'}';
                final image = await _renderEarth(
                  shader,
                  day,
                  nightClouds,
                  steps[ri],
                  lon: views[vi].lon,
                  lat: views[vi].lat,
                  sun: suns[si],
                  alpha: steps[ai],
                  sphere: sphere,
                );
                try {
                  final data = await _rgba(image);
                  final bytes = data.buffer.asUint8List(
                    data.offsetInBytes,
                    data.lengthInBytes,
                  );
                  expect(bytes.length, _canvasSize * _canvasSize * 4);
                  if (!sphere) {
                    expect(_alphaAt(data, 0, 0), 0);
                    expect(
                      _alphaAt(data, _canvasSize ~/ 2, _canvasSize ~/ 2),
                      (steps[ai] * 255).round(),
                    );
                  }
                  if (output != null) {
                    await File('${output.path}/$name.rgba').writeAsBytes(bytes);
                    final png = (await image.toByteData(
                      format: ui.ImageByteFormat.png,
                    ))!;
                    await File('${output.path}/$name.png').writeAsBytes(
                      png.buffer.asUint8List(
                        png.offsetInBytes,
                        png.lengthInBytes,
                      ),
                    );
                  }
                  if (baselinePath.isNotEmpty) {
                    final before = await File('$baselinePath/$name.rgba')
                        .readAsBytes();
                    expect(before.length, bytes.length);
                    var changed = false;
                    for (var i = 0; i < bytes.length; i++) {
                      final delta = (before[i] - bytes[i]).abs();
                      if (delta == 0) continue;
                      changed = true;
                      changedChannels++;
                      totalDelta += delta;
                      maxDelta = math.max(maxDelta, delta);
                    }
                    if (changed) changedFrames++;
                  }
                  frames++;
                } finally {
                  image.dispose();
                }
              }
            }
          }
        }
      }
      expect(frames, 162);
      if (baselinePath.isNotEmpty) {
        // ignore: avoid_print
        print(
          'earth pixel comparison: $frames frames, $changedFrames changed frames, $changedChannels changed channels, max delta $maxDelta, total absolute delta $totalDelta',
        );
        expect(
          changedChannels,
          0,
          reason: 'fixed render output changed; inspect the local capture before accepting a shader optimization',
        );
      }
    } finally {
      nightClouds.dispose();
      day.dispose();
      shader.dispose();
    }
  });
}
