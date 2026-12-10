import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'common.dart';
import 'option_sheet.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'profiles_page.dart';
import 'theme.dart';
import 'widgets.dart';

/// 设置 → 订阅: when subscriptions refresh and what happens to the nodes the
/// user edited by hand. The subscriptions themselves stay in 配置.
class SubscriptionSettingsPage extends ConsumerWidget {
  const SubscriptionSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(settingsProvider);
    final m = Mimo.of(context);
    Widget icon(IconData i) => IconBadge(i, size: 32);

    return PrismBridge(
      child: MimoPageScaffold(
        appBar: mimoBar(context, tr('订阅')),
        body: AdaptiveListView(
          padding: const EdgeInsets.only(top: 8, bottom: 32),
          children: [
            SettingsGroup(
              title: tr('订阅'),
              children: [
                PrismTile(
                  leading: icon(Icons.layers_rounded),
                  title: Text(tr('订阅管理')),
                  subtitle: Text(tr('添加、更新和排序订阅')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(context, const ProfilesPageRoute()),
                ),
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
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        switch (st.patchPolicy) {
                          'keep' => tr('总是保留'),
                          'discard' => tr('总是丢弃'),
                          _ => tr('每次询问'),
                        },
                        style: TextStyle(color: m.muted),
                      ),
                      const SizedBox(width: 4),
                      Icon(Icons.chevron_right_rounded, color: m.muted, size: 20),
                    ],
                  ),
                  onTap: () async {
                    final v = await showOptionSheet<String>(
                      context,
                      title: tr('更新时我的节点修改'),
                      selected: st.patchPolicy,
                      options: [
                        OptionItem('ask', tr('每次询问')),
                        OptionItem('keep', tr('总是保留')),
                        OptionItem('discard', tr('总是丢弃')),
                      ],
                    );
                    if (v != null) st.patchPolicy = v;
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
