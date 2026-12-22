import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:yaml/yaml.dart';

import '../app/providers.dart';
import '../domain/generator.dart' show DnsPreset, defaultDns, dnsPresetConfig;
import '../domain/rule_template.dart' show libraryRuleSource, mapDns;
import '../domain/yaml_writer.dart';
import 'common.dart';
import 'option_sheet.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_tiles.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';

/// F-SET-2 (P1) DNS editing and F-SET-3 sniffer / TUN stack / MTU.
class DnsTunPage extends ConsumerStatefulWidget {
  const DnsTunPage({super.key});
  @override
  ConsumerState<DnsTunPage> createState() => _DnsTunPageState();
}

class _DnsTunPageState extends ConsumerState<DnsTunPage> {
  late final _dns = TextEditingController(
    text:
        ref.read(settingsProvider).dnsYaml ??
        toYaml(_defaultDns(ref.read(settingsProvider).ipv6)),
  )..addListener(_onDnsEdited);
  String? _dnsError;

  Map<String, Object?> _defaultDns(bool ipv6) {
    final p = ref.read(appStateProvider).active;
    final source = p?.kind == 'library'
        ? libraryRuleSource(p?.ruleSource, solo: p?.soloNode != null)
        : p?.ruleSource;
    return p?.kind == 'subscription' || source == 'template:map'
        ? mapDns(ipv6: ipv6)
        : defaultDns(ipv6: ipv6);
  }

  void _onDnsEdited() {
    if (mounted) setState(() {});
  }

  DnsPreset? _matchedPreset(bool ipv6) {
    final text = _dns.text.trim();
    for (final p in DnsPreset.values) {
      if (text == toYaml(dnsPresetConfig(p, ipv6: ipv6)).trim()) return p;
    }
    return null;
  }

  void _applyPreset(DnsPreset preset, bool ipv6) {
    setState(() {
      _dnsError = null;
      _dns.text = toYaml(dnsPresetConfig(preset, ipv6: ipv6));
    });
  }

  @override
  void dispose() {
    _dns.removeListener(_onDnsEdited);
    _dns.dispose();
    super.dispose();
  }

  Future<void> _reapply() async {
    final s = ref.read(appStateProvider);
    if (s.running) await s.reapply();
    if (mounted && s.lastError != null) snack(context, s.lastError!);
  }

  Future<void> _saveDns() async {
    final st = ref.read(settingsProvider);
    final text = _dns.text;
    try {
      final m = loadYaml(text);
      if (m is! Map) throw FormatException(tr('DNS 设置必须是键值对'));
      if (m['enable'] == false) {
        throw FormatException(tr('enable: false 会让 Android 无法解析域名'));
      }
    } on Exception catch (e) {
      setState(
        () => _dnsError = e is YamlException
            ? e.message
            : '$e'.replaceFirst('FormatException: ', ''),
      );
      return;
    }
    setState(() => _dnsError = null);
    st.dnsYaml = text == toYaml(_defaultDns(st.ipv6)) ? null : text;
    await _reapply();
    if (mounted) snack(context, tr('已保存'));
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(settingsProvider);
    return MimoPageScaffold(
      appBar: mimoBar(context, tr('DNS 与 TUN')),
      body: AdaptiveListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SectionTitle('DNS'),
          PrismSwitchTile(
            title: Text(tr('总是使用下面的 DNS')),
            subtitle: Text(
              st.dnsForce
                  ? tr('替换本地配置的 DNS；订阅始终使用应用 DNS')
                  : tr('订阅使用应用 DNS；本地配置自带 DNS 时保留原设置'),
            ),
            value: st.dnsForce,
            onChanged: (v) async {
              st.dnsForce = v;
              await _reapply();
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('快速预设（点选后点「保存 DNS」生效）'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final entry in [
                      (DnsPreset.system, tr('跟随系统 / 路由器')),
                      (DnsPreset.cnDoh, tr('国内防劫持 DoH')),
                      (DnsPreset.overseasDoh, tr('海外 DoH')),
                    ])
                      prism.Chip(
                        label: entry.$2,
                        selected: _matchedPreset(st.ipv6) == entry.$1,
                        onPressed: () => _applyPreset(entry.$1, st.ipv6),
                      ),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    tr('dns（YAML）'),
                    style: prism.AppTextStyle.footnote.of(context),
                  ),
                ),
                prism.TextField(
                  controller: _dns,
                  maxLines: null,
                  minLines: 10,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12.5,
                  ),
                  decoration: prism.InputDecoration(
                    errorText: _dnsError,
                    errorMaxLines: 3,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                prism.TextButton(
                  onPressed: () =>
                      setState(() => _dns.text = toYaml(_defaultDns(st.ipv6))),
                  child: Text(tr('恢复默认')),
                ),
                const Spacer(),
                prism.FilledButton(
                  onPressed: _saveDns,
                  child: Text(tr('保存 DNS')),
                ),
              ],
            ),
          ),
          SectionTitle(tr('嗅探')),
          PrismSwitchTile(
            title: Text(tr('域名嗅探')),
            subtitle: Text(
              tr(
                '从 TLS / HTTP / QUIC 里识别域名，让按域名的规则对直连 IP 的应用也生效；本地配置自带 sniffer 时以本地为准',
              ),
            ),
            value: st.sniffer,
            onChanged: (v) async {
              st.sniffer = v;
              await _reapply();
            },
          ),
          const SectionTitle('TUN'),
          PrismTile(
            title: Text(tr('协议栈')),
            subtitle: Text(
              tr('Concord 内核自带的协议栈，固定使用，不再区分 gVisor / Mixed / System'),
            ),
            trailing: const Text(
              'MIPS',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          PrismTile(
            title: Text(tr('TCP 拥塞控制')),
            subtitle: Text(tr('TUN 内 TCP 连接的拥塞算法，修改后重新连接生效')),
            trailing: Text(
              st.tunCongestion.toUpperCase(),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            onTap: () async {
              final v = await showOptionSheet<String>(
                context,
                title: tr('TCP 拥塞控制'),
                selected: st.tunCongestion,
                options: const [
                  OptionItem('cubic', 'CUBIC'),
                  OptionItem('reno', 'RENO'),
                  OptionItem('bbr', 'BBR'),
                ],
              );
              if (v == null) return;
              st.tunCongestion = v;
              if (context.mounted) snack(context, tr('重新连接后生效'));
            },
          ),
          PrismTile(
            title: const Text('MTU'),
            subtitle: Text(
              '${st.tunMtu}${Platform.isAndroid ? tr(' · 修改后重新连接生效') : ''}',
            ),
            onTap: () async {
              final v = await promptText(
                context,
                tr('MTU（1280–9000）'),
                initial: '${st.tunMtu}',
              );
              final n = int.tryParse(v ?? '');
              if (n == null) return;
              if (n < 1280 || n > 9000) {
                if (context.mounted) {
                  snack(context, tr('MTU 要在 1280 到 9000 之间'));
                }
                return;
              }
              await st.setTunMtu(n);
              await _reapply();
            },
          ),
        ],
      ),
    );
  }
}
