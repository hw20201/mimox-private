import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../core_bridge/tun_service.dart';
import '../data/db.dart';
import '../l10n/l10n.dart';
import 'capsule/popup.dart' as capsule;
import 'card_panel.dart';
import 'common.dart';
import 'prism_tiles.dart';
import 'program_picker.dart';
import 'segments.dart';
import 'theme.dart';
import 'tun_page.dart';

/// Desktop 接管方式, next to the connect button like the rule mode: which
/// traffic MimoX takes over. Two separate choices:
///
/// - 系统代理 (on / off): programs that follow the Windows proxy setting
///   (browsers…) send to MimoX's local port. Works with anything.
/// - 进程代理 or TUN (one at a time, or neither): both capture packets in
///   the network stack, so only one can run. 进程代理 takes over just the
///   programs in the program rules (games that ignore the proxy setting
///   too), through the WinDivert driver; TUN takes over every program
///   through a virtual network card, the program rules choosing their route.
class TakeoverModes extends StatelessWidget {
  const TakeoverModes({
    super.key,
    required this.s,
    this.showSummary = true,
    this.dense = false,
  });
  final AppState s;
  final bool showSummary;

  /// The compact Earth panel (short windows): one thin row, 系统代理 as an
  /// icon, short labels, 选择程序 as an icon at the end; no summary line.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final st = s.settings;
    final svc = s.tunStatus;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final track = dark ? Colors.white.withValues(alpha: 0.06) : m.panelHigh;
    final edge = dark ? Colors.white.withValues(alpha: 0.10) : m.border;
    final capture = takeoverCapture(s);

    final primary = Theme.of(context).colorScheme.primary;
    // Chosen and running: filled; chosen, not running yet: outlined.
    Color ink(bool on, bool active) =>
        on ? (active ? Colors.white : primary) : m.muted;
    Widget label(
      String text,
      IconData icon,
      bool on,
      bool active,
      bool icons,
    ) => Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icons) ...[
          Icon(icon, size: 15, color: ink(on, active)),
          const SizedBox(width: 5),
        ],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.fade,
            softWrap: false,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: ink(on, active),
            ),
          ),
        ),
        // Lit while it is really in effect (connected).
        if (active) ...[
          const SizedBox(width: 5),
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: on ? Colors.white : m.good,
              shape: BoxShape.circle,
            ),
          ),
        ],
      ],
    );

    if (dense) return _dense(context, m, track, edge, capture);
    final row = LayoutBuilder(
      builder: (context, c) {
        final icons = c.maxWidth >= 330;
        // 系统代理: its own switch, apart from the either-or pair.
        final sys = Tooltip(
          message: tr('浏览器等遵循 Windows 代理设置的程序走 MimoX'),
          waitDuration: const Duration(milliseconds: 600),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: s.busy ? null : () => toggleTakeover(context, s, 'sys'),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              height: 40,
              decoration: _sysBox(
                context,
                st.systemProxy,
                s.systemProxyActive,
                14,
              ),
              child: label(
                tr('系统代理'),
                Icons.settings_ethernet_rounded,
                st.systemProxy,
                s.systemProxyActive,
                icons,
              ),
            ),
          ),
        );
        // 进程代理 | TUN: one highlight that slides between them — only one
        // can be on. Tapping the lit one turns it off.
        final pair = SlidingSegments<String>(
          outlined: !captureLive(s),
          segments: [
            Segment(
              'proc',
              tr('进程代理'),
              icon: Icons.apps_rounded,
              live: svc.proxify || (svc.running && svc.only),
              tooltip: tr('只有你选的程序走 MimoX（游戏等不认系统代理的也行），其余程序直连'),
            ),
            Segment(
              'tun',
              'TUN',
              icon: Icons.shield_outlined,
              live: svc.running && !svc.only,
              tooltip: tr('所有程序都经过 MimoX（虚拟网卡）'),
            ),
          ],
          selected: capture == 'off' ? null : capture,
          onChanged: s.busy ? null : (id) => toggleTakeover(context, s, id),
        );
        return Row(
          children: [
            Expanded(flex: 9, child: sys),
            const SizedBox(width: 8),
            Expanded(flex: 16, child: pair),
          ],
        );
      },
    );
    if (!showSummary) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: Text(
                takeoverSummary(s),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: m.muted, fontSize: 11.5),
              ),
            ),
            Builder(
              builder: (context) => prism.TextButton.icon(
                style: const prism.ButtonStyle(
                  visualDensity: prism.VisualDensity.compact,
                  padding: EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () => showProgramRules(context, s),
                icon: const Icon(Icons.apps_rounded, size: 16),
                label: Text(tr('选择程序')),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Whether the chosen capture (进程代理 / TUN) is running right now.
bool captureLive(AppState s) {
  final svc = s.tunStatus;
  return switch (takeoverCapture(s)) {
    'proc' => svc.proxify || (svc.running && svc.only),
    'tun' => svc.running && !svc.only,
    _ => false,
  };
}

/// 系统代理's button: filled while it is in effect, outlined while chosen but
/// not in effect (disconnected), plain when off.
BoxDecoration _sysBox(BuildContext context, bool on, bool active, double r) {
  final m = Mimo.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final primary = Theme.of(context).colorScheme.primary;
  if (on && active) {
    return BoxDecoration(
      gradient: m.accent,
      borderRadius: BorderRadius.circular(r),
      border: Border.all(color: Colors.transparent, width: 1.5),
    );
  }
  return BoxDecoration(
    color: on
        ? primary.withValues(alpha: 0.10)
        : (dark ? Colors.white.withValues(alpha: 0.06) : m.panelHigh),
    borderRadius: BorderRadius.circular(r),
    border: Border.all(
      color: on
          ? primary
          : (dark ? Colors.white.withValues(alpha: 0.10) : m.border),
      width: on ? 1.5 : 1,
    ),
  );
}

extension on TakeoverModes {
  Widget _dense(
    BuildContext context,
    Mimo m,
    Color track,
    Color edge,
    String capture,
  ) {
    final st = s.settings;
    final on = st.systemProxy;
    final active = s.systemProxyActive;
    final primary = Theme.of(context).colorScheme.primary;
    final ink = on ? (active ? Colors.white : primary) : m.muted;
    // Three equal buttons: 系统代理 | 进程 | TUN, then 选择程序.
    return Row(
      children: [
        Expanded(
          child: Tooltip(
            message: tr('浏览器等遵循 Windows 代理设置的程序走 MimoX'),
            waitDuration: const Duration(milliseconds: 600),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: s.busy ? null : () => toggleTakeover(context, s, 'sys'),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                height: 36,
                alignment: Alignment.center,
                decoration: _sysBox(context, on, active, 12),
                child: Text(
                  tr('系统代理'),
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: ink,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          flex: 2,
          child: SlidingSegments<String>(
            outlined: !captureLive(s),
            height: 36,
            radius: 12,
            fontSize: 12.5,
            segments: [
              Segment('proc', tr('进程'), tooltip: tr('进程代理')),
              const Segment('tun', 'TUN'),
            ],
            selected: capture == 'off' ? null : capture,
            onChanged: s.busy ? null : (id) => toggleTakeover(context, s, id),
          ),
        ),
        const SizedBox(width: 6),
        Builder(
          builder: (context) => Tooltip(
            message: tr('选择程序'),
            child: prism.PressRegion(
              onTap: () => showProgramRules(context, s),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: edge),
              ),
              fill: track,
              overlay: prism.PressRegion.pressOverlay,
              child: SizedBox(
                width: 44,
                height: 36,
                child: Icon(Icons.apps_rounded, size: 18, color: m.muted),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 'off', 'proc' or 'tun'.
String takeoverCapture(AppState s) => s.settings.desktopTun
    ? 'tun'
    : s.settings.desktopProxify
    ? 'proc'
    : 'off';

/// One line saying what is taken over now.
String takeoverSummary(AppState s) {
  final st = s.settings;
  final parts = <String>[
    if (st.systemProxy) tr('浏览器等走系统代理'),
    switch (takeoverCapture(s)) {
      'tun' => tr('TUN 接管所有程序'),
      'proc' => tr('进程代理只接管选中的程序'),
      _ => '',
    },
  ]..removeWhere((p) => p.isEmpty);
  if (parts.isEmpty) return tr('都没选：只开放本地端口 127.0.0.1:{0}', [st.mixedPort]);
  return parts.join(' · ');
}

/// Turns one 接管方式 choice, asking for what it needs first (the service,
/// the WinDivert driver, at least one program). 进程代理 and TUN replace
/// each other.
Future<void> toggleTakeover(BuildContext context, AppState s, String id) async {
  final st = s.settings;
  final now = takeoverCapture(s);
  switch (id) {
    case 'sys':
      await s.setSystemProxy(!st.systemProxy);
    // When connected and the chosen capture is NOT actually live (outlined),
    // tapping it retries starting it (and prompts for service/driver if needed)
    // instead of turning the option off.
    case 'tun' || 'proc' when now == id && (!s.running || captureLive(s)):
      await s.setDesktopCapture('off');
    case 'tun':
      if (!await ensureService(context, s)) return;
      await s.setDesktopCapture('tun');
    case 'proc':
      if (!await ensureService(context, s)) return;
      // The process proxy runs on Windows Packet Filter.
      if (!context.mounted || !await ensureNdis(context, s)) return;
      if ((await s.processRules.all()).isEmpty) {
        if (!context.mounted || await addProgramsFlow(context, s) == 0) return;
      }
      await s.setDesktopCapture('proc');
  }
  if (s.lastError != null && context.mounted) snack(context, s.lastError!);
}

/// The TUN service (mimox-svc) is installed, or the user installs it now.
Future<bool> ensureService(BuildContext context, AppState s) async {
  await s.refreshTunStatus();
  if (s.tunStatus.installed && !s.tunStatus.outdated) return true;
  if (!context.mounted) return false;
  final update = s.tunStatus.installed;
  final go = await confirm(
    context,
    update ? tr('需要更新 MimoX 服务') : tr('需要安装 MimoX 服务'),
    update
        ? tr('已安装的服务是旧版本，不支持新的进程代理。更新时 Windows 会弹出一次管理员授权。')
        : tr(
            'TUN 和进程代理由一个受限的 Windows 服务运行，它只接受你这个账户的几条固定命令。安装时 Windows 会弹出一次管理员授权。',
          ),
    ok: update ? tr('更新服务') : tr('安装服务'),
  );
  if (!go) return false;
  final err = await s.tunService.install();
  await s.refreshTunStatus();
  if (context.mounted) {
    snack(context, err ?? (update ? tr('服务已更新') : tr('服务已安装')));
  }
  return s.tunStatus.installed && !s.tunStatus.outdated;
}

/// Windows Packet Filter (the process proxy's driver) is installed, or
/// MimoX downloads the vendor's official installer and runs it now.
Future<bool> ensureNdis(BuildContext context, AppState s) async {
  if (await TunService.ndisInstalled()) return true;
  if (!context.mounted) return false;
  final ok = await prism.showFloatingDialog<bool>(
    context: context,
    dismissible: false,
    child: _NdisDialog(s: s),
  );
  await s.refreshTunStatus();
  return ok == true && await TunService.ndisInstalled();
}

class _NdisDialog extends StatefulWidget {
  const _NdisDialog({required this.s});
  final AppState s;
  @override
  State<_NdisDialog> createState() => _NdisDialogState();
}

class _NdisDialogState extends State<_NdisDialog> {
  bool _busy = false;
  double? _progress;
  String? _error;

  Future<void> _install() async {
    setState(() {
      _busy = true;
      _error = null;
      _progress = null;
    });
    final err = await widget.s.tunService.downloadAndInstallNdis(
      proxyPort: widget.s.running ? widget.s.settings.mixedPort : null,
      onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );
    if (!mounted) return;
    if (err == null) {
      snack(context, tr('Windows Packet Filter 已安装'));
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final t = Theme.of(context);
    return prism.AlertDialog(
      title: tr('进程代理需要 Windows Packet Filter 驱动'),
      actions: [
        prism.TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: Text(tr('取消')),
        ),
        prism.FilledButton(
          onPressed: _busy ? null : _install,
          child: Text(_error == null ? tr('下载并安装') : tr('重试')),
        ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(
                '进程代理用 Windows Packet Filter 驱动（ProxiFyre 也用它）接管选中的程序，不建虚拟网卡，其他程序照常直连。',
              ),
            ),
            const SizedBox(height: 10),
            Text(
              tr(
                '点「下载并安装」：MimoX 从官方 GitHub 发布页下载安装包（不到 1 MB），校验数字签名后打开安装程序；按安装程序的提示完成即可，Windows 会弹出一次管理员授权。驱动的授权不允许 MimoX 直接打包，所以需要这一步。',
              ),
              style: TextStyle(color: m.muted, fontSize: 12.5),
            ),
            if (_busy) ...[
              const SizedBox(height: 16),
              prism.LinearProgressIndicator(
                value: _progress == null || _progress! >= 1 ? null : _progress,
              ),
              const SizedBox(height: 6),
              Text(
                _progress == null
                    ? tr('正在查找最新版本…')
                    : _progress! >= 1
                    ? tr('请在安装程序里完成安装…')
                    : tr('正在下载… {0}%', [(_progress! * 100).round()]),
                style: TextStyle(color: m.muted, fontSize: 12),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: t.colorScheme.error, fontSize: 12.5),
              ),
              const SizedBox(height: 4),
              Text(
                tr('也可以自己下载安装：'),
                style: TextStyle(color: m.muted, fontSize: 12),
              ),
              prism.TextButton(
                style: const prism.ButtonStyle(
                  padding: EdgeInsets.zero,
                  visualDensity: prism.VisualDensity.compact,
                ),
                onPressed: () => Process.run('explorer', [TunService.ndisUrl]),
                child: Text(
                  TunService.ndisUrl,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- program rules

/// 选择程序 from the home page: a floating panel with the chosen programs,
/// what each one does, and a button to add more. The full page (service,
/// custom rules) is one tap further.
Future<void> showProgramRules(BuildContext context, AppState s) =>
    showCardPanel<void>(
      context,
      width: 560,
      builder: (_) =>
          SizedBox(height: 640, child: ProgramRulesPanel(s: s, dialog: true)),
    );

/// What the program rules do in the current mode.
String programRulesHint(AppState s) => switch (takeoverCapture(s)) {
  'proc' => tr('进程代理：只有这些程序走 MimoX，其余程序直连。'),
  'tun' => tr('TUN 接管所有程序；这里的程序按指定的方式走，其余按配置规则。'),
  _ => tr('选「进程代理」或「TUN」后生效：进程代理只让这些程序走 MimoX，TUN 里它们按指定的方式走。'),
};

/// The chosen programs with their routes; used by the floating panel and
/// by the 进程代理与 TUN page.
class ProgramRulesPanel extends StatefulWidget {
  const ProgramRulesPanel({super.key, required this.s, this.dialog = false});
  final AppState s;

  /// In the floating panel: a header with the hint and a footer with the
  /// buttons; on the page those are part of the page.
  final bool dialog;
  @override
  State<ProgramRulesPanel> createState() => _ProgramRulesPanelState();
}

class _ProgramRulesPanelState extends State<ProgramRulesPanel> {
  List<ProxifierRule>? _rules;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await widget.s.processRules.all();
    if (mounted) setState(() => _rules = r);
  }

  Future<void> _changed() async {
    await widget.s.processRulesChanged();
    await _load();
  }

  Future<void> _add(BuildContext from) async {
    final n = await addProgramsFlow(from, widget.s);
    if (n > 0) {
      await _load();
      if (mounted) snack(context, tr('已添加 {0} 条程序规则', [n]));
    }
  }

  Future<void> _custom([ProxifierRule? r]) async {
    final changed = await push<bool>(context, ProgramRuleEditor(rule: r));
    if (changed == true) await _changed();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final m = Mimo.of(context);
    final rules = _rules;
    final list = rules == null
        ? const Center(child: prism.ActivityIndicator())
        : rules.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.apps_rounded, size: 40, color: m.muted),
                  const SizedBox(height: 10),
                  Text(
                    tr('还没有选择程序'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    tr('点「添加程序」，从已安装的应用、游戏或正在运行的程序里选'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: m.muted, fontSize: 12.5),
                  ),
                ],
              ),
            ),
          )
        : ListView(
            shrinkWrap: !widget.dialog,
            physics: widget.dialog
                ? null
                : const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            children: [
              for (final r in rules)
                _RuleTile(
                  s: s,
                  r: r,
                  onChanged: _changed,
                  onEdit: () => _custom(r),
                ),
            ],
          );
    final addButton = Builder(
      builder: (from) => prism.FilledButton.icon(
        onPressed: () => _add(from),
        icon: const Icon(Icons.add_rounded, size: 18),
        label: Text(tr('添加程序')),
      ),
    );
    final customButton = prism.TextButton.icon(
      onPressed: () => _custom(),
      icon: const Icon(Icons.edit_note_rounded, size: 18),
      label: Text(tr('按名称或路径')),
    );
    if (!widget.dialog) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (rules == null || rules.isEmpty)
            SizedBox(height: 180, child: list)
          else
            list,
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: Row(children: [customButton, const Spacer(), addButton]),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 18, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  tr('选择程序'),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              prism.IconButton(
                tooltip: tr('关闭'),
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 10),
          child: Text(
            programRulesHint(s),
            style: TextStyle(color: m.muted, fontSize: 12.5),
          ),
        ),
        prism.Divider(height: 1, thickness: 1),
        Expanded(child: list),
        prism.Divider(height: 1, thickness: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 16, 12),
          child: Row(
            children: [
              prism.TextButton(
                onPressed: () {
                  Navigator.pop(context);
                  push(context, const TunPage());
                },
                child: Text(tr('更多设置')),
              ),
              const Spacer(),
              customButton,
              const SizedBox(width: 8),
              addButton,
            ],
          ),
        ),
      ],
    );
  }
}

String ruleTitle(ProxifierRule r) {
  if (r.name.isNotEmpty && r.name != r.pattern) return r.name;
  final p = isFolderPattern(r.matchKind, r.pattern)
      ? r.pattern.substring(0, r.pattern.length - 2)
      : r.pattern;
  return p.split(RegExp(r'[\\/]')).where((x) => x.isNotEmpty).lastOrNull ?? p;
}

String ruleActionLabel(ProxifierRule r) => switch (r.action) {
  'force_group' => tr('策略组「{0}」', [r.targetGroup ?? '?']),
  'direct' => tr('直连'),
  'reject' => tr('拒绝'),
  _ => tr('按配置规则'),
};

/// One program: what it is, and a menu chip with its route.
class _RuleTile extends StatelessWidget {
  const _RuleTile({
    required this.s,
    required this.r,
    required this.onChanged,
    required this.onEdit,
  });
  final AppState s;
  final ProxifierRule r;
  final Future<void> Function() onChanged;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    final t = Theme.of(context);
    final folder = isFolderPattern(r.matchKind, r.pattern);
    final problem = s.tunProblems[r.id];
    final groups = [for (final g in s.groups) g.name];
    Future<void> select(String v) async {
      switch (v) {
        case 'edit':
          onEdit();
          return;
        case 'toggle':
          await s.processRules.update(r.id, enabled: !r.enabled);
        case 'children':
          await s.processRules.update(r.id, children: !r.children);
        case 'delete':
          await s.processRules.delete(r.id);
        case 'follow_rules' || 'direct' || 'reject':
          await s.processRules.update(r.id, action: v);
        default:
          await s.processRules.update(
            r.id,
            action: 'force_group',
            targetProfileId: s.active?.id,
            targetGroup: v.substring(2),
          );
      }
      await onChanged();
    }

    return Opacity(
      opacity: r.enabled ? 1 : 0.5,
      child: PrismTile(
        leading: Icon(
          folder ? Icons.folder_rounded : Icons.terminal_rounded,
          color: problem != null ? t.colorScheme.error : m.muted,
        ),
        title: Text(ruleTitle(r), maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          problem ??
              [
                folder ? tr('文件夹内所有程序 · {0}', [r.pattern]) : r.pattern,
                if (r.children) tr('含子进程'),
              ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            color: problem != null ? t.colorScheme.error : m.muted,
          ),
        ),
        onTap: onEdit,
        trailing: capsule.PopupAnchor(
          targetBuilder: (open) => prism.PressRegion(
            onTap: open,
            shape: prism.AppShape.all(10),
            overlay: prism.PressRegion.pressOverlay,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 170),
              padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
              decoration: BoxDecoration(
                color: t.colorScheme.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      ruleActionLabel(r),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: t.colorScheme.primary,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 16,
                    color: t.colorScheme.primary,
                  ),
                ],
              ),
            ),
          ),
          popupBuilder: (_) => capsule.PopupMenu(
            items: [
              prism.PopupMenuItem(
                label: tr('按配置规则'),
                onPressed: () => select('follow_rules'),
              ),
              for (final g in groups)
                prism.PopupMenuItem(
                  label: tr('策略组「{0}」', [g]),
                  onPressed: () => select('g:$g'),
                ),
              prism.PopupMenuItem(
                label: tr('直连'),
                onPressed: () => select('direct'),
              ),
              prism.PopupMenuItem(
                label: tr('拒绝'),
                onPressed: () => select('reject'),
              ),
              prism.PopupMenuItem(
                label: tr('包含子进程'),
                subtitle: tr('它启动的程序也按这条规则走（启动器拉起游戏时有用）'),
                checked: r.children,
                section: const prism.PopupMenuSection(),
                onPressed: () => select('children'),
              ),
              prism.PopupMenuItem(
                label: tr('编辑'),
                onPressed: () => select('edit'),
              ),
              prism.PopupMenuItem(
                label: r.enabled ? tr('停用') : tr('启用'),
                onPressed: () => select('toggle'),
              ),
              prism.PopupMenuItem(
                label: tr('删除'),
                danger: true,
                onPressed: () => select('delete'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
