import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'option_sheet.dart';
import 'palettes.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'widgets.dart';

/// 设置 → 外观: language and the accent palette. Earth is the only UI and it
/// is always the dark space theme, so there is no light/dark choice any
/// more; Material You is one option inside the palette picker instead of a
/// separate switch, because both decide the same accent colour.
class AppearancePage extends ConsumerWidget {
  const AppearancePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(settingsProvider);
    final m = Mimo.of(context);

    Widget icon(IconData i) => IconBadge(i, size: 32);
    Widget value(String text) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, style: TextStyle(color: m.muted)),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, color: m.muted, size: 20),
          ],
        );

    String langLabel() => switch (st.language) {
          'zh' => tr('中文'),
          'en' => 'English',
          _ => tr('跟随系统'),
        };
    final paletteName = st.dynamicColor
        ? tr('跟随壁纸')
        : paletteById(st.palette).name;

    return PrismBridge(
      child: MimoPageScaffold(
        appBar: mimoBar(context, tr('外观')),
        body: AdaptiveListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [
            SettingsGroup(
              title: tr('界面'),
              children: [
                PrismTile(
                  leading: icon(Icons.translate_rounded),
                  title: Text(tr('语言')),
                  trailing: value(langLabel()),
                  onTap: () async {
                    final v = await showOptionSheet<String>(
                      context,
                      title: tr('语言'),
                      selected: st.language,
                      options: [
                        OptionItem('system', tr('跟随系统')),
                        OptionItem('zh', tr('中文')),
                        OptionItem('en', 'English'),
                      ],
                    );
                    if (v != null) st.language = v;
                  },
                ),
                PrismTile(
                  leading: icon(Icons.color_lens_rounded),
                  title: Text(tr('配色')),
                  subtitle: st.dynamicColor
                      ? Text(tr('强调色跟随壁纸（Android 12+）'))
                      : null,
                  trailing: value(paletteName),
                  onTap: () async {
                    final v = await showOptionSheet<String>(
                      context,
                      title: tr('配色'),
                      selected: st.dynamicColor ? 'dynamic' : st.palette,
                      options: [
                        if (Platform.isAndroid)
                          OptionItem(
                            'dynamic',
                            tr('跟随壁纸（动态取色）'),
                            leading: Icon(
                              Icons.wallpaper_rounded,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        for (final p in palettes)
                          OptionItem(
                            p.id,
                            p.name,
                            leading: Container(
                              width: 34,
                              height: 18,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(colors: p.accent),
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                          ),
                      ],
                    );
                    if (v == null) return;
                    if (v == 'dynamic') {
                      st.dynamicColor = true;
                    } else {
                      st.dynamicColor = false;
                      st.palette = v;
                    }
                  },
                ),
              ],
            ),
            const _ThemePreview(),
          ],
        ),
      ),
    );
  }
}

/// A small sample of the current accent, so picking a palette shows its
/// effect without leaving the page.
class _ThemePreview extends StatelessWidget {
  const _ThemePreview();

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: prism.Card(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 6,
              decoration: BoxDecoration(
                gradient: m.accent,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Text(
                  'MimoX',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Mimo.violet.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    tr('预览'),
                    style: TextStyle(fontSize: 12, color: Mimo.violet),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _SamplePill(icon: Icons.bolt_rounded, label: '23 ms', color: m.good),
                const SizedBox(width: 8),
                _SamplePill(
                  icon: Icons.public_rounded,
                  label: tr('地球'),
                  color: Theme.of(context).colorScheme.primary,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SamplePill extends StatelessWidget {
  const _SamplePill({required this.icon, required this.label, required this.color});
  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text(label, style: TextStyle(fontSize: 12, color: color)),
          ],
        ),
      );
}
