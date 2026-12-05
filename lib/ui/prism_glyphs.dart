import 'package:prism_ui/icons/icons.dart' as prism;

/// The bottom dock's icons, drawn on prism_ui's 24×24 stroke engine (there
/// are no tab glyphs in the package's own set).
abstract final class DockGlyphs {
  static const home = prism.Glyph([
    prism.GlyphPolyline([
      prism.GlyphVertex(4, 20),
      prism.GlyphVertex(4, 10.4),
      prism.GlyphVertex(12, 3.8),
      prism.GlyphVertex(20, 10.4),
      prism.GlyphVertex(20, 20),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(9.4, 20),
      prism.GlyphVertex(9.4, 14.4),
      prism.GlyphVertex(14.6, 14.4),
      prism.GlyphVertex(14.6, 20),
    ], role: prism.GlyphRole.line),
  ]);

  /// Earth mode's home: the globe.
  static const globe = prism.Glyph([
    prism.GlyphCircle(12, 12, 8.2, role: prism.GlyphRole.line),
    prism.GlyphOval(7.4, 3.8, 16.6, 20.2, role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(3.8, 12),
      prism.GlyphVertex(20.2, 12),
    ], role: prism.GlyphRole.line),
  ]);

  static const proxies = prism.Glyph([
    prism.GlyphCircle(12, 12, 2.6, role: prism.GlyphRole.line),
    prism.GlyphCircle(5, 12, 2.2, role: prism.GlyphRole.line),
    prism.GlyphCircle(19, 5.6, 2.2, role: prism.GlyphRole.line),
    prism.GlyphCircle(19, 18.4, 2.2, role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(6.9, 10.9),
      prism.GlyphVertex(10, 11),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(17.4, 7),
      prism.GlyphVertex(13.9, 10.3),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(17.4, 17),
      prism.GlyphVertex(13.9, 13.7),
    ], role: prism.GlyphRole.line),
  ]);

  static const profiles = prism.Glyph([
    prism.GlyphPolyline([
      prism.GlyphVertex(12, 3.4),
      prism.GlyphVertex(20.8, 8.2),
      prism.GlyphVertex(12, 13),
      prism.GlyphVertex(3.2, 8.2),
    ], closed: true, role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(3.2, 12.4),
      prism.GlyphVertex(12, 17.2),
      prism.GlyphVertex(20.8, 12.4),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(3.2, 16.4),
      prism.GlyphVertex(12, 21.2),
      prism.GlyphVertex(20.8, 16.4),
    ], role: prism.GlyphRole.line),
  ]);

  static const tools = prism.Glyph([
    prism.GlyphBox(3.6, 3.6, 10.4, 10.4, 2.4, role: prism.GlyphRole.line),
    prism.GlyphBox(13.6, 3.6, 20.4, 10.4, 2.4, role: prism.GlyphRole.line),
    prism.GlyphBox(3.6, 13.6, 10.4, 20.4, 2.4, role: prism.GlyphRole.line),
    prism.GlyphBox(13.6, 13.6, 20.4, 20.4, 2.4, role: prism.GlyphRole.line),
  ]);

  static const settings = prism.Glyph([
    prism.GlyphCircle(12, 12, 3.2, role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(12, 3.2),
      prism.GlyphVertex(12, 6.4),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(12, 17.6),
      prism.GlyphVertex(12, 20.8),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(3.2, 12),
      prism.GlyphVertex(6.4, 12),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(17.6, 12),
      prism.GlyphVertex(20.8, 12),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(5.8, 5.8),
      prism.GlyphVertex(8.1, 8.1),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(15.9, 15.9),
      prism.GlyphVertex(18.2, 18.2),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(18.2, 5.8),
      prism.GlyphVertex(15.9, 8.1),
    ], role: prism.GlyphRole.line),
    prism.GlyphPolyline([
      prism.GlyphVertex(8.1, 15.9),
      prism.GlyphVertex(5.8, 18.2),
    ], role: prism.GlyphRole.line),
  ]);
}
