import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../core_bridge/android_core.dart';
import '../core_bridge/core_controller.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_bridge.dart';
import 'prism_menu.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'glass.dart';
import 'widgets.dart';

/// 设置 → VPN (Android): the per-app proxy, the quick settings tile, boot
/// connect and the VpnService options v2rayNG / NekoBox have.
class AndroidVpnGroup extends StatefulWidget {
  const AndroidVpnGroup({super.key, required this.s, required this.icon});
  final AppState s;
  final Widget Function(IconData, [Color?]) icon;
  @override
  State<AndroidVpnGroup> createState() => _AndroidVpnGroupState();
}

class _AndroidVpnGroupState extends State<AndroidVpnGroup> {
  bool? _boot;
  String? _cardMode;

  AndroidCore? get _core => widget.s.core is AndroidCore ? widget.s.core as AndroidCore : null;

  @override
  void initState() {
    super.initState();
    _core?.bootConnect().then((v) {
      if (mounted) setState(() => _boot = v);
    });
    _core?.cardMode().then((v) {
      if (mounted) setState(() => _cardMode = v);
    });
  }

  /// VPN options apply when the VPN is rebuilt: offer to reconnect.
  Future<void> _changed(void Function() set) async {
    set();
    setState(() {});
    final s = widget.s;
    if (s.running &&
        await confirm(context, tr('重新连接？'), tr('这个设置要重建 VPN 才生效，会断开几秒。'), ok: tr('重新连接'))) {
      await s.disconnect();
      await s.connect();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final st = s.settings;
    final icon = widget.icon;
    return SettingsGroup(title: 'VPN', children: [
      PrismTile(
        leading: icon(Icons.apps_rounded, Mimo.violet),
        title: Text(tr('分应用代理')),
        subtitle: Text(switch (st.appMode) {
          AppMode.all => tr('全部应用走代理'),
          AppMode.deny => tr('黑名单：{0} 个应用不走代理', [st.apps.length]),
          AppMode.allow => tr('白名单：只有 {0} 个应用走代理', [st.apps.length]),
        }),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => push(context, const PerAppPage()),
      ),
      PrismTile(
        leading: icon(Icons.toggle_on_outlined, Mimo.cyan),
        title: Text(tr('通知栏快捷开关')),
        subtitle: Text(tr('下拉控制中心就能开关 VPN 或弹窗切换节点，不用打开 MimoX')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () {
          final core = _core;
          if (core != null) showTileGuide(context, core);
        },
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              icon(Icons.notifications_active_outlined, Mimo.violet),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr('通知栏控制卡片'), style: Theme.of(context).textTheme.bodyLarge),
                  const SizedBox(height: 2),
                  Text(
                    switch (_cardMode ?? 'native') {
                      'media' => tr('固定在通知栏媒体区，⏮ ⏭ 切换节点、中间按钮连接 / 断开（会与音乐播放器共用位置）'),
                      'plain' => tr('仅显示实时网速的精简通知，断开即消失'),
                      _ => tr('标准系统通知按钮（不抢占音乐播放器、不每秒刷新防折叠），支持断开和切换节点'),
                    },
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Mimo.of(context).muted),
                  ),
                ]),
              ),
            ]),
            const SizedBox(height: 10),
            GlassSegments<String>(
              segments: [
                GlassSegment('native', tr('原生卡片')),
                GlassSegment('media', tr('媒体卡片')),
                GlassSegment('plain', tr('普通通知')),
              ],
              selected: _cardMode ?? 'native',
              onChanged: _cardMode == null
                  ? null
                  : (v) async {
                      await _core?.setCardMode(v);
                      if (!mounted) return;
                      setState(() => _cardMode = v);
                      if (widget.s.running && context.mounted) snack(context, tr('通知栏样式已立即生效'));
                    },
            ),
          ],
        ),
      ),
      if ((_cardMode ?? 'native') == 'native')
        PrismTile(
          leading: icon(Icons.tune_rounded, Mimo.cyan),
          title: Text(tr('防折叠 / 通知设置')),
          subtitle: Text(tr('若在澎湃 OS 等系统上跨夜被归入「更多通知」，长按卡片点「设为重要 / 移出更多通知」，或点此进通知设置关闭过滤即可永久置顶')),
          trailing: const Icon(Icons.open_in_new_rounded, size: 18),
          onTap: () => _core?.openNotificationSettings(),
        ),
      PrismSwitchTile(
        leading: icon(Icons.bolt_rounded, Mimo.cyan),
        title: Text(tr('后台轻量模式')),
        subtitle: Text(tr('已连接并退到后台后自动关闭界面进程，仅保留独立 VPN 内核、控制卡片与磁贴（不断网、不中断听歌，省约 100 MB 内存）')),
        value: st.androidLightweight,
        onChanged: (v) {
          st.androidLightweight = v;
          setState(() {});
        },
      ),
      if (st.androidLightweight)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('退到后台等待时间（切回会取消；未连接时不退出）'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Mimo.of(context).muted),
              ),
              const SizedBox(height: 8),
              GlassSegments<int>(
                segments: [
                  GlassSegment(15, tr('15 秒')),
                  GlassSegment(30, tr('30 秒')),
                  GlassSegment(60, tr('60 秒')),
                ],
                selected: st.androidLightweightDelaySec,
                onChanged: (v) {
                  st.androidLightweightDelaySec = v;
                  setState(() {});
                },
              ),
            ],
          ),
        ),
      PrismSwitchTile(
        leading: icon(Icons.restart_alt_rounded),
        title: Text(tr('开机自动连接')),
        subtitle: Text(tr('手机开机后用上次的配置自动连接')),
        value: _boot ?? false,
        onChanged: _boot == null
            ? null
            : (v) async {
                await _core?.setBootConnect(v);
                setState(() => _boot = v);
              },
      ),
      PrismSwitchTile(
        leading: icon(Icons.alt_route_rounded),
        title: Text(tr('允许应用绕过 VPN')),
        subtitle: Text(tr('应用可以自己选择不走 VPN（例如部分银行、游戏加速器）；默认关闭更严格')),
        value: st.vpnAllowBypass,
        onChanged: (v) => _changed(() => st.vpnAllowBypass = v),
      ),
      PrismSwitchTile(
        leading: icon(Icons.lan_outlined),
        title: Text(tr('绕过局域网')),
        subtitle: Text(tr('局域网地址（打印机、NAS、投屏）不进入 VPN')),
        value: st.vpnBypassLan,
        onChanged: (v) => _changed(() => st.vpnBypassLan = v),
      ),
      PrismSwitchTile(
        leading: icon(Icons.http_rounded),
        title: Text(tr('附加 HTTP 代理')),
        subtitle: Text(
          st.mixedPortHasAuth
              ? tr('本地端口 {0} 已开启认证，凭据无法通过系统代理传递，不会附加 HTTP 代理', [st.mixedPort])
              : tr('给 VPN 附带 127.0.0.1:{0} 的 HTTP 代理，读取系统代理的应用直接走它（Android 10+）', [st.mixedPort]),
        ),
        value: st.vpnHttpProxy,
        onChanged: (v) => _changed(() => st.vpnHttpProxy = v),
      ),
      PrismTile(
        leading: icon(Icons.vpn_lock_outlined),
        title: Text(tr('系统 VPN 设置')),
        subtitle: Text(tr('「始终开启的 VPN」和「屏蔽未使用 VPN 的连接」在系统里设置')),
        trailing: const Icon(Icons.open_in_new_rounded, size: 18),
        onTap: () => _core?.openVpnSettings(),
      ),
    ]);
  }
}

/// Package prefixes of common apps from mainland China, for the quick
/// "国内应用" pick (by name only, so neither complete nor certain).
const _cnPrefixes = [
  'com.tencent.', 'com.taobao.', 'com.alibaba.', 'com.alipay.', 'com.eg.android.alipaygphone', 'com.sina.',
  'com.baidu.', 'com.netease.', 'com.xunmeng.', 'com.jingdong.', 'com.jd.', 'com.ss.android.', 'com.zhihu.',
  'com.sankuai.', 'com.dianping.', 'com.meituan.', 'com.xiaomi.', 'com.miui.', 'com.huawei.', 'com.hihonor.',
  'com.oppo.', 'com.coloros.', 'com.heytap.', 'com.vivo.', 'com.bbk.', 'tv.danmaku.bili', 'com.bilibili.',
  'com.kuaishou.', 'com.smile.gifmaker', 'com.autonavi.', 'com.ucmobile', 'com.youku.', 'com.qiyi.', 'com.iqiyi.',
  'com.unionpay', 'com.icbc', 'com.chinamworld.', 'cmb.pb', 'com.cmbchina.', 'com.ccb.', 'com.douban.',
  'com.xingin.', 'com.ximalaya.', 'com.kugou.', 'com.sohu.', 'com.qihoo.', 'com.wuba.', 'ctrip.', 'com.ctrip.',
  'com.mobileticket', 'com.sdu.didi.', 'com.didi.', 'com.eastmoney.', 'com.hexin.', 'com.meitu.', 'com.mt.mtxx',
  'com.cainiao.', 'com.dragon.read', 'com.tmall.', 'com.achievo.vipshop', 'com.pinduoduo', 'com.shizhuang.',
  'com.yuanshen', 'com.mihoyo.', 'com.miHoYo.', 'cn.',
];

bool looksChinese(String pkg) {
  final p = pkg.toLowerCase();
  return _cnPrefixes.any((x) => p.startsWith(x.toLowerCase()));
}

/// 分应用代理 (F-RUN-4): all apps, a deny list (these bypass the proxy) or
/// an allow list (only these use it), with icons, search, bulk choices and
/// import / export.
class PerAppPage extends ConsumerStatefulWidget {
  const PerAppPage({super.key});
  @override
  ConsumerState<PerAppPage> createState() => _PerAppPageState();
}

class _PerAppPageState extends ConsumerState<PerAppPage> {
  late AppMode _mode;
  late Set<String> _sel;
  List<InstalledApp>? _apps;
  String _q = '';
  bool _system = false;

  @override
  void initState() {
    super.initState();
    final st = ref.read(settingsProvider);
    _mode = st.appMode;
    _sel = {...st.apps};
    ref.read(appStateProvider).core.listApps().then((a) {
      if (mounted) setState(() => _apps = a..sort((x, y) => x.label.toLowerCase().compareTo(y.label.toLowerCase())));
    });
  }

  Future<void> _save() async {
    if (_mode == AppMode.allow && _sel.isEmpty) {
      snack(context, tr('白名单至少要选一个应用'));
      return;
    }
    final s = ref.read(appStateProvider);
    s.settings
      ..appMode = _mode
      ..apps = _sel.toList();
    if (s.running && await confirm(context, tr('重新连接？'), tr('分应用设置要重建 VPN 才生效，会断开几秒。'), ok: tr('重新连接'))) {
      await s.disconnect();
      await s.connect();
    }
    if (mounted) Navigator.pop(context);
  }

  List<InstalledApp> _visible() {
    final q = _q.toLowerCase();
    return [
      for (final a in _apps ?? const <InstalledApp>[])
        if ((_system || !a.system || _sel.contains(a.package)) &&
            (q.isEmpty || a.label.toLowerCase().contains(q) || a.package.contains(q)))
          a,
    ];
  }

  Future<void> _menu(String v) async {
    final shown = _visible();
    switch (v) {
      case 'all':
        setState(() => _sel.addAll(shown.map((a) => a.package)));
      case 'invert':
        setState(() {
          for (final a in shown) {
            _sel.contains(a.package) ? _sel.remove(a.package) : _sel.add(a.package);
          }
        });
      case 'none':
        setState(_sel.clear);
      case 'cn':
        final cn = [for (final a in _apps ?? const <InstalledApp>[]) if (looksChinese(a.package)) a.package];
        setState(() => _sel.addAll(cn));
        snack(context, tr('按包名选中了 {0} 个国内应用，请检查一遍', [cn.length]));
      case 'export':
        await Clipboard.setData(ClipboardData(text: (_sel.toList()..sort()).join('\n')));
        if (mounted) snack(context, tr('已复制 {0} 个包名', [_sel.length]));
      case 'import':
        final t = (await Clipboard.getData('text/plain'))?.text ?? '';
        final known = {for (final a in _apps ?? const <InstalledApp>[]) a.package};
        final got = [
          for (final l in t.split(RegExp(r'[\s,;]+')))
            if (known.contains(l.trim())) l.trim(),
        ];
        setState(() => _sel.addAll(got));
        if (mounted) snack(context, tr('从剪贴板导入了 {0} 个已安装的应用', [got.length]));
    }
  }

  @override
  Widget build(BuildContext context) {
    final core = ref.read(appStateProvider).core;
    final apps = _visible()
      ..sort((a, b) => (_sel.contains(b.package) ? 1 : 0) - (_sel.contains(a.package) ? 1 : 0));
    Widget tile(InstalledApp a) => PrismTile(
          leading: SizedBox(width: 36, height: 36, child: _AppIcon(core: core, package: a.package)),
          title: Text(a.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(a.package, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
          trailing: prism.Checkbox(
            value: _sel.contains(a.package),
            onChanged: (v) => setState(() => v! ? _sel.add(a.package) : _sel.remove(a.package)),
          ),
          onTap: () => setState(
            () => _sel.contains(a.package) ? _sel.remove(a.package) : _sel.add(a.package),
          ),
        );
    return PrismBridge(child: MimoPageScaffold(
      appBar: mimoBar(context, tr('分应用代理'),
        actions: [
          if (_mode != AppMode.all)
            PrismMenuButton(
              tooltip: tr('更多'),
              icon: const Icon(Icons.more_vert_rounded),
              items: () => [
                prism.PopupMenuItem(label: tr('选中国内应用'), onPressed: () => _menu('cn')),
                prism.PopupMenuItem(label: tr('全选（当前列表）'), onPressed: () => _menu('all')),
                prism.PopupMenuItem(label: tr('反选（当前列表）'), onPressed: () => _menu('invert')),
                prism.PopupMenuItem(label: tr('全部取消'), onPressed: () => _menu('none')),
                prism.PopupMenuItem(
                  label: tr('从剪贴板导入'),
                  section: prism.PopupMenuSection(),
                  onPressed: () => _menu('import'),
                ),
                prism.PopupMenuItem(label: tr('导出到剪贴板'), onPressed: () => _menu('export')),
              ],
            ),
          prism.TextButton(onPressed: _save, child: Text(tr('保存'))),
        ],
      ),
      body: Builder(builder: (context) => Padding(
        padding: MimoPageInsets.padding(context),
        child: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: GlassSegments<AppMode>(
            segments: [
              GlassSegment(AppMode.all, tr('全部')),
              GlassSegment(AppMode.deny, tr('黑名单')),
              GlassSegment(AppMode.allow, tr('白名单')),
            ],
            selected: _mode,
            onChanged: (v) => setState(() => _mode = v),
          ),
        ),
        if (_mode != AppMode.all) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              _mode == AppMode.deny ? tr('选中的应用不走代理（直连），其余都走代理') : tr('只有选中的应用走代理'),
              style: TextStyle(color: Mimo.of(context).muted, fontSize: 12.5),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(
                child: prism.SearchField(
                  hintText: tr('搜索应用'),
                  onChanged: (v) => setState(() => _q = v.trim()),
                ),
              ),
              const SizedBox(width: 8),
              prism.Chip(
                label: tr('系统应用'),
                selected: _system,
                onPressed: () => setState(() => _system = !_system),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(tr('已选 {0} 个', [_sel.length]), style: TextStyle(color: Mimo.of(context).muted, fontSize: 12)),
            ),
          ),
          Expanded(
            child: MimoScrollEdges(bottom: false, child: _apps == null
                ? const Center(child: prism.ActivityIndicator())
                : LayoutBuilder(builder: (context, c) {
                    final cols = (c.maxWidth / 380).floor().clamp(1, 3);
                    if (cols == 1) {
                      return ListView.builder(padding: EdgeInsets.zero, itemCount: apps.length, itemBuilder: (_, i) => tile(apps[i]));
                    }
                    return GridView.builder(
                      padding: EdgeInsets.zero,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisExtent: 72),
                      itemCount: apps.length,
                      itemBuilder: (_, i) => tile(apps[i]),
                    );
                  })),
          ),
        ] else
          Expanded(child: Empty(Icons.apps, tr('所有应用都走代理（MimoX 自身除外）'))),
      ]),
      )),
    ));
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon({required this.core, required this.package});
  final CoreController core;
  final String package;
  @override
  Widget build(BuildContext context) {
    final c = core;
    if (c is! AndroidCore) return const Icon(Icons.android_rounded);
    return FutureBuilder<Uint8List?>(
      future: c.appIcon(package),
      builder: (context, snap) => snap.data == null
          ? Icon(Icons.android_rounded, color: Mimo.of(context).muted)
          : Image.memory(snap.data!, width: 36, height: 36, gaplessPlayback: true),
    );
  }
}

/// 通知栏快捷开关: whether the tile is added, a button to ask the system to
/// add it, the steps for the phone's system when it does not (HyperOS,
/// ColorOS, OriginOS, …), and the auto-start page the tile needs there.
Future<void> showTileGuide(BuildContext context, AndroidCore core) async {
  final info = await core.tileInfo();
  if (!context.mounted) return;
  await prism.showSheet<void>(
    context: context,
    builder: (_) => _TileGuide(core: core, info: info),
  );
}

class _TileGuide extends StatefulWidget {
  const _TileGuide({required this.core, required this.info});
  final AndroidCore core;
  final ({bool added, bool nodeAdded, String brand, int sdk}) info;
  @override
  State<_TileGuide> createState() => _TileGuideState();
}

class _TileGuideState extends State<_TileGuide> {
  late bool _added = widget.info.added;
  late bool _nodeAdded = widget.info.nodeAdded;
  bool _askingMain = false;
  bool _askingNode = false;
  String? _note;

  Future<void> _ask({required bool node}) async {
    setState(() {
      if (node) {
        _askingNode = true;
      } else {
        _askingMain = true;
      }
      _note = null;
    });
    final r = node ? await widget.core.requestNodeTile() : await widget.core.requestTile();
    if (!mounted) return;
    setState(() {
      if (node) {
        _askingNode = false;
      } else {
        _askingMain = false;
      }
      switch (r) {
        case 'added' || 'already':
          if (node) {
            _nodeAdded = true;
          } else {
            _added = true;
          }
          _note = tr('已添加到快捷开关');
        case 'declined':
          _note = tr('没有添加');
        default:
          _note = tr('系统没有弹出添加提示，请按下面的步骤手动添加');
      }
    });
  }

  List<String> get _steps => switch (widget.info.brand) {
    'xiaomi' => [
      tr('从屏幕右上角下拉，打开控制中心'),
      tr('点右上角的编辑（铅笔）图标'),
      tr('在下方「更多开关」里找到 MimoX，点它或拖到上方'),
    ],
    'oppo' => [
      tr('从屏幕顶部下拉两次，展开控制中心'),
      tr('点右上角的编辑（铅笔）图标'),
      tr('在下方找到 MimoX，长按拖到上方'),
    ],
    'vivo' => [
      tr('从屏幕右上角下拉，打开控制中心'),
      tr('点右上角的编辑图标（部分版本在设置 → 控制中心 → 编辑开关）'),
      tr('找到 MimoX，点它或拖到上方'),
    ],
    'huawei' => [
      tr('从屏幕右上角下拉，打开控制中心'),
      tr('点编辑（铅笔）图标'),
      tr('找到 MimoX，拖到上方'),
    ],
    _ => [
      tr('下拉通知栏两次，展开快捷设置'),
      tr('点编辑（铅笔）图标'),
      tr('找到 MimoX，长按拖到上方'),
    ],
  };

  bool get _vendor => const {'xiaomi', 'oppo', 'vivo', 'huawei'}.contains(widget.info.brand);

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final t = Theme.of(context).textTheme;
    Widget tileCard({
      required String name,
      required String desc,
      required bool added,
      required bool asking,
      required String buttonLabel,
      required VoidCallback onAdd,
    }) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: m.panelHigh,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: m.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: t.titleSmall),
                  const SizedBox(height: 2),
                  Text(desc, style: TextStyle(color: m.muted, fontSize: 12)),
                ]),
              ),
              const SizedBox(width: 8),
              prism.Chip(
                label: added ? tr('已添加') : tr('未添加'),
                selected: added,
              ),
            ]),
            if (widget.info.sdk >= 33) ...[
              const SizedBox(height: 10),
              prism.FilledButton.icon(
                onPressed: asking ? null : onAdd,
                icon: asking
                    ? const SizedBox(width: 16, height: 16, child: prism.ActivityIndicator(size: 16))
                    : const Icon(Icons.add_rounded),
                label: Text(buttonLabel),
              ),
            ],
          ],
        ),
      );
    }

    return PrismBridge(child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr('通知栏快捷开关'), style: t.titleLarge),
            const SizedBox(height: 6),
            Text(tr('下拉控制中心就能开关 VPN 或弹窗切换节点，不用打开 MimoX'), style: TextStyle(color: m.muted)),
            const SizedBox(height: 14),
            tileCard(
              name: 'MimoX',
              desc: tr('连接 / 断开开关，已连接时副标题显示当前节点'),
              added: _added,
              asking: _askingMain,
              buttonLabel: tr('添加开关磁贴'),
              onAdd: () => _ask(node: false),
            ),
            const SizedBox(height: 10),
            tileCard(
              name: tr('切换节点'),
              desc: tr('在控制中心直接弹出原生列表选节点，无需跳回 App'),
              added: _nodeAdded,
              asking: _askingNode,
              buttonLabel: tr('添加切节点磁贴'),
              onAdd: () => _ask(node: true),
            ),
            if (_note != null) ...[
              const SizedBox(height: 8),
              Text(_note!, style: TextStyle(color: m.muted, fontSize: 13)),
            ],
            const SizedBox(height: 16),
            Text(tr('手动添加'), style: t.titleSmall),
            const SizedBox(height: 4),
            Text(tr('可在编辑页同时添加「MimoX」和「切换节点」两个磁贴。'), style: TextStyle(color: m.muted, fontSize: 13)),
            const SizedBox(height: 8),
            for (final (i, step) in _steps.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 22, child: Text('${i + 1}.', style: TextStyle(color: m.muted))),
                  Expanded(child: Text(step)),
                ]),
              ),
            const SizedBox(height: 12),
            Text(tr('点了没反应？'), style: t.titleSmall),
            const SizedBox(height: 6),
            Text(
              _vendor
                  ? tr('这类系统默认不让后台应用被唤醒，快捷开关点了会没反应。请在「自启动」里允许 MimoX，并把电池策略设为「无限制」。')
                  : tr('请在应用设置里把 MimoX 的电池使用设为「无限制」。'),
              style: TextStyle(color: m.muted, fontSize: 13),
            ),
            const SizedBox(height: 4),
            Text(
              tr('系统不允许后台连接时，点开关会打开 MimoX 并自动连接。'),
              style: TextStyle(color: m.muted, fontSize: 13),
            ),
            const SizedBox(height: 10),
            prism.OutlinedButton.icon(
              onPressed: widget.core.openAutostart,
              icon: const Icon(Icons.open_in_new_rounded),
              label: Text(_vendor ? tr('打开自启动设置') : tr('打开应用设置')),
            ),
          ],
        ),
      ),
    ));
  }
}
