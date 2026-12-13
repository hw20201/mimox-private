import 'package:material_ui/material_ui.dart';

import '../page_chrome.dart';
import '../theme.dart';

/// Place above the globe and below the controls. The caller includes the
/// status bar and the fade past the buttons in the height of this strip.
class EarthTopBlur extends StatelessWidget {
  const EarthTopBlur({super.key});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final reduceEffects =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.highContrastOf(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final height = bounds.maxHeight;
        if (height <= 0) return const SizedBox.shrink();
        // FlowCat's FloatingHeader holds the tint through the safe area,
        // then uses the same eight-step easeInOut ramp as MimoEdgeBlur.
        return MimoEdgeBlur(
          tint: spaceShade.bg,
          tintAlpha: .9,
          hold: (top / height).clamp(0.0, .99),
          sigma: 10,
          blur: !reduceEffects,
        );
      },
    );
  }
}
