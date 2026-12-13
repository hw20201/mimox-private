import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../app/ip_test.dart';
import '../../l10n/l10n.dart';
import '../capsule/popup.dart' as capsule;
import '../glass_style.dart';
import '../prism_bridge.dart';

/// Only the popup subscribes to the request, never the resting tile.
class IpTestButton extends StatelessWidget {
  const IpTestButton({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = prismSchemeOf(context);
    final radius = BorderRadius.circular(16);
    return PrismBridge(
      child: capsule.PopupAnchor(
        targetBuilder: (open) => prism.TextButton(
          onPressed: open,
          style: prism.ButtonStyle.from(
            shape: prism.AppShape.of(radius),
            pressLook: prism.PressLook.none,
            foregroundColor: scheme.onSurface,
            backgroundColor: Colors.transparent,
            backgroundBuilder: (context, states, child) => prism.LiquidGlass(
              style: glassControl(scheme),
              pressed: states.contains(WidgetState.pressed),
              borderRadius: radius,
              child: child,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            minimumSize: const Size(0, 48),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.language_rounded, size: 17),
                const SizedBox(width: 5),
                Text(
                  tr('IP 测试'),
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
        popupBuilder: (_) => const PrismBridge(child: _IpPanel()),
      ),
    );
  }
}

class _IpPanel extends ConsumerWidget {
  const _IpPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(ipTestProvider);
    final scheme = prismSchemeOf(context);
    final small = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
    final sample = state.asData?.value;
    final error = state.error;
    final result = sample?.result;
    final loading = state.isLoading;
    final failed = !loading && state.hasError;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    Widget detail(String name, String value) => Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: small),
          const SizedBox(height: 2),
          Text(value),
        ],
      ),
    );
    return capsule.PopupPanelSurface(
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyMedium!
            .copyWith(color: scheme.onSurface),
        child: LayoutBuilder(
          builder: (context, bounds) => SizedBox(
            width: math.min(340.0, bounds.maxWidth),
            height: math.min(
              bounds.maxHeight,
              365 + 145 * (textScale - 1).clamp(0.0, 1.0),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 8, 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          tr('IP 测试'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      prism.IconButton(
                        tooltip: tr('关闭'),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (loading) ...[
                          const SizedBox(height: 48),
                          const Center(
                            child: prism.ActivityIndicator(size: 24),
                          ),
                          const SizedBox(height: 14),
                          Text(tr('正在检测公网 IP…'), textAlign: TextAlign.center),
                          const SizedBox(height: 48),
                        ] else if (failed) ...[
                          const SizedBox(height: 32),
                          const Icon(Icons.cloud_off_rounded, size: 32),
                          const SizedBox(height: 12),
                          Text(
                            error is IpTestBusy
                                ? tr('连接状态尚未稳定，请稍后重试')
                                : error is TimeoutException
                                ? tr('IP 测试超时，请重试')
                                : tr('无法获取公网 IP，请检查网络后重试'),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 28),
                        ] else if (sample != null && result != null) ...[
                          Text(tr('本次请求的公网 IP'), style: small),
                          const SizedBox(height: 4),
                          Text(
                            result.ip,
                            style: TextStyle(
                              fontSize: result.ip.contains(':') ? 18 : 24,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          if (result.region case final region?)
                            detail(tr('IP 归属地'), region),
                          if (result.isp case final isp?)
                            detail(tr('运营商'), isp),
                          const SizedBox(height: 16),
                          Text(
                            '${sample.viaCore ? tr('经本地代理') : tr('当前网络')} · ${TimeOfDay.fromDateTime(sample.measuredAt).format(context)}',
                            style: small,
                          ),
                        ],
                        const SizedBox(height: 4),
                        Text(tr('来源：ipwho.is · 仅代表本次请求'), style: small),
                        const SizedBox(height: 14),
                        if (!loading)
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            alignment: WrapAlignment.end,
                            children: [
                              if (result != null && !failed)
                                _CopyIp(
                                  key: ValueKey(result.ip),
                                  ip: result.ip,
                                ),
                              prism.TextButton.icon(
                                onPressed: () => ref.invalidate(ipTestProvider),
                                icon: const Icon(
                                  Icons.refresh_rounded,
                                  size: 18,
                                ),
                                label: Text(failed ? tr('重试') : tr('刷新')),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CopyIp extends StatefulWidget {
  const _CopyIp({super.key, required this.ip});
  final String ip;
  @override
  State<_CopyIp> createState() => _CopyIpState();
}

class _CopyIpState extends State<_CopyIp> {
  bool? _copied;

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.ip));
      if (mounted) setState(() => _copied = true);
    } catch (_) {
      if (mounted) setState(() => _copied = false);
    }
  }

  @override
  Widget build(BuildContext context) => prism.TextButton.icon(
    onPressed: _copy,
    icon: Icon(
      _copied == true ? Icons.check_rounded : Icons.copy_rounded,
      size: 16,
    ),
    label: Text(switch (_copied) {
      null => tr('复制 IP'),
      true => tr('已复制 IP'),
      false => tr('复制失败'),
    }),
  );
}
