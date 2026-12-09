import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../core_bridge/tun_service.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'common.dart';
import 'dns_page.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'takeover.dart';
import 'theme.dart';
import 'tun_page.dart';
import 'widgets.dart';

/// 设置 → 网络与接管: the local port and LAN access, IPv6, DNS/TUN, the speed
/// test, and how MimoX takes over traffic. These used to be split between
/// the settings page, 高级设置 and a desktop-only group.
class NetworkSettingsPage extends ConsumerWidget {
  const NetworkSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStateProvider);
    final st = ref.watch(settingsProvider);
    final m = Mimo.of(context);

    Future<void> applied({bool reconnect = false, bool vpnRestart = false}) async {
      if (!s.running) return;
      if (vpnRestart && Platform.isAndroid) {
        if (await confirm(
          context,
          tr('重新连接？'),
          tr('这个设置要重建 VPN 才生效，会断开几秒。'),
          ok: tr('重新连接'),
        )) {
          await s.disconnect();
          await s.connect();
        } else if (context.mounted) {
          snack(context, tr('重新连接后生效'));
        }
        return;
      }
      if (reconnect) {
        snack(context, tr('重新连接后生效'));
        return;
      }
      await s.reapply();
      if (context.mounted && s.lastError != null) snack(context, s.lastError!);
    }

    Widget icon(IconData i) => IconBadge(i, size: 32);

    return PrismBridge(
      child: MimoPageScaffold(
        appBar: mimoBar(context, tr('网络与接管')),
        body: AdaptiveListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [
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
                      style: TextStyle(color: m.muted, fontSize: 12),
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
            SettingsGroup(
              title: tr('本地网络'),
              children: [
                PrismTile(
                  leading: icon(Icons.lan_rounded),
                  title: Text(tr('本地端口（HTTP + SOCKS）')),
                  subtitle: Text('${st.mixedPort}'),
                  onTap: () async {
                    final v = await promptText(
                      context,
                      tr('本地端口'),
                      initial: '${st.mixedPort}',
                    );
                    final n = int.tryParse(v ?? '');
                    if (n == null || n < 1024 || n > 65535) return;
                    st.mixedPort = n;
                    // The VPN's HTTP proxy is pinned to this port when it is built.
                    await applied(vpnRestart: Platform.isAndroid && st.vpnHttpProxy);
                  },
                ),
                PrismSwitchTile(
                  leading: icon(Icons.six_k_rounded),
                  title: const Text('IPv6'),
                  subtitle: Text(tr('允许通过 IPv6 连接')),
                  value: st.ipv6,
                  onChanged: (v) async {
                    st.ipv6 = v;
                    await applied(vpnRestart: Platform.isAndroid);
                  },
                ),
                PrismSwitchTile(
                  leading: icon(Icons.wifi_tethering_rounded),
                  title: Text(tr('允许局域网连接')),
                  subtitle: Text(
                    st.allowLan
                        ? tr('已开启，用户名 {0}', [st.lanUser])
                        : tr('开启时必须设置用户名和密码'),
                  ),
                  value: st.allowLan,
                  onChanged: (v) async {
                    if (!v) {
                      await st.setAllowLan(false);
                      // Credentials decide whether the HTTP proxy can be attached.
                      return applied(vpnRestart: Platform.isAndroid && st.vpnHttpProxy);
                    }
                    final creds = await _lanCredentials(context, st.lanUser);
                    if (creds == null) return;
                    await st.setAllowLan(
                      true,
                      user: creds.$1,
                      password: creds.$2,
                    );
                    await applied(vpnRestart: Platform.isAndroid && st.vpnHttpProxy);
                  },
                ),
                PrismTile(
                  leading: icon(Icons.dns_rounded),
                  title: Text(tr('DNS 与 TUN')),
                  subtitle: Text(tr('整段 DNS 配置、域名嗅探模板、TUN 协议栈和 MTU')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(context, const DnsTunPage()),
                ),
              ],
            ),
            SettingsGroup(
              title: tr('测速'),
              children: [
                PrismTile(
                  leading: icon(Icons.speed_rounded),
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
                  leading: icon(Icons.timer_rounded),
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
                PrismTile(
                  leading: icon(Icons.speed_rounded),
                  title: Text(tr('同时测速的节点数')),
                  subtitle: Text(tr('地区和全部测速时同时进行的数量')),
                  trailing: Text(
                    '${st.testConcurrency}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  onTap: () async {
                    final v = await promptText(
                      context,
                      tr('同时测速的节点数'),
                      initial: '${st.testConcurrency}',
                    );
                    final n = int.tryParse(v ?? '');
                    if (n != null && n >= 1 && n <= 64) st.testConcurrency = n;
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<(String, String)?> _lanCredentials(
    BuildContext context,
    String? user,
  ) {
    final u = TextEditingController(text: user);
    final p = TextEditingController();
    return prism.showFloatingDialog<(String, String)>(
      context: context,
      child: Builder(
        builder: (c) => prism.AlertDialog(
          title: tr('局域网认证'),
          hasFields: true,
          actions: [
            prism.TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(tr('取消')),
            ),
            prism.FilledButton(
              onPressed: () {
                if (u.text.trim().isEmpty || p.text.isEmpty) return;
                Navigator.pop(c, (u.text.trim(), p.text));
              },
              child: Text(tr('开启')),
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              prism.TextField(
                controller: u,
                decoration: prism.InputDecoration(hintText: tr('用户名')),
              ),
              const SizedBox(height: 8),
              prism.TextField(
                controller: p,
                obscureText: true,
                decoration: prism.InputDecoration(hintText: tr('密码')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
