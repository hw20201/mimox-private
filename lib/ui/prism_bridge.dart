import 'package:material_ui/material_ui.dart' hide Theme;
import 'package:prism_ui/prism_ui.dart' as prism;

import 'theme.dart';

/// Bridges MimoX's Material world into prism_ui while the UI migrates page by
/// page: everything below gets prism's own theme, view scope and glass switch,
/// so prism widgets can live inside the existing [MaterialApp].
class PrismBridge extends StatelessWidget {
  const PrismBridge({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final size = MediaQuery.sizeOf(context);
    final scheme = prism.ColorScheme.fromSeed(
      seedColor: Mimo.violet,
      brightness: m.dark ? Brightness.dark : Brightness.light,
      style: prism.ColorStyle.vivid,
    );
    return prism.Theme(
      data: prism.ThemeData(colorScheme: scheme),
      child: prism.ViewScope(
        size: size,
        isMobile: size.width < 600,
        child: prism.LiquidGlassScope(
          // Without Impeller the glass frosts instead of refracting; it is a
          // degradation, not a failure, so it stays on everywhere.
          enabled: true,
          child: child,
        ),
      ),
    );
  }
}
