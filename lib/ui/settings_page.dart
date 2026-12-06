import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/desktop_shell.dart' show Autostart;
import '../app/providers.dart';
import '../core_bridge/tun_service.dart';
import '../l10n/l10n.dart';
import 'about_page.dart';
import 'adaptive.dart';
import 'advanced_settings_page.dart';
import 'appearance_page.dart';
import 'backup_page.dart';
import 'common.dart';
import 'network_settings_page.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'subscription_settings_page.dart';
import 'theme.dart';
import 'vpn_settings_page.dart';
import 'widgets.dart';

/// 设置 is an index, like FlowCat's: each group opens its own page, so no
/// single page grows into a wall of switches.
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(settingsProvider);
    Widget icon(IconData i, [Color? c]) => IconBadge(i, size: 32, color: c);
    Widget entry(IconData i, Color? c, String title, String sub, Widget page) => PrismTile(
          leading: icon(i, c),
          title: Text(title),
          subtitle: Text(sub),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => push(context, page),
        );

    return PrismBridge(
      child: AdaptiveListView(
        // The dock floats over the page: keep the last row above it.
        padding: EdgeInsets.only(top: 8, bottom: 24 + MediaQuery.paddingOf(context).bottom),
        children: [
          SettingsGroup(
            title: tr('外观'),
            children: [
              entry(
                Icons.palette_outlined,
                Mimo.violet,
                tr('外观'),
                tr('语言、主题与配色'),
                const AppearancePage(),
              ),
            ],
          ),
          SettingsGroup(
            title: tr('连接'),
            children: [
              entry(
                Icons.lan_rounded,
                Mimo.indigo,
                tr('网络与接管'),
                tr('接管方式、本地端口、DNS 与 TUN、测速'),
                const NetworkSettingsPage(),
              ),
              if (Platform.isAndroid)
                entry(
                  Icons.vpn_key_outlined,
                  Mimo.cyan,
                  'VPN',
                  tr('分应用代理、通知栏控制、开机自动连接'),
                  const VpnSettingsPage(),
                ),
              if (TunService.supported) ...[
                PrismSwitchTile(
                  leading: icon(Icons.minimize_rounded),
                  title: Text(tr('关闭窗口时留在托盘')),
                  subtitle: Text(tr('从托盘菜单「退出」才真正退出')),
                  value: st.closeToTray,
                  onChanged: (v) => st.closeToTray = v,
                ),
                _AutostartTile(icon: icon(Icons.power_settings_new_rounded)),
              ],
            ],
          ),
          SettingsGroup(
            title: tr('订阅'),
            children: [
              entry(
                Icons.layers_outlined,
                Mimo.cyan,
                tr('订阅'),
                tr('订阅管理、自动更新与节点修改策略'),
                const SubscriptionSettingsPage(),
              ),
            ],
          ),
          SettingsGroup(
            title: tr('高级'),
            children: [
              entry(
                Icons.tune_rounded,
                Mimo.indigo,
                tr('高级设置'),
                tr('内核参数、嗅探、GEO 数据与日志'),
                const AdvancedSettingsPage(),
              ),
            ],
          ),
          SettingsGroup(
            title: tr('数据'),
            children: [
              entry(
                Icons.backup_rounded,
                Mimo.pink,
                tr('备份与恢复'),
                tr('加密备份全部配置、节点、覆写和设置'),
                const BackupPage(),
              ),
            ],
          ),
          SettingsGroup(
            title: tr('关于'),
            children: [
              entry(
                Icons.info_outline_rounded,
                Mimo.cyan,
                tr('关于'),
                tr('版本、更新与地球贴图'),
                const AboutPage(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Start at login (a per-user Run entry; only written when switched on).
class _AutostartTile extends StatefulWidget {
  const _AutostartTile({required this.icon});
  final Widget icon;
  @override
  State<_AutostartTile> createState() => _AutostartTileState();
}

class _AutostartTileState extends State<_AutostartTile> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    Autostart.enabled().then((v) {
      if (mounted) setState(() => _on = v);
    });
  }

  @override
  Widget build(BuildContext context) => PrismSwitchTile(
        leading: widget.icon,
        title: Text(tr('开机启动')),
        subtitle: Text(tr('登录 Windows 后在托盘里启动')),
        value: _on ?? false,
        onChanged: _on == null
            ? null
            : (v) async {
                final err = await Autostart.set(v);
                if (!mounted) return;
                if (err != null) {
                  snack(this.context, err);
                } else {
                  setState(() => _on = v);
                }
              },
      );
}
