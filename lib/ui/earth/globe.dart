import 'dart:math' as math;
import 'dart:typed_data' show Float32List;
import 'dart:ui'
    as ui
    show FragmentProgram, FragmentShader, Image, ImageDescriptor;

import 'package:flutter/services.dart' show rootBundle;

import 'dart:ui' show PointMode;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../capsule/popup.dart' as capsule;
import '../prism_bridge.dart';
import '../theme.dart';
import 'world_land.dart';

/// A landmark on the globe: one region with nodes in it.
class GlobePin {
  const GlobePin({
    required this.id,
    required this.lat,
    required this.lon,
    required this.label,
    this.color,
    this.selected = false,
  });
  final String id;
  final double lat, lon;
  final String label;

  /// Delay colour of the region's best node; null = untested.
  final Color? color;
  final bool selected;
}

/// Orthographic dot-matrix globe: drag to spin, idles with a slow rotation,
/// tap a landmark to open it. [focus] turns the globe to a point.
class Globe extends StatefulWidget {
  const Globe({
    super.key,
    required this.pins,
    this.home,
    this.focus,
    this.onPinTap,
    this.showArc = true,
    this.overlayOpacity,
    this.popupBuilder,
  });
  final List<GlobePin> pins;

  /// Fades the landmarks, labels, home and arc (not the globe itself), e.g.
  /// while the globe moves to a new layout.
  final ValueListenable<double>? overlayOpacity;
  final ({double lat, double lon})? home;
  final ({double lat, double lon})? focus;
  final ValueChanged<String>? onPinTap;
  final bool showArc;

  /// Built only when a projected country capsule opens its native popup.
  final Widget Function(BuildContext context, String id)? popupBuilder;

  @override
  State<Globe> createState() => _GlobeState();

  /// Decodes the shader and its textures ahead of the first globe, so the
  /// earth page opens on the real earth instead of the dot globe. Safe to
  /// call more than once; costs nothing after the first load.
  static Future<void> preload() => _loadGpu();
}

/// The shader and its land texture, loaded once. Null when the GPU path is
/// unavailable; the dot-matrix globe is used then.
class _Gpu {
  _Gpu(this.shader, this.day, this.nightClouds) {
    shader
      // Keep the original geographic shelf radius after day downsampling.
      ..setFloat(9, 1 / 4096)
      ..setFloat(10, 1 / 2048)
      ..setImageSampler(0, day, filterQuality: FilterQuality.medium)
      ..setImageSampler(1, nightClouds, filterQuality: FilterQuality.medium);
    paint = Paint()..shader = shader;
  }
  final ui.FragmentShader shader;
  final ui.Image day, nightClouds;
  late final Paint paint;
}

/// Decode from Flutter's engine asset buffer without copying the encoded
/// texture bytes into a second Dart-side Uint8List. The decoded image is the
/// only native resource retained by the globe cache.
Future<ui.Image> _asset(String path, {int? targetWidth}) async {
  final buffer = await rootBundle.loadBuffer(path);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final codec = await descriptor.instantiateCodec(targetWidth: targetWidth);
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Future<_Gpu?>? _gpuLoad;

/// The loaded shader, once [loadGpu] finished: a globe that mounts later takes
/// it straight away instead of painting the dot globe for a frame or two.
_Gpu? _gpuReady;

Future<_Gpu?> _loadGpu() => _gpuLoad ??= () async {
  final images = <ui.Image>[];
  ui.FragmentShader? shader;
  try {
    final program = await ui.FragmentProgram.fromAsset('shaders/earth.frag');
    // Sequential decoding bounds peak native memory. The packed image keeps
    // night in R and drifting clouds in G, with opaque alpha (no premultiply).
    images.add(await _asset('assets/earth/day.jpg', targetWidth: 2048));
    images.add(await _asset('assets/earth/night_clouds.png'));
    shader = program.fragmentShader();
    return _gpuReady = _Gpu(shader, images[0], images[1]);
  } catch (e) {
    shader?.dispose();
    for (final image in images) {
      image.dispose();
    }
    debugPrint('earth shader unavailable: $e');
    return null;
  }
}();

int? _sunEpochSecond;
({double x, double y, double z})? _cachedSun;

/// Unit vector towards the sun (world space) at [t]: subsolar latitude from
/// the solar declination, longitude from the UTC time of day. The original
/// formula reads whole UTC seconds, so reuse it only inside that same second.
({double x, double y, double z}) sunVector(DateTime t) {
  final micros = t.microsecondsSinceEpoch;
  final second =
      (micros - micros % Duration.microsecondsPerSecond) ~/
      Duration.microsecondsPerSecond;
  if (_sunEpochSecond == second) return _cachedSun!;
  final u = t.toUtc();
  final doy = u.difference(DateTime.utc(u.year)).inHours / 24.0;
  final decl =
      -23.44 * math.cos(2 * math.pi / 365 * (doy + 10)) * math.pi / 180;
  final hours = u.hour + u.minute / 60 + u.second / 3600;
  final lon = -(hours - 12) * 15 * math.pi / 180;
  _sunEpochSecond = second;
  return _cachedSun = (
    x: math.cos(decl) * math.sin(lon),
    y: math.sin(decl),
    z: math.cos(decl) * math.cos(lon),
  );
}

class _View extends ChangeNotifier {
  double lon = 110, lat = 18, t = 0;

  /// How far the earth's arrival animation is, 0..1: ocean, then land, then
  /// the atmosphere.
  double reveal = 0;

  /// The shader fading in over the plain sphere, 0..1. The clock for [reveal]
  /// only runs once this starts, so a late shader never lands mid-animation.
  double appear = 0;

  /// Pinch zoom over the globe, 1 = the resting size.
  double zoom = 1;
  void tick() => notifyListeners();
}

class _GlobeState extends State<Globe> with SingleTickerProviderStateMixin {
  final _v = _View();
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  double _idlePaintElapsed = 0;
  static const _idlePaintInterval = 1 / 30;
  bool _dragging = false;
  double _zoomAtStart = 1;
  double _idleFor = 10; // seconds since the last interaction
  double _spinLon = 0; // inertia after a fling, degrees per second
  ({double lon, double lat, double fromLon, double fromLat, double p})? _anim;
  String? _popupPin;
  List<GlobePin>? _heldPins;
  Map<String, Rect>? _heldBoxes;
  Map<String, Rect> _labelBoxes = {};
  final _openers = <String, VoidCallback>{};
  bool _focusPending = false;
  ModalRoute<dynamic>? _popupRoute;

  void _checkOpening(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Back can remove a route before its lazy builder ever runs.
      if (mounted && _popupPin == id && _popupRoute == null) _release();
    });
  }

  void _hold(String id) {
    if (_popupPin != null) return;
    // A target's inner Listener runs before PopupAnchor's press recognizer.
    // Freeze before the native route reads or snapshots its source rectangle.
    _popupPin = id;
    _heldPins = List.of(widget.pins);
    _heldBoxes = Map.of(_labelBoxes);
    _dragging = false;
    _spinLon = 0;
  }

  void _release() {
    if (!mounted) return;
    setState(() {
      _popupPin = null;
      _popupRoute = null;
      _heldPins = null;
      _heldBoxes = null;
      _idleFor = 0;
      if (_focusPending) {
        _focusPending = false;
        _turnToFocus();
      }
    });
  }

  Widget _popup(BuildContext context, String id) {
    final route = ModalRoute.of(context)!;
    // completed includes reverse morph and its landing on the actual source.
    if (_popupRoute != route) {
      _popupRoute = route;
      route.completed.whenComplete(() {
        if (_popupRoute == route) _release();
      });
    }
    return widget.popupBuilder!(context, id);
  }

  void _turnToFocus() {
    final f = widget.focus;
    if (f == null) return;
    var to = f.lon;
    while (to - _v.lon > 180) {
      to -= 360;
    }
    while (to - _v.lon < -180) {
      to += 360;
    }
    _anim = (
      lon: to,
      lat: (f.lat * 0.75).clamp(-55.0, 55.0),
      fromLon: _v.lon,
      fromLat: _v.lat,
      p: 0,
    );
    _idleFor = 0;
    _spinLon = 0;
  }

  @override
  void initState() {
    super.initState();
    final f = widget.focus ?? widget.home;
    if (f != null) {
      _v.lon = f.lon;
      _v.lat = f.lat.clamp(-50.0, 50.0) * 0.6;
    }
    _ticker = createTicker(_onTick)..start();
    // Already decoded by an earlier globe or by `Globe.preload`: no dot globe.
    _gpu = _gpuReady;
    if (_gpu == null) {
      _loadGpu().then((g) {
        if (!mounted) return;
        setState(() {
          _gpu = g;
          _gpuLoading = false;
        });
      });
    }
  }

  _Gpu? _gpu;

  /// True until the shader load settled; the dot globe is a fallback, not a
  /// step on the way to the real earth.
  bool _gpuLoading = _gpuReady == null;

  @override
  void didUpdateWidget(covariant Globe old) {
    super.didUpdateWidget(old);
    final f = widget.focus;
    if (f != null && (old.focus?.lat != f.lat || old.focus?.lon != f.lon)) {
      if (_popupPin != null) {
        _focusPending = true;
      } else {
        _turnToFocus();
      }
    }
  }

  void _onTick(Duration now) {
    final dt = ((now - _last).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _last = now;
    if (_popupPin != null) return;
    // Read before advancing the animations so their final frame is full rate.
    final idle =
        !_dragging &&
        _anim == null &&
        _spinLon.abs() <= 0.5 &&
        _idleFor > 6 &&
        !_gpuLoading &&
        (_gpu == null || (_v.appear >= 1 && _v.reveal >= 1));
    _v.t += dt;
    if (_gpu != null) {
      // The arrival starts when the earth can actually be drawn: while the
      // shader loads only the sphere shows, and letting the clock run would
      // make its first frame jump straight to a grown continent mask.
      if (_v.appear < 1) _v.appear = math.min(1.0, _v.appear + dt / 0.18);
      if (_v.reveal < 1) _v.reveal = math.min(1.0, _v.reveal + dt / 1.2);
    }
    final a = _anim;
    if (a != null) {
      final p = math.min(1.0, a.p + dt / 0.9);
      final e = Curves.easeInOutCubic.transform(p);
      _v.lon = a.fromLon + (a.lon - a.fromLon) * e;
      _v.lat = a.fromLat + (a.lat - a.fromLat) * e;
      _anim = p >= 1
          ? null
          : (
              lon: a.lon,
              lat: a.lat,
              fromLon: a.fromLon,
              fromLat: a.fromLat,
              p: p,
            );
    } else if (!_dragging) {
      _idleFor += dt;
      if (_spinLon.abs() > 0.5) {
        _v.lon -= _spinLon * dt;
        _spinLon *= math.pow(0.08, dt).toDouble();
      } else if (_idleFor > 6) {
        _v.lon += 3.5 * dt; // idle drift, west to east
      }
    }
    // Keep simulation time and angular speed at vsync; only the expensive
    // painter/label notifications are limited while the globe drifts idle.
    if (idle) {
      _idlePaintElapsed += dt;
      if (_idlePaintElapsed < _idlePaintInterval) return;
      _idlePaintElapsed %= _idlePaintInterval;
    } else {
      _idlePaintElapsed = 0;
    }
    _v.tick();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _v.dispose();
    super.dispose();
  }

  void _tap(Offset pos, Size size) {
    final r = _radius(size) * _v.zoom;
    final c = size.center(Offset.zero);
    GlobePin? best;
    var bestD = 30.0;
    for (final p in widget.pins) {
      final q = _project(p.lat, p.lon, _v.lon, _v.lat);
      if (q.z < 0.05) continue;
      final d = (Offset(c.dx + r * q.x, c.dy - r * q.y) - pos).distance;
      if (d < bestD) {
        bestD = d;
        best = p;
      }
    }
    if (best == null) return;
    if (widget.popupBuilder == null) {
      widget.onPinTap?.call(best.id);
      return;
    }
    if ((widget.overlayOpacity?.value ?? 1) < 1 || _popupPin != null) return;
    final id = best.id;
    _hold(id);
    // A collision-hidden label is promoted before opening so even a marker
    // tap morphs from a real country capsule rather than an unrelated sheet.
    if (!_labelBoxes.containsKey(id)) {
      _heldBoxes = null;
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _popupPin != id) return;
        _heldBoxes = Map.of(_labelBoxes);
        final open = _openers[id];
        if (open == null || !_labelBoxes.containsKey(id)) {
          _release();
        } else {
          open();
        }
      });
    } else {
      final open = _openers[id];
      if (open == null) {
        _release();
      } else {
        open();
      }
    }
  }

  Widget _capsule(GlobePin pin, TextStyle style) => PrismBridge(
    child: Builder(
      builder: (context) => capsule.PopupAnchor(
        key: ValueKey('region-anchor-${pin.id}'),
        targetBuilder: (open) {
          void begin() {
            _hold(pin.id);
            open();
            _checkOpening(pin.id);
          }

          _openers[pin.id] = begin;
          final enabled = widget.popupBuilder != null;
          return Listener(
            onPointerDown: enabled
                ? (_) {
                    _hold(pin.id);
                    _checkOpening(pin.id);
                  }
                : null,
            child: prism.PressSurface(
              fill: const Color(0xA6101628),
              shape: const StadiumBorder(),
              side: const BorderSide(color: Color(0x33FFFFFF), width: 0.75),
              minimum: const BoxConstraints(),
              tapTarget: Size.zero,
              textStyle: style,
              selected: pin.selected,
              onPressed: enabled ? begin : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Text(
                  pin.label,
                  key: ValueKey('region-capsule-${pin.id}'),
                  style: style,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          );
        },
        popupBuilder: (context) => _popup(context, pin.id),
      ),
    ),
  );

  Map<String, Rect> _placeLabels(
    Size size,
    List<GlobePin> pins,
    Map<String, Size> sizes,
  ) {
    final c = size.center(Offset.zero);
    final r = _radius(size) * _v.zoom;
    final visible = <(GlobePin, Offset, double)>[];
    for (final pin in pins) {
      final q = _project(pin.lat, pin.lon, _v.lon, _v.lat);
      if (q.z < 0.05) continue;
      visible.add((pin, Offset(c.dx + r * q.x, c.dy - r * q.y), q.z));
    }
    visible.sort((a, b) {
      if ((a.$1.id == _popupPin) != (b.$1.id == _popupPin)) {
        return a.$1.id == _popupPin ? -1 : 1;
      }
      return a.$1.selected != b.$1.selected
          ? (a.$1.selected ? -1 : 1)
          : b.$3.compareTo(a.$3);
    });
    final placed = <Rect>[
      for (final (_, o, _) in visible) Rect.fromCircle(center: o, radius: 5),
    ];
    final bounds = Offset.zero & size;
    final result = <String, Rect>{};
    for (final (pin, o, _) in visible) {
      final w = sizes[pin.id]!.width, h = sizes[pin.id]!.height;
      final candidates = [
        Rect.fromLTWH(o.dx + 10, o.dy - h / 2, w, h),
        Rect.fromLTWH(o.dx - 10 - w, o.dy - h / 2, w, h),
        Rect.fromLTWH(o.dx - w / 2, o.dy - 10 - h, w, h),
        Rect.fromLTWH(o.dx - w / 2, o.dy + 10, w, h),
      ];
      final mine = Rect.fromCircle(center: o, radius: 5);
      Rect? box;
      for (final candidate in candidates) {
        if (!bounds.contains(candidate.topLeft) ||
            !bounds.contains(candidate.bottomRight)) {
          continue;
        }
        if (placed.any((r) => r != mine && r.overlaps(candidate.inflate(2)))) {
          continue;
        }
        box = candidate;
        break;
      }
      if (box == null && (pin.selected || pin.id == _popupPin)) {
        final first = candidates.first;
        box = Rect.fromLTWH(
          first.left.clamp(0.0, math.max(0, size.width - w)),
          first.top.clamp(0.0, math.max(0, size.height - h)),
          w,
          h,
        );
      }
      if (box == null) continue;
      placed.add(box);
      result[pin.id] = box;
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final size = Size(c.maxWidth, c.maxHeight);
        // One gesture arena for both: a finger spins the globe, two pinch
        // it a little closer (the sphere is capped, it never fills the
        // window).
        final pins = _heldPins ?? widget.pins;
        final scaler = MediaQuery.textScalerOf(context);
        final styles = {
          for (final pin in pins)
            pin.id: TextStyle(
              color: Colors.white,
              fontSize: pin.selected ? 12.5 : 11,
              fontWeight: pin.selected ? FontWeight.w700 : FontWeight.w600,
            ),
        };
        final sizes = <String, Size>{};
        // Measure only when the pin data/text scale changes, not on globe ticks.
        for (final pin in pins) {
          final text = TextPainter(
            text: TextSpan(text: pin.label, style: styles[pin.id]),
            textDirection: Directionality.of(context),
            textScaler: scaler,
            maxLines: 1,
            ellipsis: '…',
          )..layout(maxWidth: math.max(1, size.width - 24));
          sizes[pin.id] = Size(
            math.min(size.width, text.width + 12),
            text.height + 6,
          );
          text.dispose();
        }
        final capsules = {
          for (final pin in pins) pin.id: _capsule(pin, styles[pin.id]!),
        };
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _tap(d.localPosition, size),
          onScaleStart: (_) {
            if (_popupPin != null) return;
            _dragging = true;
            _anim = null;
            _spinLon = 0;
            _zoomAtStart = _v.zoom;
          },
          onScaleUpdate: (d) {
            if (_popupPin != null) return;
            if (d.pointerCount > 1) {
              _v.zoom = (_zoomAtStart * d.scale).clamp(1.0, 2.5);
              return;
            }
            final k = 180 / (math.pi * _radius(size) * _v.zoom);
            _v.lon -= d.focalPointDelta.dx * k;
            _v.lat = (_v.lat + d.focalPointDelta.dy * k).clamp(-70.0, 70.0);
          },
          onScaleEnd: (d) {
            if (_popupPin != null) return;
            _dragging = false;
            _idleFor = 0;
            _spinLon =
                d.velocity.pixelsPerSecond.dx *
                180 /
                (math.pi * _radius(size) * _v.zoom);
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(
                size: size,
                painter: _GlobePainter(
                  _v,
                  pins,
                  widget.home,
                  widget.showArc,
                  m,
                  _gpu,
                  widget.overlayOpacity,
                  loading: _gpuLoading,
                ),
              ),
              AnimatedBuilder(
                animation: Listenable.merge([_v, widget.overlayOpacity]),
                builder: (context, _) {
                  final opacity = widget.overlayOpacity?.value ?? 1;
                  final layout = _heldBoxes ?? _placeLabels(size, pins, sizes);
                  _labelBoxes = layout;
                  return Stack(
                    children: [
                      for (final pin in pins)
                        if (layout[pin.id] case final box?)
                          Positioned.fromRect(
                            key: ValueKey('region-position-${pin.id}'),
                            rect: box,
                            child: IgnorePointer(
                              ignoring: opacity < 1,
                              child: Opacity(
                                opacity:
                                    opacity *
                                    (0.45 +
                                            _project(
                                              pin.lat,
                                              pin.lon,
                                              _v.lon,
                                              _v.lat,
                                            ).z)
                                        .clamp(0.0, 1.0),
                                child: capsules[pin.id]!,
                              ),
                            ),
                          ),
                    ],
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

double _radius(Size s) => math.min(s.width, s.height) / 2 * 0.80;

({double x, double y, double z}) _project(
  double lat,
  double lon,
  double lon0,
  double lat0,
) {
  final la = lat * math.pi / 180, lo = lon * math.pi / 180;
  return _rotate(
    math.cos(la) * math.sin(lo),
    math.sin(la),
    math.cos(la) * math.cos(lo),
    lon0,
    lat0,
  );
}

({double x, double y, double z}) _rotate(
  double x,
  double y,
  double z,
  double lon0,
  double lat0,
) {
  final l = lon0 * math.pi / 180, p = lat0 * math.pi / 180;
  final cl = math.cos(l), sl = math.sin(l), cp = math.cos(p), sp = math.sin(p);
  final x1 = x * cl - z * sl;
  final z1 = z * cl + x * sl;
  return (x: x1, y: y * cp - z1 * sp, z: y * sp + z1 * cp);
}

class _GlobePainter extends CustomPainter {
  _GlobePainter(
    this.v,
    this.pins,
    this.home,
    this.showArc,
    this.m,
    this.gpu,
    this.overlay, {
    required this.loading,
  }) : super(repaint: overlay == null ? v : Listenable.merge([v, overlay]));
  final ValueListenable<double>? overlay;
  final _Gpu? gpu;
  final bool loading;
  final _View v;
  final List<GlobePin> pins;
  final ({double lat, double lon})? home;
  final bool showArc;
  final Mimo m;

  static const _ocean1 = Color(0xFF1E2A5E);
  static const _ocean2 = Color(0xFF0A0F2C);

  @override
  void paint(Canvas canvas, Size size) {
    final r = _radius(size) * v.zoom;
    final c = size.center(Offset.zero);
    final lon0 = v.lon, lat0 = v.lat;

    final g = gpu;
    if (g != null) {
      final appear = v.appear;
      if (appear < 1) {
        // Cross-fade: the sphere is already on screen when the shader arrives.
        _sphere(canvas, c, r);
        _earth(canvas, c, r, g, lon0, lat0, v.reveal, alpha: appear);
      } else {
        _earth(canvas, c, r, g, lon0, lat0, v.reveal);
      }
    } else if (loading) {
      // Loading: the sphere alone. A dot globe for a few frames and then the
      // real earth reads as a flash of the wrong globe.
      _sphere(canvas, c, r);
    } else {
      _dotGlobe(canvas, c, r, lon0, lat0);
    }
    _overlays(canvas, c, r, lon0, lat0);
  }

  /// The earth arriving: the shader paints the ocean first and surfaces the
  /// land and the air out of it (see `uReveal` in earth.frag), so there is one
  /// continuous image instead of layers cross-fading.
  void _earth(
    Canvas canvas,
    Offset c,
    double r,
    _Gpu g,
    double lon0,
    double lat0,
    double t, {
    double alpha = 1,
  }) {
    final reveal = Curves.easeInOutCubic.transform(t);
    if (alpha >= 1) {
      _shaderEarth(canvas, c, r, g, lon0, lat0, reveal);
      return;
    }
    canvas.saveLayer(
      Rect.fromCircle(center: c, radius: r * 1.12),
      Paint()..color = Colors.white.withValues(alpha: alpha),
    );
    _shaderEarth(canvas, c, r, g, lon0, lat0, reveal);
    canvas.restore();
  }

  void _shaderEarth(
    Canvas canvas,
    Offset c,
    double r,
    _Gpu g,
    double lon0,
    double lat0, [
    double reveal = 1,
  ]) {
    final sun = sunVector(DateTime.now());
    g.shader
      ..setFloat(0, c.dx)
      ..setFloat(1, c.dy)
      ..setFloat(2, r)
      ..setFloat(3, lon0 * math.pi / 180)
      ..setFloat(4, lat0 * math.pi / 180)
      ..setFloat(5, sun.x)
      ..setFloat(6, sun.y)
      ..setFloat(7, sun.z)
      ..setFloat(8, v.t)
      ..setFloat(11, reveal);
    canvas.drawCircle(c, r * 1.10, g.paint);
  }

  /// Just the water, for the first beat of the arrival.
  void _ocean(Canvas canvas, Offset c, double r) {
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.4),
          radius: 1.1,
          colors: const [_ocean1, _ocean2],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
  }

  /// The globe's body without its land: the shader is still loading, or the
  /// device has no GPU path at all.
  void _sphere(Canvas canvas, Offset c, double r) {
    canvas.drawCircle(
      c,
      r * 1.22,
      Paint()
        ..shader = RadialGradient(
          colors: [
            Mimo.indigo.withValues(alpha: 0.35),
            Mimo.violet.withValues(alpha: 0.10),
            Colors.transparent,
          ],
          stops: const [0.78, 0.88, 1],
        ).createShader(Rect.fromCircle(center: c, radius: r * 1.22)),
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.4),
          radius: 1.1,
          colors: const [_ocean1, _ocean2],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
  }

  /// Fallback without the shader: dot-matrix land on a gradient sphere.
  void _dotGlobe(Canvas canvas, Offset c, double r, double lon0, double lat0) {
    // Atmosphere halo.
    canvas.drawCircle(
      c,
      r * 1.22,
      Paint()
        ..shader = RadialGradient(
          colors: [
            Mimo.indigo.withValues(alpha: 0.35),
            Mimo.violet.withValues(alpha: 0.10),
            Colors.transparent,
          ],
          stops: const [0.78, 0.88, 1],
        ).createShader(Rect.fromCircle(center: c, radius: r * 1.22)),
    );

    _ocean(canvas, c, r);

    // Graticule.
    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.05)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    for (var lon = -180.0; lon < 180; lon += 30) {
      _polyline(
        canvas,
        [for (var lat = -90.0; lat <= 90; lat += 5) (lat, lon)],
        c,
        r,
        lon0,
        lat0,
        grid,
      );
    }
    for (var lat = -60.0; lat <= 60; lat += 30) {
      _polyline(
        canvas,
        [for (var lon = -180.0; lon <= 180; lon += 5) (lat, lon)],
        c,
        r,
        lon0,
        lat0,
        grid,
      );
    }

    // Land, in four brightness bands so the limb fades.
    final pts = landPoints();
    final bands = List.generate(4, (_) => <double>[]);
    final l = lon0 * math.pi / 180, p = lat0 * math.pi / 180;
    final cl = math.cos(l),
        sl = math.sin(l),
        cp = math.cos(p),
        sp = math.sin(p);
    for (var i = 0; i < pts.length; i += 3) {
      final x = pts[i], y = pts[i + 1], z = pts[i + 2];
      final x1 = x * cl - z * sl;
      final z1 = z * cl + x * sl;
      final z2 = y * sp + z1 * cp;
      if (z2 <= 0.02) continue;
      final y2 = y * cp - z1 * sp;
      bands[math.min(3, (z2 * 4).floor())]
        ..add(c.dx + r * x1)
        ..add(c.dy - r * y2);
    }
    final dot = r / 95;
    for (var b = 0; b < 4; b++) {
      if (bands[b].isEmpty) continue;
      final paint = Paint()
        ..color = Color.lerp(
          Mimo.indigo,
          Mimo.cyan,
          b / 3,
        )!.withValues(alpha: 0.25 + 0.22 * b)
        ..strokeWidth = dot * (0.75 + 0.12 * b)
        ..strokeCap = StrokeCap.round;
      canvas.drawRawPoints(
        PointMode.points,
        Float32List.fromList(bands[b]),
        paint,
      );
    }

    // Rim light.
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = SweepGradient(
          colors: [
            Mimo.cyan.withValues(alpha: 0.6),
            Mimo.violet.withValues(alpha: 0.15),
            Mimo.cyan.withValues(alpha: 0.6),
          ],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
  }

  void _overlays(Canvas canvas, Offset c, double r, double lon0, double lat0) {
    final a = overlay?.value ?? 1;
    if (a <= 0) return;
    if (a < 1) {
      canvas.saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, a));
      _overlaysOpaque(canvas, c, r, lon0, lat0);
      canvas.restore();
    } else {
      _overlaysOpaque(canvas, c, r, lon0, lat0);
    }
  }

  void _overlaysOpaque(
    Canvas canvas,
    Offset c,
    double r,
    double lon0,
    double lat0,
  ) {
    // Home and the arc to the selected landmark.
    final h = home;
    final sel = pins.where((p) => p.selected).firstOrNull;
    if (h != null) {
      final q = _project(h.lat, h.lon, lon0, lat0);
      if (q.z > 0) {
        final o = Offset(c.dx + r * q.x, c.dy - r * q.y);
        canvas.drawCircle(o, 4, Paint()..color = Colors.white);
        canvas.drawCircle(
          o,
          4 + 6 * ((v.t * 0.8) % 1),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = Colors.white.withValues(alpha: 1 - (v.t * 0.8) % 1),
        );
      }
      if (showArc && sel != null) {
        _arc(canvas, c, r, h.lat, h.lon, sel.lat, sel.lon, lon0, lat0);
      }
    }

    // Landmarks, back to front.
    final visible = <(GlobePin, Offset, double)>[];
    for (final pin in pins) {
      final q = _project(pin.lat, pin.lon, lon0, lat0);
      if (q.z < 0.05) continue;
      visible.add((pin, Offset(c.dx + r * q.x, c.dy - r * q.y), q.z));
    }
    // Marker dots remain painted back to front. Country labels use widgets
    // above this painter, sharing the same projection and depth threshold.
    visible.sort((a, b) => a.$3.compareTo(b.$3));
    for (final (pin, o, z) in visible) {
      _dot(canvas, pin, o, z);
    }
  }

  void _polyline(
    Canvas canvas,
    List<(double, double)> pts,
    Offset c,
    double r,
    double lon0,
    double lat0,
    Paint paint,
  ) {
    final path = Path();
    var pen = false;
    for (final (lat, lon) in pts) {
      final q = _project(lat, lon, lon0, lat0);
      if (q.z < 0) {
        pen = false;
        continue;
      }
      final o = Offset(c.dx + r * q.x, c.dy - r * q.y);
      pen ? path.lineTo(o.dx, o.dy) : path.moveTo(o.dx, o.dy);
      pen = true;
    }
    canvas.drawPath(path, paint);
  }

  /// Great-circle arc lifted off the surface, with a light running along it.
  void _arc(
    Canvas canvas,
    Offset c,
    double r,
    double lat1,
    double lon1,
    double lat2,
    double lon2,
    double lon0,
    double lat0,
  ) {
    ({double x, double y, double z}) vec(double lat, double lon) {
      final la = lat * math.pi / 180, lo = lon * math.pi / 180;
      return (
        x: math.cos(la) * math.sin(lo),
        y: math.sin(la),
        z: math.cos(la) * math.cos(lo),
      );
    }

    final a = vec(lat1, lon1), b = vec(lat2, lon2);
    final dot = (a.x * b.x + a.y * b.y + a.z * b.z).clamp(-1.0, 1.0);
    final omega = math.acos(dot);
    if (omega < 0.01) return;
    final lift = 0.08 + 0.22 * omega / math.pi;
    const n = 64;
    final pts = <Offset?>[];
    for (var i = 0; i <= n; i++) {
      final t = i / n;
      final s1 = math.sin((1 - t) * omega) / math.sin(omega),
          s2 = math.sin(t * omega) / math.sin(omega);
      final h = 1 + lift * math.sin(math.pi * t);
      final q = _rotate(
        (a.x * s1 + b.x * s2) * h,
        (a.y * s1 + b.y * s2) * h,
        (a.z * s1 + b.z * s2) * h,
        lon0,
        lat0,
      );
      // Hidden behind the globe?
      final behind = q.z < 0 && (q.x * q.x + q.y * q.y) < 1;
      pts.add(behind ? null : Offset(c.dx + r * q.x, c.dy - r * q.y));
    }
    final path = Path();
    var pen = false;
    for (final o in pts) {
      if (o == null) {
        pen = false;
        continue;
      }
      pen ? path.lineTo(o.dx, o.dy) : path.moveTo(o.dx, o.dy);
      pen = true;
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = Mimo.cyan.withValues(alpha: 0.55),
    );
    final k = ((v.t * 0.45) % 1 * n).floor();
    for (var j = 0; j < 6; j++) {
      final o = pts[(k - j).clamp(0, n)];
      if (o == null) continue;
      canvas.drawCircle(
        o,
        3.2 - j * 0.45,
        Paint()..color = Colors.white.withValues(alpha: 0.9 - j * 0.14),
      );
    }
  }

  void _dot(Canvas canvas, GlobePin pin, Offset o, double z) {
    final color = pin.color ?? const Color(0xFFB8C0E0);
    final alpha = (0.45 + z).clamp(0.0, 1.0);
    if (pin.selected) {
      for (var k = 0; k < 2; k++) {
        final ph = (v.t * 0.7 + k * 0.5) % 1;
        canvas.drawCircle(
          o,
          8 + 22 * ph,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = Mimo.cyan.withValues(alpha: (1 - ph) * 0.8),
        );
      }
    }
    canvas.drawCircle(
      o,
      pin.selected ? 9 : 7,
      Paint()..color = color.withValues(alpha: 0.25 * alpha),
    );
    canvas.drawCircle(
      o,
      pin.selected ? 5 : 3.6,
      Paint()
        ..color = (pin.selected ? Colors.white : color).withValues(
          alpha: alpha,
        ),
    );
  }

  @override
  bool shouldRepaint(covariant _GlobePainter old) =>
      old.pins != pins || old.home != home || old.m != m || old.gpu != gpu;
}

/// Faint stars behind the globe.
class StarField extends StatelessWidget {
  const StarField({super.key});
  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(painter: _Stars(), size: Size.infinite),
  );
}

class _Stars extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(7);
    final paint = Paint();
    for (var i = 0; i < 140; i++) {
      final o = Offset(
        rnd.nextDouble() * size.width,
        rnd.nextDouble() * size.height,
      );
      canvas.drawCircle(
        o,
        rnd.nextDouble() * 1.1 + 0.2,
        paint
          ..color = Colors.white.withValues(
            alpha: rnd.nextDouble() * 0.5 + 0.1,
          ),
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
