import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/providers.dart';
import '../app/settings.dart';
import '../domain/generator.dart' show managedLayer;
import '../l10n/l10n.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'prism_tiles.dart';
import 'rules_page.dart';
import 'theme.dart';
import 'widgets.dart';
import 'adaptive.dart';

enum _K { flag, choice, number, text, list }

/// One mihomo key in 高级设置: a dotted path into the config.
class _Item {
  const _Item(
    this.path,
    this.label,
    this.hint,
    this.kind, {
    this.choices = const [],
    this.defaultLabel,
    this.defaultEnabled,
    this.reconnect = false,
  }) : assert(kind != _K.flag || defaultEnabled != null);
  final String path, label, hint;
  final _K kind;
  final List<String> choices;

  /// What mihomo (or the source) does when the item is left unset.
  final String? defaultLabel;

  /// Used only when a successful generated config omits the boolean key.
  /// This is a typed default, never inferred from translated display text.
  final bool? defaultEnabled;

  /// Takes effect only after reconnecting.
  final bool reconnect;
}

/// docs/M3.3.md R7: advanced settings in the spirit of NekoBox, mapped to
/// the mihomo keys they control. Unset = the subscription's (or mihomo's)
/// own value; a set value is merged over it before overrides run.
class AdvancedSettingsPage extends ConsumerStatefulWidget {
  const AdvancedSettingsPage({super.key});

  @override
  ConsumerState<AdvancedSettingsPage> createState() =>
      _AdvancedSettingsPageState();
}

class _AdvancedSettingsPageState extends ConsumerState<AdvancedSettingsPage> {
  (AppState, int?, int, int, String)? _previewKey;
  Map<String, Object?>? _config;
  bool _loading = false;
  String? _previewError;

  void _observeConfig(AppState s, AppSettings st) {
    final managed = st.managed;
    final key = (
      s,
      s.active?.id,
      s.dataRevision,
      s.repo.generation,
      jsonEncode({
        'advanced': managed.advanced,
        'dns': managed.dns,
        'dnsForce': managed.dnsForce,
        'ipv6': managed.ipv6,
        'sniffer': managed.sniffer,
      }),
    );
    if (_previewKey == key) return;
    _previewKey = key;
    _config = null;
    _previewError = null;
    _loading = s.active != null;
    if (!_loading) return;

    // Telemetry may rebuild this page each second. Only profile, data or
    // relevant setting changes rebuild the config; stale reads never win.
    unawaited(
      Future<void>.microtask(() async {
        if (!mounted || _previewKey != key) return;
        try {
          final out = await s.preview();
          if (!mounted || _previewKey != key) return;
          setState(() {
            _loading = false;
            if (out?.ok == true && out?.gen != null) {
              // gen.config excludes managed fields on the no-override path.
              // Reuse the generator's final layer, including profile defaults.
              _config = managedLayer(out!.gen!.config, managed);
            } else {
              _previewError = out?.error ?? tr('没有可用的配置');
            }
          });
        } catch (_) {
          if (!mounted || _previewKey != key) return;
          setState(() {
            _loading = false;
            _previewError = tr('无法读取当前配置');
          });
        }
      }),
    );
  }

  Object? _configAt(String path) {
    Object? value = _config;
    for (final part in path.split('.')) {
      if (value is! Map) return null;
      value = value[part];
    }
    return value;
  }

  // A getter, so the labels follow a language switch.
  static List<(String, IconData, List<_Item>)> get _sections => [
    (
      tr('入站'),
      Icons.input_rounded,
      [
        _Item(
          'port',
          tr('单独的 HTTP 端口'),
          tr('除混合端口外再开一个只收 HTTP 的端口'),
          _K.number,
          defaultLabel: tr('不开'),
          reconnect: true,
        ),
        _Item(
          'socks-port',
          tr('单独的 SOCKS5 端口'),
          tr('除混合端口外再开一个只收 SOCKS5 的端口'),
          _K.number,
          defaultLabel: tr('不开'),
          reconnect: true,
        ),
      ],
    ),
    (
      tr('连接'),
      Icons.cable_rounded,
      [
        _Item(
          'unified-delay',
          tr('统一延迟'),
          tr('测速时扣除握手往返，各协议的延迟可以直接比较'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('关'),
        ),
        _Item(
          'tcp-concurrent',
          tr('TCP 并发连接'),
          tr('域名解析出多个 IP 时同时连接，用最快的那个'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('关'),
        ),
        _Item(
          'global-client-fingerprint',
          tr('全局 TLS 指纹'),
          tr('没有单独设置指纹的节点使用它（uTLS）'),
          _K.choice,
          choices: [
            'chrome',
            'firefox',
            'safari',
            'ios',
            'android',
            'edge',
            '360',
            'qq',
            'random',
          ],
          defaultLabel: tr('不伪装'),
        ),
        _Item(
          'keep-alive-interval',
          tr('Keep-Alive 间隔（秒）'),
          tr('TCP 保活探测的间隔'),
          _K.number,
          defaultLabel: '15',
        ),
        _Item(
          'keep-alive-idle',
          tr('Keep-Alive 空闲（秒）'),
          tr('连接空闲多久后开始保活探测'),
          _K.number,
          defaultLabel: '15',
        ),
        _Item(
          'disable-keep-alive',
          tr('关闭 TCP Keep-Alive'),
          tr('省电，但部分网络下长连接可能被中断'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('关'),
        ),
        _Item(
          'find-process-mode',
          tr('进程匹配'),
          tr('PROCESS-NAME 规则需要；strict 只在有进程规则时查找'),
          _K.choice,
          choices: ['off', 'strict', 'always'],
          defaultLabel: 'strict',
        ),
        _Item(
          'interface-name',
          tr('出口网卡'),
          tr('所有出站连接绑定到这块网卡（如 eth0、WLAN）'),
          _K.text,
          defaultLabel: tr('自动'),
        ),
        _Item(
          'routing-mark',
          tr('Routing Mark'),
          tr('Linux 出站连接打的 fwmark'),
          _K.number,
          defaultLabel: tr('无'),
        ),
      ],
    ),
    (
      tr('DNS'),
      Icons.dns_rounded,
      [
        _Item(
          'dns.enable',
          tr('启用内置 DNS'),
          tr('关闭后使用系统 DNS（不建议，分流可能失效）'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('开'),
        ),
        _Item(
          'dns.enhanced-mode',
          tr('增强模式'),
          tr('fake-ip 更快、防污染；redir-host 返回真实 IP，兼容性更好'),
          _K.choice,
          choices: ['fake-ip', 'redir-host'],
          defaultLabel: 'fake-ip',
        ),
        _Item(
          'dns.fake-ip-range',
          tr('Fake-IP 网段'),
          tr('分配给 fake-ip 的地址段'),
          _K.text,
          defaultLabel: '198.18.0.1/16',
        ),
        _Item(
          'dns.ipv6',
          tr('DNS 返回 IPv6'),
          tr('关闭后只返回 IPv4 地址'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('跟随 IPv6 设置'),
        ),
        _Item(
          'dns.default-nameserver',
          tr('默认 DNS'),
          tr('只用来解析其他 DNS 服务器的域名，必须是 IP'),
          _K.list,
          defaultLabel: tr('订阅或模板'),
        ),
        _Item(
          'dns.nameserver',
          tr('远程 DNS'),
          tr('主要的 DNS 服务器，可写 https:// tls:// 等'),
          _K.list,
          defaultLabel: tr('订阅或模板'),
        ),
        _Item(
          'dns.direct-nameserver',
          tr('直连 DNS'),
          tr('直连出站的域名用它解析（国内 DNS）'),
          _K.list,
          defaultLabel: tr('无'),
        ),
        _Item(
          'dns.proxy-server-nameserver',
          tr('节点域名 DNS'),
          tr('专门解析节点服务器的域名'),
          _K.list,
          defaultLabel: tr('订阅或模板'),
        ),
        _Item(
          'dns.respect-rules',
          tr('DNS 查询遵循规则'),
          tr('DNS 请求也按分流规则走代理或直连（需同时设置节点域名 DNS）'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('关'),
        ),
        _Item(
          'dns.use-system-hosts',
          tr('使用系统 hosts'),
          tr('解析时先查系统的 hosts 文件'),
          _K.flag,
          defaultEnabled: true,
          defaultLabel: tr('开'),
        ),
        _Item(
          'dns.prefer-h3',
          tr('DoH 优先 HTTP/3'),
          tr('DoH 服务器支持时用 HTTP/3'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('关'),
        ),
      ],
    ),
    (
      tr('嗅探'),
      Icons.travel_explore_rounded,
      [
        _Item(
          'sniffer.enable',
          tr('域名嗅探'),
          tr('从 TLS / HTTP / QUIC 里读出真实域名，让域名规则对 IP 连接也生效'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('跟随「DNS 与 TUN」'),
        ),
        _Item(
          'sniffer.override-destination',
          tr('用嗅探结果覆盖目标'),
          tr('出站连接使用嗅探到的域名'),
          _K.flag,
          defaultEnabled: true,
          defaultLabel: tr('开'),
        ),
        _Item(
          'sniffer.parse-pure-ip',
          tr('嗅探纯 IP 连接'),
          tr('没有域名的连接也尝试嗅探'),
          _K.flag,
          defaultEnabled: true,
          defaultLabel: tr('开'),
        ),
        _Item(
          'sniffer.force-dns-mapping',
          tr('强制 DNS 映射'),
          tr('对 redir-host 的结果也做嗅探'),
          _K.flag,
          defaultEnabled: true,
          defaultLabel: tr('开'),
        ),
        _Item(
          'sniffer.sniff.HTTP.ports',
          tr('HTTP 嗅探端口'),
          tr('端口或范围，如 80、8080-8880'),
          _K.list,
          defaultLabel: '80, 8080-8880',
        ),
        _Item(
          'sniffer.sniff.TLS.ports',
          tr('TLS 嗅探端口'),
          tr('端口或范围'),
          _K.list,
          defaultLabel: '443, 8443',
        ),
        _Item(
          'sniffer.sniff.QUIC.ports',
          tr('QUIC 嗅探端口'),
          tr('端口或范围'),
          _K.list,
          defaultLabel: '443, 8443',
        ),
      ],
    ),
    (
      tr('TUN'),
      Icons.vpn_lock_rounded,
      [
        _Item(
          'tun.endpoint-independent-nat',
          tr('端点无关 NAT'),
          tr('改善部分游戏和 P2P 的 UDP 连通性，略增开销'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('关'),
          reconnect: true,
        ),
        _Item(
          'tun.udp-timeout',
          tr('UDP 会话超时（秒）'),
          tr('UDP 会话多久没有数据就关闭'),
          _K.number,
          defaultLabel: '300',
          reconnect: true,
        ),
      ],
    ),
    (
      tr('GEO 数据'),
      Icons.public_rounded,
      [
        _Item(
          'geodata-mode',
          tr('GeoIP 使用 dat 格式'),
          tr('关闭时用 mmdb（更小）'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('关'),
        ),
        _Item(
          'geo-auto-update',
          tr('自动更新 GEO 数据'),
          tr('由内核定期下载 GeoIP / GeoSite'),
          _K.flag,
          defaultEnabled: false,
          defaultLabel: tr('关'),
        ),
        _Item(
          'geo-update-interval',
          tr('GEO 更新间隔（小时）'),
          tr('自动更新的间隔'),
          _K.number,
          defaultLabel: '24',
        ),
        _Item(
          'geox-url.geoip',
          tr('GeoIP 下载地址'),
          tr('dat 格式'),
          _K.text,
          defaultLabel: tr('内核默认'),
        ),
        _Item(
          'geox-url.geosite',
          tr('GeoSite 下载地址'),
          tr('dat 格式'),
          _K.text,
          defaultLabel: tr('内核默认'),
        ),
        _Item(
          'geox-url.mmdb',
          tr('MMDB 下载地址'),
          tr('mmdb 格式'),
          _K.text,
          defaultLabel: tr('内核默认'),
        ),
      ],
    ),
    (
      tr('日志与存储'),
      Icons.receipt_long_rounded,
      [
        _Item(
          'log-level',
          tr('内核日志级别'),
          tr('debug 会产生大量日志'),
          _K.choice,
          choices: ['silent', 'error', 'warning', 'info', 'debug'],
          defaultLabel: 'info',
        ),
        _Item(
          'profile.store-selected',
          tr('保存策略组选择'),
          tr('内核自己记住选择（App 也会记住）'),
          _K.flag,
          defaultEnabled: true,
          defaultLabel: tr('开'),
        ),
        _Item(
          'profile.store-fake-ip',
          tr('保存 Fake-IP 映射'),
          tr('重启后 fake-ip 地址不变'),
          _K.flag,
          defaultEnabled: true,
          defaultLabel: tr('开'),
        ),
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final st = ref.watch(settingsProvider);
    _observeConfig(s, st);
    final m = Mimo.of(context);

    Future<void> applied({
      bool reconnect = false,
      bool vpnRestart = false,
    }) async {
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

    Widget icon(IconData i, [Color? c]) => IconBadge(i, size: 32, color: c);

    return MimoPageScaffold(
      appBar: mimoBar(
        context,
        tr('高级设置'),
        actions: [
          prism.TextButton(
            onPressed: () async {
              if (await confirm(
                context,
                tr('全部恢复默认？'),
                tr('这里的设置全部清除，改用订阅或内核自己的值。'),
                ok: tr('恢复'),
              )) {
                final prevIpv6 = st.ipv6;
                await st.resetAdvanced();
                await applied(
                  vpnRestart: Platform.isAndroid && prevIpv6 != st.ipv6,
                );
              }
            },
            child: Text(tr('全部恢复默认')),
          ),
        ],
      ),
      body: AdaptiveListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
            child: Text(
              tr('开关只有开和关；未设置时显示当前配置的值。长按恢复继承，覆写仍可修改最终结果。'),
              style: TextStyle(color: m.muted, fontSize: 12.5),
            ),
          ),
          PrismTile(
            leading: icon(Icons.rule_rounded),
            title: Text(tr('自定义规则')),
            subtitle: Text(tr('在应用规则上叠加自己的分流规则')),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => push(context, const RulesPage()),
          ),
          if (_previewError != null)
            PrismTile(
              leading: icon(Icons.error_outline_rounded),
              title: Text(tr('无法读取当前配置')),
              subtitle: Text(_previewError!),
              trailing: prism.TextButton(
                onPressed: () => setState(() => _previewKey = null),
                child: Text(tr('重试')),
              ),
            )
          else if (s.active == null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 8),
              child: Text(tr('选择配置后才能读取继承的开关状态。')),
            ),
          for (final (title, ic, items) in _sections)
            SettingsGroup(
              title: title,
              children: [
                for (final it in items) _tile(context, st, it, ic, applied),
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
              PrismTile(
                leading: icon(Icons.speed_rounded, Mimo.cyan),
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
    );
  }

  Widget _tile(
    BuildContext context,
    AppSettings st,
    _Item it,
    IconData ic,
    Future<void> Function({bool reconnect}) applied,
  ) {
    final m = Mimo.of(context);
    final v = st.advancedAt(it.path);
    final set = v != null;
    final valueText = switch (v) {
      null => it.defaultLabel ?? tr('默认'),
      bool b => b ? tr('开') : tr('关'),
      List l => l.join(', '),
      _ => '$v',
    };
    Future<void> save(Object? nv) async {
      await st.setAdvanced(it.path, nv);
      await applied(reconnect: it.reconnect);
    }

    if (it.kind == _K.flag) {
      final inherited = _configAt(it.path);
      final enabled = v is bool
          ? v
          : _config == null || (inherited != null && inherited is! bool)
          ? null
          : inherited is bool
          ? inherited
          : it.defaultEnabled!;
      if (enabled == null) {
        return PrismTile(
          key: ValueKey('advanced-${it.path}'),
          leading: IconBadge(ic, size: 32),
          title: Text(it.label),
          subtitle: Text(it.hint, maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: Text(_loading ? tr('读取中') : tr('未读取')),
        );
      }
      return PrismSwitchTile(
        key: ValueKey('advanced-${it.path}'),
        leading: IconBadge(ic, size: 32),
        title: Text(it.label),
        subtitle: Text(it.hint, maxLines: 2, overflow: TextOverflow.ellipsis),
        value: enabled,
        onChanged: (next) => save(next),
        onLongPress: set ? () => save(null) : null,
      );
    }

    Future<void> edit() async {
      switch (it.kind) {
        case _K.flag:
          return;
        case _K.choice:
          final pick = await prism.showSheet<String>(
            context: context,
            builder: (c) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  prism.ListHeader(title: it.label, caption: it.hint),
                  PrismTile(
                    selected: v == null,
                    leading: Icon(
                      v == null
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                    ),
                    title: Text(tr('默认（{0}）', [it.defaultLabel ?? '-'])),
                    onTap: () => Navigator.pop(c, '\u0000'),
                  ),
                  for (final ch in it.choices)
                    PrismTile(
                      selected: v == ch,
                      leading: Icon(
                        v == ch
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                      ),
                      title: Text(ch),
                      onTap: () => Navigator.pop(c, ch),
                    ),
                ],
              ),
            ),
          );
          if (pick != null) await save(pick == '\u0000' ? null : pick);
        case _K.number:
          final t = await promptText(
            context,
            it.label,
            initial: v == null ? '' : '$v',
            hint: tr('留空 = 默认'),
          );
          if (t == null) return;
          final n = int.tryParse(t.trim());
          await save(t.trim().isEmpty ? null : n);
        case _K.text:
          final t = await promptText(
            context,
            it.label,
            initial: v == null ? '' : '$v',
            hint: tr('留空 = 默认'),
          );
          if (t == null) return;
          await save(t.trim().isEmpty ? null : t.trim());
        case _K.list:
          final t = await promptText(
            context,
            it.label,
            initial: v is List ? v.join('\n') : '',
            hint: tr('每行一个，留空 = 默认'),
          );
          if (t == null) return;
          final items = [
            for (final l in t.split(RegExp(r'[\n,]')))
              if (l.trim().isNotEmpty) l.trim(),
          ];
          await save(items.isEmpty ? null : items);
      }
    }

    return PrismTile(
      leading: IconBadge(
        ic,
        size: 32,
        color: set ? Theme.of(context).colorScheme.primary : m.muted,
      ),
      title: Text(it.label),
      subtitle: Text(it.hint, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 130),
        child: Text(
          valueText,
          textAlign: TextAlign.end,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: set ? FontWeight.w700 : FontWeight.w400,
            color: set ? Theme.of(context).colorScheme.primary : m.muted,
            fontSize: 13,
          ),
        ),
      ),
      onTap: edit,
      onLongPress: set ? () => save(null) : null,
    );
  }
}
