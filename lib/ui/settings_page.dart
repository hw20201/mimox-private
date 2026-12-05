import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart';
import '../app/settings.dart';
import 'backup_page.dart';
import 'common.dart';
import 'advanced_settings_page.dart';
import 'palettes.dart';
import 'mimo_dropdown.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'widgets.dart';
import '../app/desktop_shell.dart' show Autostart;
import '../core_bridge/mihomo_api.dart';
import '../core_bridge/tun_service.dart';
import 'tun_page.dart';
import 'update_ui.dart';
import '../app/update_controller.dart';
import '../app/version.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'android_vpn.dart';
import 'segments.dart';
import 'takeover.dart';

/// SPEC §2.8. "界面模式" is always the first entry, in every mode (F-SET-7).
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    final st = ref.watch(settingsProvider);

    Widget icon(IconData i, [Color? c]) => IconBadge(i, size: 32, color: c);

    return PrismBridge(
      child: AdaptiveListView(
      // The dock floats over the page: keep the last row above it.
      padding: EdgeInsets.only(top: 8, bottom: 24 + MediaQuery.paddingOf(context).bottom),
      children: [
        SettingsGroup(
          title: tr('界面'),
          children: [
            PrismTile(
              leading: icon(Icons.tune_rounded),
              title: Text(tr('界面模式')),
              // The selector sits under the title so long translations still fit.
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(switch (st.uiMode) {
                    UiMode.earth => tr('地球：首页是地球，节点按地区显示为地标'),
                    UiMode.standard => tr('标准'),
                    UiMode.advanced => tr('高级：显示全部开发和调试入口'),
                  }),
                  const SizedBox(height: 8),
                  SlidingSegments<UiMode>(
                    segments: [
                      Segment(UiMode.earth, tr('地球'), icon: Icons.public),
                      Segment(UiMode.standard, tr('标准')),
                      Segment(UiMode.advanced, tr('高级')),
                    ],
                    selected: st.uiMode,
                    onChanged: (v) => st.uiMode = v,
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
            PrismTile(
              leading: icon(Icons.translate_rounded, Mimo.cyan),
              title: Text(tr('语言')),
              trailing: MimoDropdown<String>(
                value: st.language,
                items: [
                  DropdownMenuItem(value: 'system', child: Text(tr('跟随系统'))),
                  DropdownMenuItem(value: 'zh', child: Text(tr('中文'))),
                  DropdownMenuItem(value: 'en', child: Text('English')),
                ],
                onChanged: (v) => st.language = v!,
              ),
            ),
            PrismTile(
              leading: icon(Icons.dark_mode_rounded, Mimo.indigo),
              title: Text(tr('主题')),
              subtitle: st.uiMode == UiMode.earth ? Text(tr('地球模式下所有页面使用太空深色')) : null,
              trailing: MimoDropdown<ThemeMode>(
                value: st.themeMode,
                items: [
                  DropdownMenuItem(
                    value: ThemeMode.system,
                    child: Text(tr('跟随系统')),
                  ),
                  DropdownMenuItem(
                    value: ThemeMode.light,
                    child: Text(tr('浅色')),
                  ),
                  DropdownMenuItem(
                    value: ThemeMode.dark,
                    child: Text(tr('深色')),
                  ),
                ],
                onChanged: (v) => st.themeMode = v!,
              ),
            ),
            PrismTile(
              leading: icon(Icons.color_lens_rounded, Mimo.violet),
              title: Text(tr('配色')),
              trailing: MimoDropdown<String>(
                value: paletteById(st.palette).id,
                items: [
                  for (final p in palettes)
                    DropdownMenuItem(
                      value: p.id,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 34,
                            height: 18,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(colors: p.accent),
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(p.name),
                        ],
                      ),
                    ),
                ],
                onChanged: (v) => st.palette = v!,
              ),
            ),
            // Material You: an Android feature, so only there.
            if (Platform.isAndroid)
              PrismSwitchTile(
                leading: icon(Icons.palette_rounded, Mimo.pink),
                title: Text(tr('动态取色')),
                subtitle: Text(tr('强调色跟随壁纸（Android 12+）')),
                value: st.dynamicColor,
                onChanged: (v) => st.dynamicColor = v,
              ),
          ],
        ),
        if (Platform.isAndroid) AndroidVpnGroup(s: s, icon: icon),
        if (TunService.supported)
          SettingsGroup(
            title: tr('接管方式'),
            children: [
              // The same buttons as on the home page and in the sidebar:
              // outlined = chosen, takes effect when connected; filled = in
              // effect now. Tap a chosen one again to turn it off.
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: TakeoverModes(s: s, showSummary: false),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 2, 16, 8),
                child: Text(
                  s.running
                      ? tr('高亮：正在生效。描边：已选择，但还没有生效。再点一次取消。')
                      : tr('描边：已选择，连接后生效。连接后高亮的就是正在生效的。再点一次取消。'),
                  style: TextStyle(color: Mimo.of(context).muted, fontSize: 12),
                ),
              ),
              PrismTile(
                leading: icon(Icons.rule_folder_outlined),
                title: Text(tr('程序与服务')),
                subtitle: Text(takeoverSummary(s)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => push(context, const TunPage()),
              ),
            ],
          ),
        if (TunService.supported)
          SettingsGroup(
            title: tr('桌面'),
            children: [
              PrismSwitchTile(
                leading: icon(Icons.minimize_rounded),
                title: Text(tr('关闭窗口时留在托盘')),
                subtitle: Text(tr('从托盘菜单「退出」才真正退出')),
                value: st.closeToTray,
                onChanged: (v) => st.closeToTray = v,
              ),
              _AutostartTile(icon: icon(Icons.power_settings_new_rounded)),
            ],
          ),
        SettingsGroup(
          title: tr('订阅'),
          children: [
            PrismSwitchTile(
              leading: icon(Icons.update_rounded),
              title: Text(tr('自动更新订阅')),
              subtitle: Text(tr('App 打开时按每个订阅的间隔检查；失败时保留旧数据')),
              value: st.autoUpdate,
              onChanged: (v) => st.autoUpdate = v,
            ),
            PrismTile(
              leading: icon(Icons.edit_note_rounded),
              title: Text(tr('更新时我的节点修改')),
              subtitle: Text(tr('手动更新订阅后，对你改过的节点怎么处理；自动更新总是保留')),
              trailing: MimoDropdown<String>(
                value: st.patchPolicy,
                items: [
                  DropdownMenuItem(value: 'ask', child: Text(tr('每次询问'))),
                  DropdownMenuItem(value: 'keep', child: Text(tr('总是保留'))),
                  DropdownMenuItem(value: 'discard', child: Text(tr('总是丢弃'))),
                ],
                onChanged: (v) => st.patchPolicy = v!,
              ),
            ),
          ],
        ),
        SettingsGroup(
          title: tr('测速'),
          children: [
            PrismTile(
              leading: icon(Icons.speed_rounded, Mimo.cyan),
              title: Text(tr('测速地址')),
              subtitle: Text(st.testUrl),
              onTap: () async {
                final v = await promptText(
                  context,
                  tr('测速地址'),
                  initial: st.testUrl,
                );
                if (v != null) st.testUrl = v;
              },
            ),
            PrismTile(
              leading: icon(Icons.timer_rounded, Mimo.cyan),
              title: Text(tr('超时')),
              subtitle: Text('${st.testTimeoutMs} ms'),
              onTap: () async {
                final v = await promptText(
                  context,
                  tr('超时（毫秒）'),
                  initial: '${st.testTimeoutMs}',
                );
                final n = int.tryParse(v ?? '');
                if (n != null && n >= 500 && n <= 30000) st.testTimeoutMs = n;
              },
            ),
          ],
        ),
        SettingsGroup(
          title: tr('高级'),
          children: [
            PrismTile(
              leading: icon(Icons.tune_rounded, Mimo.indigo),
              title: Text(tr('高级设置')),
              subtitle: Text(tr('端口与局域网、DNS、嗅探、连接、TUN、GEO 数据、日志等')),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => push(context, const AdvancedSettingsPage()),
            ),
          ],
        ),
        SettingsGroup(
          title: tr('数据'),
          children: [
            PrismTile(
              leading: icon(Icons.backup_rounded, Mimo.of(context).fair),
              title: Text(tr('备份与恢复')),
              subtitle: Text(tr('加密备份全部配置、节点、覆写和设置')),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => push(context, const BackupPage()),
            ),
          ],
        ),
        SettingsGroup(
          title: tr('关于'),
          children: [
            _CoreVersionTile(api: s.api),
            if (UpdateController.supported) UpdateTiles(s: s, icon: (i) => icon(i)),
            PrismTile(
              leading: icon(Icons.public_rounded, Mimo.cyan),
              title: Text(tr('地球贴图')),
              subtitle: Text(
                tr(
                  'NASA Blue Marble / Black Marble（公有领域）· 云图：Solar System Scope（CC BY 4.0）',
                ),
              ),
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
  Widget build(BuildContext context) => SwitchListTile(
        secondary: widget.icon,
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
        builder: (context, snap) => ListTile(
          leading: const LogoMark(size: 32),
          title: const Text('MimoX $appVersion'),
          subtitle: Text(
            tr('内核 mihomo {0} · GPL-3.0', [snap.data ?? tr('（连接后显示版本）')]),
          ),
        ),
      );
}
