import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
  double reveal,
) async {
  const center = ui.Offset(_canvasSize / 2, _canvasSize / 2);
  shader
    ..setFloat(0, center.dx)
    ..setFloat(1, center.dy)
    ..setFloat(2, _globeRadius)
    ..setFloat(3, 0)
    ..setFloat(4, 0)
    // Face the fixed sun directly at the test globe. This keeps the result
    // deterministic and makes both the surface and the reveal observable.
    ..setFloat(5, 0)
    ..setFloat(6, 0)
    ..setFloat(7, 1)
    ..setFloat(8, 0)
    // Keep the original 4096x2048 geographic shelf radius even though day is
    // decoded at targetWidth 2048.
    ..setFloat(9, 1 / 4096)
    ..setFloat(10, 1 / 2048)
    ..setFloat(11, reveal)
    ..setImageSampler(0, day, filterQuality: ui.FilterQuality.medium)
    ..setImageSampler(
      1,
      nightClouds,
      filterQuality: ui.FilterQuality.medium,
    );

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  // Match the intended production clip. Pixels outside this circle must stay
  // transparent even though the fragment shader contains an atmosphere halo.
  canvas.drawCircle(
    center,
    _globeRadius * 1.10,
    ui.Paint()..shader = shader,
  );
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

int _alphaAt(ByteData data, int x, int y) =>
    data.getUint8(_offset(x, y) + 3);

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
      for (final point in const [
        (0, 0),
        (127, 0),
        (0, 127),
        (127, 127),
      ]) {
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
}
