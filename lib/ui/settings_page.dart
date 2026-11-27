import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart';
import '../app/settings.dart';
import 'backup_page.dart';
import 'common.dart';
import 'advanced_settings_page.dart';
import 'palettes.dart';
import 'mimo_dropdown.dart';
import 'theme.dart';
import 'widgets.dart';
import '../app/desktop_shell.dart' show Autostart;
import '../core_bridge/tun_service.dart';
import 'tun_page.dart';
import 'update_ui.dart';
import '../app/update_controller.dart';
import '../app/version.dart';
import '../l10n/l10n.dart';

/// SPEC §2.8. "界面模式" is always the first entry, in every mode (F-SET-7).
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    final st = ref.watch(settingsProvider);

    Widget icon(IconData i, [Color? c]) => IconBadge(i, size: 32, color: c);

    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 24),
      children: [
        SettingsGroup(
          title: tr('界面'),
          children: [
            ListTile(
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
                  SegmentedButton<UiMode>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: UiMode.earth,
                        label: Text(tr('地球')),
                        icon: const Icon(Icons.public, size: 16),
                      ),
                      ButtonSegment(
                        value: UiMode.standard,
                        label: Text(tr('标准')),
                      ),
                      ButtonSegment(
                        value: UiMode.advanced,
                        label: Text(tr('高级')),
                      ),
                    ],
                    selected: {st.uiMode},
                    onSelectionChanged: (v) => st.uiMode = v.single,
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
            ListTile(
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
            ListTile(
              leading: icon(Icons.dark_mode_rounded, Mimo.indigo),
              title: Text(tr('主题')),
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
            ListTile(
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
            SwitchListTile(
              secondary: icon(Icons.palette_rounded, Mimo.pink),
              title: Text(tr('动态取色')),
              subtitle: Text(tr('强调色跟随壁纸（Android 12+）')),
              value: st.dynamicColor,
              onChanged: (v) => st.dynamicColor = v,
            ),
          ],
        ),
        if (s.supportsSystemProxy)
          SettingsGroup(
            title: tr('系统代理'),
            children: [
              SwitchListTile(
                secondary: icon(
                  Icons.settings_ethernet_rounded,
                  Mimo.of(context).good,
                ),
                title: Text(tr('连接时设置系统代理')),
                subtitle: Text(
                  s.systemProxyActive
                      ? tr('已指向 127.0.0.1:{0}；断开或退出时恢复原来的设置', [st.mixedPort])
                      : tr('断开或退出时恢复原来的设置；关闭后只开放本地端口'),
                ),
                value: st.systemProxy,
                onChanged: s.busy ? null : s.setSystemProxy,
              ),
            ],
          ),
        if (TunService.supported)
          SettingsGroup(
            title: tr('桌面'),
            children: [
              ListTile(
                leading: icon(Icons.shield_outlined, Mimo.of(context).good),
                title: Text(tr('TUN 与按程序分流')),
                subtitle: Text(st.desktopTun
                    ? (s.tunStatus.running ? tr('TUN 运行中') : tr('已开启，连接时生效'))
                    : tr('让所有程序都经过 MimoX，并可以给程序指定策略组')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => push(context, const TunPage()),
              ),
              SwitchListTile(
                secondary: icon(Icons.minimize_rounded),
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
            SwitchListTile(
              secondary: icon(Icons.update_rounded),
              title: Text(tr('自动更新订阅')),
              subtitle: Text(tr('App 打开时按每个订阅的间隔检查；失败时保留旧数据')),
              value: st.autoUpdate,
              onChanged: (v) => st.autoUpdate = v,
            ),
            ListTile(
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
            ListTile(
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
            ListTile(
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
            ListTile(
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
            ListTile(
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
            FutureBuilder<String?>(
              future: s.api?.version(),
              builder: (context, snap) => ListTile(
                leading: const LogoMark(size: 32),
                title: const Text('MimoX $appVersion'),
                subtitle: Text(
                  tr('内核 mihomo {0} · GPL-3.0', [snap.data ?? tr('（连接后显示版本）')]),
                ),
              ),
            ),
            if (UpdateController.supported) UpdateTiles(s: s, icon: (i) => icon(i)),
            ListTile(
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
