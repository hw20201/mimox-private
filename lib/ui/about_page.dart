import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart';
import '../app/update_controller.dart';
import '../app/version.dart';
import '../core_bridge/mihomo_api.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'update_ui.dart';
import 'widgets.dart';

/// 设置 → 关于: the version, update checking and where the globe imagery
/// comes from.
class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    Widget icon(IconData i) => IconBadge(i, size: 32);

    return PrismBridge(
      child: MimoPageScaffold(
        appBar: mimoBar(context, tr('关于')),
        body: AdaptiveListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [
            SettingsGroup(
              title: 'MimoX',
              children: [
                _CoreVersionTile(api: s.api),
                if (UpdateController.supported) UpdateTiles(s: s, icon: icon),
              ],
            ),
            SettingsGroup(
              title: tr('地球贴图'),
              children: [
                PrismTile(
                  leading: icon(Icons.public_rounded),
                  title: Text(tr('地球贴图')),
                  subtitle: Text(
                    tr('NASA Blue Marble / Black Marble（公有领域）· 云图：Solar System Scope（CC BY 4.0）'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CoreVersionTile extends StatefulWidget {
  const _CoreVersionTile({required this.api});
  final MihomoApi? api;

  @override
  State<_CoreVersionTile> createState() => _CoreVersionTileState();
}

class _CoreVersionTileState extends State<_CoreVersionTile> {
  Future<String?>? _future;

  @override
  void initState() {
    super.initState();
    _future = widget.api?.version();
  }

  @override
  void didUpdateWidget(covariant _CoreVersionTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.api, oldWidget.api)) {
      _future = widget.api?.version();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
        future: _future,
        builder: (context, snap) => PrismTile(
          leading: const LogoMark(size: 32),
          title: const Text('MimoX $appVersion'),
          subtitle: Text(
            tr('内核 mihomo {0} · GPL-3.0', [snap.data ?? tr('（连接后显示版本）')]),
          ),
        ),
      );
}
