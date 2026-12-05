import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../l10n/l10n.dart';
import 'prism_bridge.dart';

String fmtRate(int bps) => '${fmtBytes(bps)}/s';

/// Null means "the subscription did not say" (F-PRO-1): never shown as 0.
String fmtBytes(int? b) {
  if (b == null) return tr('未提供');
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 || i == 0 ? 0 : 1)} ${units[i]}';
}

String fmtTime(int? ms) {
  if (ms == null) return tr('从未');
  final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  final now = DateTime.now();
  final diff = now.difference(d);
  if (diff.inMinutes < 1) return tr('刚刚');
  if (diff.inHours < 1) return tr('{0} 分钟前', [diff.inMinutes]);
  if (diff.inDays < 1) return tr('{0} 小时前', [diff.inHours]);
  return '${d.year}-${_pad2(d.month)}-${_pad2(d.day)} ${_pad2(d.hour)}:${_pad2(d.minute)}';
}

String _pad2(int v) => v.toString().padLeft(2, '0');

void snack(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
    );
}

Future<void> copyText(BuildContext context, String text, {String? what}) async {
  what ??= tr('文本');
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) snack(context, tr('已复制{0}', [what]));
}

Future<bool> confirm(
  BuildContext context,
  String title,
  String body, {
  String? ok,
  bool danger = false,
}) async {
  ok ??= tr('确定');
  final r = await prism.showFloatingDialog<bool>(
    context: context,
    child: Builder(
      builder: (c) => prism.AlertDialog(
        title: title,
        destructive: danger,
        actions: [
          prism.TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(tr('取消')),
          ),
          prism.FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(ok!),
          ),
        ],
        child: Text(body),
      ),
    ),
  );
  return r ?? false;
}

Future<String?> promptText(
  BuildContext context,
  String title, {
  String? initial,
  String? hint,
  String? ok,
  bool obscure = false,
}) async {
  ok ??= tr('保存');
  final ctl = TextEditingController(text: initial);
  try {
    return await prism.showFloatingDialog<String>(
      context: context,
      child: Builder(
        builder: (c) => prism.AlertDialog(
          title: title,
          hasFields: true,
          actions: [
            prism.TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(tr('取消')),
            ),
            prism.FilledButton(
              onPressed: () => Navigator.pop(c, ctl.text),
              child: Text(ok!),
            ),
          ],
          child: prism.TextField(
            controller: ctl,
            autofocus: true,
            obscureText: obscure,
            decoration: prism.InputDecoration(hintText: hint),
          ),
        ),
      ),
    );
  } finally {
    ctl.dispose();
  }
}

Future<T?> push<T>(BuildContext context, Widget page) =>
    Navigator.push<T>(context, MaterialPageRoute(builder: (_) => page));

/// Delay label + colour (F-PRX-2): -1 = timeout, null = not tested.
class DelayText extends StatelessWidget {
  const DelayText(this.ms, {super.key, this.testing = false});
  final int? ms;
  final bool testing;

  @override
  Widget build(BuildContext context) {
    if (testing) {
      return const SizedBox.square(
        dimension: 12,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final v = ms;
    if (v == null) return const SizedBox.shrink();
    final color = v < 0
        ? Theme.of(context).colorScheme.error
        : v < 300
        ? Colors.green.shade600
        : v < 800
        ? Colors.orange.shade700
        : Colors.red.shade400;
    return Text(
      v < 0 ? tr('超时') : '$v ms',
      style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
    );
  }
}

/// Small rounded label (group type, "已移除", "动态" ...).
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = color ?? cs.secondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, color: c, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => PrismBridge(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: prism.AppTextStyle.headline.of(context).copyWith(
                color: context.colorScheme.primary,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    ),
  );
}

/// Centered placeholder for empty states.
class Empty extends StatelessWidget {
  const Empty(this.icon, this.text, {super.key, this.action});
  final IconData icon;
  final String text;
  final Widget? action;
  @override
  Widget build(BuildContext context) => PrismBridge(
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: context.colorScheme.outline),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: prism.AppTextStyle.body.of(context).copyWith(
                color: context.colorScheme.outline,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    ),
  );
}

String groupTypeLabel(String t) => switch (t) {
  'Selector' || 'select' => tr('手选'),
  'URLTest' || 'url-test' => tr('自动'),
  'Fallback' || 'fallback' => tr('故障转移'),
  'LoadBalance' || 'load-balance' => tr('负载均衡'),
  'Relay' || 'relay' => tr('链式'),
  _ => t,
};
