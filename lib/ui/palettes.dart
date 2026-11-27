import 'package:material_ui/material_ui.dart';

/// One brightness of a palette.
class Shade {
  const Shade({
    required this.bg,
    required this.panel,
    required this.panelHigh,
    required this.border,
    required this.text,
    required this.muted,
  });
  final Color bg, panel, panelHigh, border, text, muted;
}

/// A colour scheme the user can pick in 设置 → 配色 (docs/M3.2.md R1).
/// Most follow well-known editor / app palettes.
class Palette {
  const Palette({
    required this.id,
    required this.name,
    required this.accent,
    required this.dark,
    required this.light,
  });
  final String id, name;

  /// Accent gradient stops; the first one is the primary colour.
  final List<Color> accent;
  final Shade dark, light;

  Color get primary => accent.first;
  Color get secondary => accent.last;
}

const palettes = <Palette>[
  Palette(
    id: 'aurora',
    name: 'Aurora',
    accent: [Color(0xFF7C5CFF), Color(0xFF4F6BFF), Color(0xFF22D3EE)],
    dark: Shade(
      bg: Color(0xFF080B16),
      panel: Color(0xFF10152A),
      panelHigh: Color(0xFF181F3A),
      border: Color(0xFF222A4A),
      text: Color(0xFFE8EBF7),
      muted: Color(0xFF8A92B4),
    ),
    light: Shade(
      bg: Color(0xFFF2F4FA),
      panel: Color(0xFFFFFFFF),
      panelHigh: Color(0xFFEDF0F8),
      border: Color(0xFFE2E6F1),
      text: Color(0xFF12162A),
      muted: Color(0xFF69708E),
    ),
  ),
  Palette(
    id: 'ocean',
    name: 'Ocean',
    accent: [Color(0xFF0A84FF), Color(0xFF32ADE6), Color(0xFF64D2FF)],
    dark: Shade(
      bg: Color(0xFF000000),
      panel: Color(0xFF1C1C1E),
      panelHigh: Color(0xFF2C2C2E),
      border: Color(0xFF38383A),
      text: Color(0xFFF2F2F7),
      muted: Color(0xFF8E8E93),
    ),
    light: Shade(
      bg: Color(0xFFF2F2F7),
      panel: Color(0xFFFFFFFF),
      panelHigh: Color(0xFFE5E5EA),
      border: Color(0xFFD1D1D6),
      text: Color(0xFF000000),
      muted: Color(0xFF6C6C70),
    ),
  ),
  Palette(
    id: 'nord',
    name: 'Nord',
    accent: [Color(0xFF88C0D0), Color(0xFF81A1C1), Color(0xFF5E81AC)],
    dark: Shade(
      bg: Color(0xFF2E3440),
      panel: Color(0xFF3B4252),
      panelHigh: Color(0xFF434C5E),
      border: Color(0xFF4C566A),
      text: Color(0xFFECEFF4),
      muted: Color(0xFFA3ABBA),
    ),
    light: Shade(
      bg: Color(0xFFECEFF4),
      panel: Color(0xFFFFFFFF),
      panelHigh: Color(0xFFE5E9F0),
      border: Color(0xFFD8DEE9),
      text: Color(0xFF2E3440),
      muted: Color(0xFF616E88),
    ),
  ),
  Palette(
    id: 'dracula',
    name: 'Dracula',
    accent: [Color(0xFFBD93F9), Color(0xFFFF79C6), Color(0xFF8BE9FD)],
    dark: Shade(
      bg: Color(0xFF21222C),
      panel: Color(0xFF282A36),
      panelHigh: Color(0xFF343746),
      border: Color(0xFF44475A),
      text: Color(0xFFF8F8F2),
      muted: Color(0xFF9EA4C4),
    ),
    light: Shade(
      bg: Color(0xFFF6F4FB),
      panel: Color(0xFFFFFFFF),
      panelHigh: Color(0xFFEDE9F7),
      border: Color(0xFFDCD5EE),
      text: Color(0xFF282A36),
      muted: Color(0xFF6C6783),
    ),
  ),
  Palette(
    id: 'catppuccin',
    name: 'Catppuccin',
    accent: [Color(0xFFCBA6F7), Color(0xFFF5C2E7), Color(0xFF89DCEB)],
    dark: Shade(
      bg: Color(0xFF11111B),
      panel: Color(0xFF1E1E2E),
      panelHigh: Color(0xFF313244),
      border: Color(0xFF45475A),
      text: Color(0xFFCDD6F4),
      muted: Color(0xFFA6ADC8),
    ),
    light: Shade(
      bg: Color(0xFFDCE0E8),
      panel: Color(0xFFEFF1F5),
      panelHigh: Color(0xFFE6E9EF),
      border: Color(0xFFCCD0DA),
      text: Color(0xFF4C4F69),
      muted: Color(0xFF6C6F85),
    ),
  ),
  Palette(
    id: 'tokyo',
    name: 'Tokyo Night',
    accent: [Color(0xFF7AA2F7), Color(0xFFBB9AF7), Color(0xFF7DCFFF)],
    dark: Shade(
      bg: Color(0xFF16161E),
      panel: Color(0xFF1A1B26),
      panelHigh: Color(0xFF24283B),
      border: Color(0xFF292E42),
      text: Color(0xFFC0CAF5),
      muted: Color(0xFF7A82A8),
    ),
    light: Shade(
      bg: Color(0xFFE1E2E7),
      panel: Color(0xFFF4F4F8),
      panelHigh: Color(0xFFE9E9ED),
      border: Color(0xFFD0D2DB),
      text: Color(0xFF343B58),
      muted: Color(0xFF6172B0),
    ),
  ),
  Palette(
    id: 'rosepine',
    name: 'Rosé Pine',
    accent: [Color(0xFFC4A7E7), Color(0xFFEBBCBA), Color(0xFF9CCFD8)],
    dark: Shade(
      bg: Color(0xFF191724),
      panel: Color(0xFF1F1D2E),
      panelHigh: Color(0xFF26233A),
      border: Color(0xFF403D52),
      text: Color(0xFFE0DEF4),
      muted: Color(0xFF908CAA),
    ),
    light: Shade(
      bg: Color(0xFFFAF4ED),
      panel: Color(0xFFFFFAF3),
      panelHigh: Color(0xFFF2E9E1),
      border: Color(0xFFDFDAD9),
      text: Color(0xFF575279),
      muted: Color(0xFF797593),
    ),
  ),
  Palette(
    id: 'solarized',
    name: 'Solarized',
    accent: [Color(0xFF268BD2), Color(0xFF2AA198), Color(0xFF859900)],
    dark: Shade(
      bg: Color(0xFF002B36),
      panel: Color(0xFF073642),
      panelHigh: Color(0xFF0D4350),
      border: Color(0xFF1A5361),
      text: Color(0xFFEEE8D5),
      muted: Color(0xFF93A1A1),
    ),
    light: Shade(
      bg: Color(0xFFEEE8D5),
      panel: Color(0xFFFDF6E3),
      panelHigh: Color(0xFFF5EFDC),
      border: Color(0xFFDDD6C1),
      text: Color(0xFF073642),
      muted: Color(0xFF657B83),
    ),
  ),
  Palette(
    id: 'gruvbox',
    name: 'Gruvbox',
    accent: [Color(0xFFFE8019), Color(0xFFFABD2F), Color(0xFFB8BB26)],
    dark: Shade(
      bg: Color(0xFF1D2021),
      panel: Color(0xFF282828),
      panelHigh: Color(0xFF32302F),
      border: Color(0xFF3C3836),
      text: Color(0xFFEBDBB2),
      muted: Color(0xFFA89984),
    ),
    light: Shade(
      bg: Color(0xFFF2E5BC),
      panel: Color(0xFFFBF1C7),
      panelHigh: Color(0xFFEBDBB2),
      border: Color(0xFFD5C4A1),
      text: Color(0xFF3C3836),
      muted: Color(0xFF7C6F64),
    ),
  ),
  Palette(
    id: 'sunset',
    name: 'Sunset',
    accent: [Color(0xFFFF6B6B), Color(0xFFFF8E53), Color(0xFFFFC371)],
    dark: Shade(
      bg: Color(0xFF140C10),
      panel: Color(0xFF1E1418),
      panelHigh: Color(0xFF2A1C22),
      border: Color(0xFF3A262E),
      text: Color(0xFFF7E9EC),
      muted: Color(0xFFB49AA2),
    ),
    light: Shade(
      bg: Color(0xFFFFF5F2),
      panel: Color(0xFFFFFFFF),
      panelHigh: Color(0xFFFFEBE5),
      border: Color(0xFFF5D9D1),
      text: Color(0xFF2A1A1F),
      muted: Color(0xFF8C6E76),
    ),
  ),
  Palette(
    id: 'forest',
    name: 'Forest',
    accent: [Color(0xFF10B981), Color(0xFF14B8A6), Color(0xFF84CC16)],
    dark: Shade(
      bg: Color(0xFF07110D),
      panel: Color(0xFF0E1A15),
      panelHigh: Color(0xFF15261F),
      border: Color(0xFF1F352B),
      text: Color(0xFFE3F2EA),
      muted: Color(0xFF8BA89A),
    ),
    light: Shade(
      bg: Color(0xFFF1F7F3),
      panel: Color(0xFFFFFFFF),
      panelHigh: Color(0xFFE6F1EA),
      border: Color(0xFFD3E5DA),
      text: Color(0xFF10231A),
      muted: Color(0xFF5E7A6B),
    ),
  ),
  Palette(
    id: 'graphite',
    name: 'Graphite',
    accent: [Color(0xFF3B82F6), Color(0xFF6366F1), Color(0xFF94A3B8)],
    dark: Shade(
      bg: Color(0xFF0A0A0B),
      panel: Color(0xFF151517),
      panelHigh: Color(0xFF1F1F23),
      border: Color(0xFF2A2A30),
      text: Color(0xFFEDEDEF),
      muted: Color(0xFF8F8F99),
    ),
    light: Shade(
      bg: Color(0xFFF4F4F5),
      panel: Color(0xFFFFFFFF),
      panelHigh: Color(0xFFEDEDF0),
      border: Color(0xFFE0E0E5),
      text: Color(0xFF111114),
      muted: Color(0xFF6B6B75),
    ),
  ),
];

Palette paletteById(String id) =>
    palettes.firstWhere((p) => p.id == id, orElse: () => palettes.first);
