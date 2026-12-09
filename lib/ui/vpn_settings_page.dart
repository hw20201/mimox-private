import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart';
import 'adaptive.dart';
import 'android_vpn.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_bridge.dart';
import 'widgets.dart';

/// 设置 → VPN (Android): the VpnService options, moved out of the main
/// settings page so that page stays a short index.
class VpnSettingsPage extends ConsumerWidget {
  const VpnSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    Widget icon(IconData i, [Color? c]) => IconBadge(i, size: 32, color: c);
    return PrismBridge(
      child: MimoPageScaffold(
        appBar: mimoBar(context, 'VPN'),
        body: AdaptiveListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [AndroidVpnGroup(s: s, icon: icon)],
        ),
      ),
    );
  }
}
