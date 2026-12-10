import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../domain/node_builder.dart';
import '../domain/openvpn.dart';
import '../l10n/l10n.dart';
import 'common.dart';
import 'capsule/popup.dart' as capsule;
import 'glass_style.dart';
import 'page_chrome.dart';
import 'prism_bar.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'widgets.dart';
import 'adaptive.dart';

/// F-PRX-7: fill in a node by hand. The choices offered follow what each
/// core supports (lib/domain/node_builder.dart); the last section picks the
/// core that runs it.
class NodeBuilderPage extends ConsumerStatefulWidget {
  const NodeBuilderPage({super.key});
  @override
  ConsumerState<NodeBuilderPage> createState() => _NodeBuilderPageState();
}

class _NodeBuilderPageState extends ConsumerState<NodeBuilderPage> {
  final d = NodeDraft(
    concord: defaultTargetPlatform == TargetPlatform.android,
  );

  /// 'mihomo' / 'xray'; null = the recommended one.
  String? _engine;
  bool _saving = false;
  bool _showErrors = false;
  String? _saveError;

  /// Bumped when a field is filled by a button, so text fields re-read it.
  int _gen = 0;

  ({List<String> groups, List<String> nodes}) _chainTargets = (
    groups: const [],
    nodes: const [],
  );

  @override
  void initState() {
    super.initState();
    _loadChainTargets();
  }

  Future<void> _loadChainTargets() async {
    final targets = await ref
        .read(appStateProvider)
        .repo
        .availableDialerTargets();
    if (mounted) setState(() => _chainTargets = targets);
  }

  Future<void> _pickChainTarget() async {
    final targets = await ref
        .read(appStateProvider)
        .repo
        .availableDialerTargets(requireUdp: d.requiresUdpFront);
    if (!mounted) return;
    setState(() => _chainTargets = targets);
    final chosen = await prism.showSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            PrismTile(
              leading: const Icon(Icons.close),
              title: Text(tr('不使用链式代理')),
              onTap: () => Navigator.pop(ctx, ''),
            ),
            if (_chainTargets.groups.isNotEmpty) ...[
              _sheetHeader(ctx, tr('策略组')),
              for (final g in _chainTargets.groups)
                PrismTile(
                  leading: const Icon(Icons.layers_outlined),
                  title: Text(g),
                  trailing: d.dialerProxy.trim() == g
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(ctx, g),
                ),
            ],
            if (_chainTargets.nodes.isNotEmpty) ...[
              _sheetHeader(ctx, tr('已有节点')),
              for (final n in _chainTargets.nodes)
                PrismTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(n),
                  trailing: d.dialerProxy.trim() == n
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(ctx, n),
                ),
            ],
          ],
        ),
      ),
    );
    if (chosen != null && mounted) {
      _set(() {
        d.dialerProxy = chosen;
        _gen++;
      });
    }
  }

  /// Section caption inside a prism sheet.
  Widget _sheetHeader(BuildContext ctx, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: Text(
      text,
      style: prism.AppTextStyle.footnote
          .of(ctx, emphasized: true)
          .copyWith(color: Theme.of(ctx).colorScheme.onSurfaceVariant),
    ),
  );

  void _set(void Function() f) => setState(() {
    f();
    d.normalize();
    _saveError = null;
  });

  String get _engineNow {
    if (d.concord) return d.recommended;
    final e = _engine;
    if (e == 'mihomo' && d.mihomoOk) return e!;
    if (e == 'xray' && d.xrayOk) return e!;
    return d.recommended;
  }

  Future<void> _save() async {
    if (_saving || ref.read(appStateProvider).busy) return;
    final err = d.problem;
    if (err != null) {
      setState(() => _showErrors = true);
      snack(context, err);
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final engine = _engineNow;
      final s = ref.read(appStateProvider);
      final id = await s.createBuiltNode(
        mihomo: d.toMihomo(),
        xray: d.toXray(),
        name: d.name.trim().isNotEmpty
            ? d.name.trim()
            : '${d.server.trim()}:${d.port}',
        // The recommended core stays on the auto engine (F-PRX-12); another
        // choice is the user's and is kept.
        engine: engine == d.recommended ? 'auto' : engine,
        addToLibrary: true,
      );
      if (!mounted) return;
      if (id == null) {
        setState(() => _saveError = tr('添加节点失败，请重试'));
        return;
      }
      Navigator.pop(context);
      snack(
        context,
        s.lastError != null
            ? tr('节点已保存，当前配置未能重新应用')
            : tr('已添加节点「{0}」', [
                d.name.trim().isNotEmpty ? d.name.trim() : d.server.trim(),
              ]),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _saveError = tr('添加节点失败，请重试'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ---------------------------------------------------------------- fields

  Widget _text(
    String label,
    String value,
    ValueChanged<String> on, {
    String? hint,
    bool secret = false,
    bool number = false,
    bool multiline = false,
    Widget? suffix,
    String? key,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: _LabeledTextField(
        key: ValueKey('${key ?? label}-${d.proto.name}-$_gen'),
        label: label,
        initialValue: value,
        hint: hint,
        obscureText: secret,
        keyboardType: number
            ? TextInputType.number
            : (multiline ? TextInputType.multiline : null),
        minLines: multiline ? 3 : 1,
        maxLines: multiline ? 6 : 1,
        style: multiline
            ? const TextStyle(fontFamily: 'monospace', fontSize: 12)
            : null,
        autocorrect: false,
        suffixIcon: suffix,
        onChanged: (v) => _set(() => on(v)),
      ),
    );
  }

  Widget _drop<T>(
    String label,
    T value,
    List<(T, String)> items,
    ValueChanged<T> on,
  ) {
    final selected = items.firstWhere((item) => item.$1 == value).$2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(
              label,
              style: prism.AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: prismSchemeOf(context).onSurfaceVariant),
            ),
          ),
          capsule.PopupAnchor(
            targetBuilder: (open) => prism.TextButton(
              onPressed: _saving ? null : open,
              style: prism.ButtonStyle.from(
                foregroundColor: prismSchemeOf(context).onSurface,
                backgroundColor: Colors.transparent,
                backgroundBuilder: prism.LiquidGlass.buttonBackground(
                  (_) => glassControl(prismSchemeOf(context)),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                minimumSize: const Size(0, 52),
              ),
              child: Row(
                children: [
                  Expanded(child: Text(selected)),
                  const Icon(Icons.unfold_more_rounded, size: 20),
                ],
              ),
            ),
            popupBuilder: (_) => capsule.PopupMenu(
              items: [
                for (final (v, text) in items)
                  prism.PopupMenuItem(
                    label: text,
                    checked: value == v,
                    onPressed: () {
                      if (mounted && !_saving) _set(() => on(v));
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _switch(
    String title,
    bool value,
    ValueChanged<bool> on, {
    String? subtitle,
  }) => PrismSwitchTile(
    value: value,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    onChanged: (v) => _set(() => on(v)),
  );

  Widget _group(String title, List<Widget> fields) => SettingsGroup(
    title: title,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(children: fields),
      ),
    ],
  );

  Widget _gen4(VoidCallback f) => prism.IconButton(
    tooltip: tr('随机生成'),
    icon: const Icon(Icons.casino_outlined),
    onPressed: () => setState(() {
      f();
      _gen++;
    }),
  );

  static String _uuid4() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  static String _key(int bytes) => base64.encode(
    List<int>.generate(bytes, (_) => Random.secure().nextInt(256)),
  );

  // ---------------------------------------------------------------- sections

  List<Widget> _credentials() {
    final p = d.proto;
    return [
      if (p == NodeProto.vless || p == NodeProto.vmess || p == NodeProto.tuic)
        _text(
          'UUID',
          d.uuid,
          (v) => d.uuid = v,
          suffix: _gen4(() => d.uuid = _uuid4()),
        ),
      if (p == NodeProto.shadowsocks)
        _drop(tr('加密方式'), d.ssCipher, [
          for (final c in ssCiphers) (c, c),
        ], (v) => d.ssCipher = v),
      if (p == NodeProto.vmess)
        _drop(tr('加密方式'), d.vmessCipher, [
          for (final c in vmessCiphers) (c, c),
        ], (v) => d.vmessCipher = v),
      if (p == NodeProto.socks5 ||
          p == NodeProto.http ||
          p == NodeProto.openvpn)
        _text(tr('用户名（可不填）'), d.username, (v) => d.username = v),
      if (p != NodeProto.vless &&
          p != NodeProto.vmess &&
          p != NodeProto.wireguard)
        _text(
          p == NodeProto.nowhere
              ? tr('密码（32 位小写十六进制）')
              : p == NodeProto.socks5 ||
                   p == NodeProto.http ||
                   p == NodeProto.openvpn
              ? tr('密码（可不填）')
              : tr('密码'),
          d.password,
          (v) => d.password = v,
          secret: p != NodeProto.shadowsocks || !d.ssCipher.startsWith('2022-'),
          hint: p == NodeProto.shadowsocks && d.ssCipher.startsWith('2022-')
              ? tr('Base64 密钥（{0} 字节）', [d.ssCipher.contains('128') ? 16 : 32])
              : null,
          suffix: p == NodeProto.shadowsocks && d.ssCipher.startsWith('2022-')
              ? _gen4(
                  () => d.password = _key(d.ssCipher.contains('128') ? 16 : 32),
                )
              : null,
        ),
      if (d.visionAllowed)
        _switch(
          tr('XTLS Vision 流控'),
          d.vision,
          (v) => d.vision = v,
          subtitle: 'flow: xtls-rprx-vision',
        ),
    ];
  }

  List<Widget> _transport() => [
    _drop(tr('传输方式'), d.net, [
      for (final n in netsOf(d.proto))
        (n, n == NodeNet.http ? tr('HTTP 伪装') : n.label),
    ], (v) => d.net = v),
    if (d.net == NodeNet.ws ||
        d.net == NodeNet.httpupgrade ||
        d.net == NodeNet.xhttp) ...[
      _text(tr('路径'), d.path, (v) => d.path = v, hint: '/'),
      _text('Host', d.host, (v) => d.host = v, hint: tr('可不填')),
    ],
    if (d.net == NodeNet.http) ...[
      _text(
        tr('HTTP 伪装 Host（如 apple.com）'),
        d.host,
        (v) => d.host = v,
        hint: 'apple.com',
      ),
      _text(tr('HTTP 伪装路径（默认 /）'), d.path, (v) => d.path = v, hint: '/'),
      _drop(tr('HTTP 请求方法'), d.httpMethod, [
        for (final m in httpMethods) (m, m.isEmpty ? tr('（不设置）') : m),
      ], (v) => d.httpMethod = v),
    ],
    if (d.net == NodeNet.grpc)
      _text(tr('gRPC 服务名'), d.serviceName, (v) => d.serviceName = v),
    if (d.net == NodeNet.xhttp)
      _drop(tr('XHTTP 模式'), d.xhttpMode, [
        for (final m in xhttpModes) (m, m),
      ], (v) => d.xhttpMode = v),
  ];

  List<Widget> _security() {
    final builtin = hasBuiltinTls(d.proto);
    final secs = secsOf(d.proto, d.net);
    return [
      if (!builtin && secs.length > 1)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: prism.SegmentedControl<NodeSec>(
            segments: [
              for (final s in secs) (s, s == NodeSec.none ? tr('无') : s.label),
            ],
            value: d.sec,
            onChanged: (v) => _set(() => d.sec = v),
          ),
        ),
      if (!builtin && secs.length == 1)
        PrismTile(title: Text(tr('{0} 节点固定使用 TLS', [d.proto.label]))),
      if (d.usesTls || d.usesReality) ...[
        _text(
          d.usesReality ? tr('SNI（伪装的网站域名）') : 'SNI',
          d.sni,
          (v) => d.sni = v,
          hint: d.usesReality ? 'www.microsoft.com' : tr('可不填，默认服务器地址'),
        ),
        if (d.proto != NodeProto.hysteria2 && d.proto != NodeProto.tuic)
          _drop(tr('浏览器指纹'), d.fingerprint, [
            for (final f in fingerprints) (f, f),
          ], (v) => d.fingerprint = v),
      ],
      if (d.usesReality) ...[
        _text(
          tr('REALITY 公钥'),
          d.realityPublicKey,
          (v) => d.realityPublicKey = v,
          hint: tr('服务端的 publicKey / pbk'),
        ),
        _text(
          'Short ID',
          d.realityShortId,
          (v) => d.realityShortId = v,
          hint: tr('十六进制，可不填'),
        ),
        _text('SpiderX', d.spiderX, (v) => d.spiderX = v, hint: tr('可不填')),
      ],
      if (d.usesTls) ...[
        _text(
          'ALPN',
          d.alpn,
          (v) => d.alpn = v,
          hint: d.proto == NodeProto.hysteria2 || d.proto == NodeProto.tuic
              ? tr('可不填，默认 h3')
              : tr('可不填，如 h2,http/1.1'),
        ),
        _text(
          tr('证书指纹 SHA-256（自签证书用）'),
          d.pinSha256,
          (v) => d.pinSha256 = v,
          hint: tr('可不填'),
        ),
        if (d.insecureAllowed)
          _switch(
            tr('跳过证书验证'),
            d.insecure,
            (v) => d.insecure = v,
            subtitle: d.insecure
                ? tr('不安全；Xray 已不支持，只能用 mihomo 运行。自签证书请改填证书指纹')
                : tr('不安全，只在自签证书又不知道指纹时用'),
          ),
        _switch(
          tr('启用 ECH（加密 SNI）'),
          d.echEnable,
          (v) => d.echEnable = v,
          subtitle: tr(
            '隐藏握手时的真实 SNI；支持动态 DNS 查询（如 Cloudflare ECH）或静态 Base64 配置',
          ),
        ),
        if (d.echEnable) ...[
          _text(
            tr('ECH 查询域名（可不填）'),
            d.echQueryServerName,
            (v) => d.echQueryServerName = v,
            hint: 'cloudflare-ech.com',
          ),
          _text(
            tr('ECH 静态配置 Base64（可不填）'),
            d.echConfig,
            (v) => d.echConfig = v,
            hint: tr('留空则通过 DNS 动态获取 ECH 配置'),
          ),
        ],
      ],
    ];
  }

  List<Widget> _nowhere() => [
    _drop(tr('承载网络'), d.nowhereNetwork, const [
      ('tcp', 'TCP'),
      ('udp', 'UDP'),
    ], (v) => d.nowhereNetwork = v),
    _switch(tr('启用 Morph'), d.nowhereMorph, (v) => d.nowhereMorph = v),
    _drop(tr('Morph 等级'), d.nowhereGrade, const [
      ('full', 'Full'),
      ('core', 'Core'),
    ], (v) => d.nowhereGrade = v),
    _drop(tr('加密方式'), d.nowhereCipher, const [
      ('chacha', 'ChaCha'),
      ('aes', 'AES'),
    ], (v) => d.nowhereCipher = v),
    // Optional connection settings stay collapsed like the schema editor.
    ExpansionTile(
      title: Text(tr('高级')),
      children: [
        _text('SNI', d.sni, (v) => d.sni = v, hint: tr('可不填')),
        _text(
          tr('证书 pin（64 位小写十六进制）'),
          d.pinSha256,
          (v) => d.pinSha256 = v,
          hint: tr('可不填'),
        ),
        _drop(tr('TCP 前导'), d.nowhereTcpPrelude, [
          ('', tr('内核默认')),
          ('fade', 'fade'),
          ('full8', 'full8'),
          ('low7', 'low7'),
        ], (v) => d.nowhereTcpPrelude = v),
        _drop(tr('UDP 前导'), d.nowhereUdpPrelude, [
          ('', tr('内核默认')),
          ('fade', 'fade'),
          ('full8', 'full8'),
          ('low7', 'low7'),
        ], (v) => d.nowhereUdpPrelude = v),
        _text(
          tr('握手超时（毫秒）'),
          d.nowhereHandshakeTimeout,
          (v) => d.nowhereHandshakeTimeout = v,
          number: true,
          hint: tr('留空或 0 使用内核默认，最大 300000'),
        ),
        _text(
          tr('建立连接超时（毫秒）'),
          d.nowhereSetupTimeout,
          (v) => d.nowhereSetupTimeout = v,
          number: true,
          hint: tr('留空或 0 使用内核默认，最大 300000'),
        ),
      ],
    ),
  ];

  List<Widget> _hysteria() => [
    _text(
      tr('端口跳跃（可不填）'),
      d.hopPorts,
      (v) => d.hopPorts = v,
      hint: '20000-30000',
    ),
    if (d.hopPorts.trim().isNotEmpty)
      _text(
        tr('跳跃间隔（秒）'),
        d.hopInterval,
        (v) => d.hopInterval = v,
        number: true,
        hint: '30',
      ),
    _text(
      tr('混淆密码 salamander（可不填）'),
      d.obfsPassword,
      (v) => d.obfsPassword = v,
      secret: true,
    ),
    _text(tr('上行带宽（可不填）'), d.up, (v) => d.up = v, hint: '50 Mbps'),
    _text(tr('下行带宽（可不填）'), d.down, (v) => d.down = v, hint: '200 Mbps'),
  ];

  List<Widget> _wireguard() => [
    _text(
      tr('本机私钥'),
      d.wgPrivateKey,
      (v) => d.wgPrivateKey = v,
      secret: true,
      hint: tr('[Interface] PrivateKey'),
    ),
    _text(
      tr('本机 IPv4 地址'),
      d.wgAddress4,
      (v) => d.wgAddress4 = v,
      hint: '10.0.0.2',
    ),
    _text(
      tr('本机 IPv6 地址（可不填）'),
      d.wgAddress6,
      (v) => d.wgAddress6 = v,
      hint: 'fd00::2',
    ),
    _text(
      tr('对端公钥'),
      d.wgPeerPublicKey,
      (v) => d.wgPeerPublicKey = v,
      hint: tr('[Peer] PublicKey'),
    ),
    _text(
      tr('预共享密钥（可不填）'),
      d.wgPreSharedKey,
      (v) => d.wgPreSharedKey = v,
      secret: true,
    ),
    _text(
      tr('允许的 IP'),
      d.wgAllowedIps,
      (v) => d.wgAllowedIps = v,
      hint: '0.0.0.0/0, ::/0',
    ),
    _text(
      tr('Reserved（可不填）'),
      d.wgReserved,
      (v) => d.wgReserved = v,
      hint: tr('如 Cloudflare WARP：1,2,3'),
    ),
    _text(
      tr('MTU（可不填）'),
      d.wgMtu,
      (v) => d.wgMtu = v,
      number: true,
      hint: '1408',
    ),
    _text(
      tr('保活间隔（秒，可不填）'),
      d.wgKeepalive,
      (v) => d.wgKeepalive = v,
      number: true,
      hint: '25',
    ),
    // Kept Material: prism's collapsible section is sliver-based and not a
    // drop-in for ExpansionTile inside this column.
    ExpansionTile(
      title: Text(tr('AmneziaWG 混淆参数（可选，仅 mihomo）')),
      children: [
        _text('Jc', d.wgAwgJc, (v) => d.wgAwgJc = v, number: true),
        _text('Jmin', d.wgAwgJmin, (v) => d.wgAwgJmin = v, number: true),
        _text('Jmax', d.wgAwgJmax, (v) => d.wgAwgJmax = v, number: true),
        _text('S1', d.wgAwgS1, (v) => d.wgAwgS1 = v, number: true),
        _text('S2', d.wgAwgS2, (v) => d.wgAwgS2 = v, number: true),
        _text('H1', d.wgAwgH1, (v) => d.wgAwgH1 = v, number: true),
        _text('H2', d.wgAwgH2, (v) => d.wgAwgH2 = v, number: true),
        _text('H3', d.wgAwgH3, (v) => d.wgAwgH3 = v, number: true),
        _text('H4', d.wgAwgH4, (v) => d.wgAwgH4 = v, number: true),
      ],
    ),
  ];

  List<Widget> _openvpn() => [
    _drop(tr('传输协议'), d.ovpnProto, [
      for (final p in ovpnProtos) (p, p.toUpperCase()),
    ], (v) => d.ovpnProto = v),
    _drop(tr('加密方式'), d.ovpnCipher, [
      for (final c in openVpnSupportedCiphers) (c, c),
    ], (v) => d.ovpnCipher = v),
    _drop(tr('摘要算法'), d.ovpnAuth, [
      for (final a in openVpnSupportedAuths) (a, a),
    ], (v) => d.ovpnAuth = v),
    _drop('comp-lzo', d.ovpnCompLzo, [
      for (final c in openVpnCompLzoChoices) (c, c.isEmpty ? tr('（不设置）') : c),
    ], (v) => d.ovpnCompLzo = v),
    _text(
      tr('CA 证书（PEM，必填）'),
      d.ovpnCa,
      (v) => d.ovpnCa = v,
      multiline: true,
      hint: '-----BEGIN CERTIFICATE-----',
    ),
    _text(
      tr('客户端证书（PEM）'),
      d.ovpnCert,
      (v) => d.ovpnCert = v,
      multiline: true,
      hint: tr('仅证书认证需要；账号密码认证可留空'),
    ),
    _text(
      tr('客户端私钥（PEM）'),
      d.ovpnKey,
      (v) => d.ovpnKey = v,
      multiline: true,
      hint: tr('仅证书认证需要；账号密码认证可留空'),
    ),
    _drop(tr('控制通道预共享密钥'), d.ovpnControlKeyType, [
      for (final k in ovpnControlKeyTypes) (k, k.isEmpty ? tr('（不使用）') : k),
    ], (v) => d.ovpnControlKeyType = v),
    if (d.ovpnControlKeyType == 'tls-auth')
      _drop('key-direction', d.ovpnKeyDirection, [
        for (final dir in openVpnKeyDirections)
          (dir, dir.isEmpty ? tr('（不设置）') : dir),
      ], (v) => d.ovpnKeyDirection = v),
    if (d.ovpnControlKeyType.isNotEmpty)
      _text(
        tr('{0} 密钥内容', [d.ovpnControlKeyType]),
        d.ovpnControlKey,
        (v) => d.ovpnControlKey = v,
        multiline: true,
        hint: d.ovpnControlKeyType == 'tls-crypt-v2'
            ? '-----BEGIN OpenVPN tls-crypt-v2 client key-----'
            : '-----BEGIN OpenVPN Static key V1-----',
        key: 'ovpn-ctrl-${d.ovpnControlKeyType}',
      ),
    _text(
      tr('MTU（可不填）'),
      d.ovpnMtu,
      (v) => d.ovpnMtu = v,
      number: true,
      hint: '1500',
    ),
  ];

  List<Widget> _ssObfs() => [
    _drop(tr('伪装类型（HTTP / TLS 混淆）'), d.ssObfsMode, [
      ('', tr('无')),
      ('obfs-http', tr('HTTP 伪装（obfs-local / simple-obfs）')),
      ('obfs-tls', tr('TLS 伪装（obfs-local / simple-obfs）')),
      ('xray-http', tr('HTTP 伪装（v2rayNG / Xray TCP HTTP）')),
    ], (v) => d.ssObfsMode = v),
    if (d.ssObfsMode.isNotEmpty)
      _text(
        tr('伪装 Host（如 apple.com）'),
        d.ssObfsHost,
        (v) => d.ssObfsHost = v,
        hint: 'apple.com',
      ),
    if (d.ssObfsMode == 'xray-http')
      _text(
        tr('HTTP 伪装路径（默认 /）'),
        d.ssObfsPath,
        (v) => d.ssObfsPath = v,
        hint: '/',
      ),
    if (d.ssObfsMode == 'obfs-http' || d.ssObfsMode == 'obfs-tls')
      _switch('TCP Fast Open (fast-open)', d.ssTfo, (v) => d.ssTfo = v),
  ];

  /// 链式代理 (`dialer-proxy`): route this node's connection to its server
  /// through an existing encrypted node or policy group (mihomo only).
  List<Widget> _chain() => [
    _text(
      tr('前置节点或策略组（可不填）'),
      d.dialerProxy,
      (v) => d.dialerProxy = v,
      hint: tr('点右侧图标选择已有加密节点或策略组'),
      suffix:
          (_chainTargets.groups.isNotEmpty || _chainTargets.nodes.isNotEmpty)
          ? prism.IconButton(
              tooltip: tr('选择前置节点或策略组'),
              icon: const Icon(Icons.account_tree_outlined),
              onPressed: _pickChainTarget,
            )
          : null,
      key: 'dialer-proxy',
    ),
  ];

  List<Widget> _tuic() => [
    _drop(tr('拥塞控制'), d.congestion, [
      for (final c in tuicCongestion) (c, c),
    ], (v) => d.congestion = v),
    _drop(tr('UDP 转发模式'), d.udpRelayMode, [
      for (final c in tuicUdpModes) (c, c),
    ], (v) => d.udpRelayMode = v),
  ];

  Widget _engines() {
    if (d.concord) return const SizedBox.shrink();
    final m = Mimo.of(context);
    final rec = d.recommended;
    final now = _engineNow;
    Widget tile(String e, String title, String sub) => RadioListTile<String>(
      value: e,
      title: Row(
        children: [
          Text(title),
          if (e == rec) ...[
            const SizedBox(width: 8),
            Tag(tr('推荐'), color: Mimo.violet),
          ],
        ],
      ),
      subtitle: Text(sub),
    );
    final why = rec == 'xray' && d.mihomoOk
        ? tr('XHTTP 是 Xray 自己的传输方式，用 Xray 运行更可靠')
        : rec == 'mihomo' && d.xrayOk
        ? tr('两个内核都能运行，mihomo 更省电')
        : null;
    // Kept Material: prism_ui has no radio button/group.
    return RadioGroup<String>(
      groupValue: now,
      onChanged: (v) => setState(() => _engine = v),
      child: SettingsGroup(
        title: tr('运行内核'),
        children: [
          if (d.mihomoOk) tile('mihomo', 'mihomo', tr('内置内核，省电，支持的协议最多')),
          if (d.xrayOk) tile('xray', 'Xray', tr('由 Xray 插件运行，Xray 的新特性最全')),
          if (why != null || !d.mihomoOk || !d.xrayOk)
            Container(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Text(
                [
                  ?why,
                  if (!d.mihomoOk) d.mihomoBlocker!,
                  if (!d.xrayOk && d.mihomoOk) d.xrayBlocker!,
                ].join('\n'),
                style: TextStyle(color: m.muted, fontSize: 12.5),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final problem = _saveError ?? (_showErrors ? d.problem : null);
    final busy = ref.watch(appStateProvider.select((s) => s.busy));
    final nets = netsOf(d.proto);
    return PrismBridge(
      child: MimoPageScaffold(
        appBar: mimoBar(context, tr('填写节点参数')),
        bottomBlur: true,
        body: AdaptiveListView(
          padding: const EdgeInsets.only(top: 8, bottom: 16),
          children: [
            _group(tr('协议'), [
              _drop(
                tr('节点类型'),
                d.proto,
                [for (final p in NodeProto.values) (p, p.label)],
                (v) {
                  const defaults = {443, 1194, 51820};
                  if (d.port == null || defaults.contains(d.port)) {
                    d.port = switch (v) {
                      NodeProto.openvpn => 1194,
                      NodeProto.wireguard => 51820,
                      _ => 443,
                    };
                    _gen++;
                  }
                  d.proto = v;
                },
              ),
            ]),
            _group(tr('服务器'), [
              _text(tr('名称（可不填）'), d.name, (v) => d.name = v),
              _text(
                tr('服务器地址'),
                d.server,
                (v) => d.server = v,
                hint: tr('域名或 IP'),
              ),
              _text(
                tr('端口'),
                d.port?.toString() ?? '',
                (v) => d.port = int.tryParse(v.trim()),
                number: true,
              ),
              ..._credentials(),
            ]),
            if (nets.isNotEmpty) _group(tr('传输'), _transport()),
            if (d.proto == NodeProto.shadowsocks) _group(tr('伪装混淆'), _ssObfs()),
            if (d.proto != NodeProto.nowhere &&
                (nets.isNotEmpty || hasBuiltinTls(d.proto)))
              _group(nets.isNotEmpty ? tr('安全') : 'TLS', _security()),
            if (d.proto == NodeProto.nowhere) _group('Nowhere', _nowhere()),
            if (d.proto == NodeProto.hysteria2)
              _group('Hysteria2', _hysteria()),
            if (d.proto == NodeProto.tuic) _group('TUIC', _tuic()),
            if (d.proto == NodeProto.wireguard)
              _group('WireGuard', _wireguard()),
            if (d.proto == NodeProto.openvpn) _group('OpenVPN', _openvpn()),
            if (d.udpConfigurable)
              SettingsGroup(
                children: [_switch(tr('允许 UDP'), d.udp, (v) => d.udp = v)],
              ),
            if (d.mihomoOk && d.proto != NodeProto.nowhere)
              _group(tr('链式代理'), _chain()),
            _engines(),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (problem != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      problem,
                      style: TextStyle(color: t.colorScheme.error),
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: prism.TextButton(
                    onPressed: _saving || busy ? null : _save,
                    style: prism.ButtonStyle.from(
                      foregroundColor: prismSchemeOf(context).primary,
                      backgroundColor: Colors.transparent,
                      backgroundBuilder: prism.LiquidGlass.buttonBackground(
                        (_) => glassControl(prismSchemeOf(context)),
                      ),
                      minimumSize: const Size(0, 52),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                    ),
                    child: _saving
                        ? const SizedBox.square(
                            dimension: 22,
                            child: prism.ActivityIndicator(),
                          )
                        : Text(tr('添加节点')),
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

/// A prism text field with its label kept above it: prism's [InputDecoration]
/// has no floating label, and this form is dense enough that a label which
/// disappears once the field has text would lose the field's meaning.
class _LabeledTextField extends StatefulWidget {
  const _LabeledTextField({
    super.key,
    required this.label,
    required this.initialValue,
    this.hint,
    this.obscureText = false,
    this.keyboardType,
    this.minLines = 1,
    this.maxLines = 1,
    this.style,
    this.autocorrect = true,
    this.suffixIcon,
    this.onChanged,
  });

  final String label;
  final String initialValue;
  final String? hint;
  final bool obscureText;
  final TextInputType? keyboardType;
  final int minLines;
  final int maxLines;
  final TextStyle? style;
  final bool autocorrect;
  final Widget? suffixIcon;
  final ValueChanged<String>? onChanged;

  @override
  State<_LabeledTextField> createState() => _LabeledTextFieldState();
}

class _LabeledTextFieldState extends State<_LabeledTextField> {
  // One controller per field; the parent keys this widget by protocol and
  // generation, so a changed key rebuilds it with the new initial value.
  late final _ctl = TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 4),
          child: Text(
            widget.label,
            style: prism.AppTextStyle.footnote
                .of(context)
                .copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
        ),
        prism.TextField(
          controller: _ctl,
          obscureText: widget.obscureText,
          keyboardType: widget.keyboardType,
          minLines: widget.minLines,
          maxLines: widget.maxLines,
          style: widget.style,
          autocorrect: widget.autocorrect,
          decoration: prism.InputDecoration(
            filled: true,
            fillColor: prismSchemeOf(context).surfaceContainerHigh
                .withValues(alpha: .55),
            enabledBorder: prism.AppShape.input.copyWith(
              borderSide: BorderSide(
                color: prismSchemeOf(context).outlineVariant
                    .withValues(alpha: .45),
                width: .7,
              ),
            ),
            focusedBorder: prism.AppShape.input.copyWith(
              borderSide: BorderSide(
                color: prismSchemeOf(context).primary,
                width: 1.2,
              ),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            hintText: widget.hint,
            suffixIcon: widget.suffixIcon,
          ),
          onChanged: widget.onChanged,
        ),
      ],
    );
  }
}
