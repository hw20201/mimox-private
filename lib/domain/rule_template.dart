import 'generator.dart';
import 'member_ref.dart';
import 'subscription_nodes.dart';

/// 应用内置规则；订阅使用单一地图出口，本地配置可显式选择其他模板。
enum RuleTemplate { map, bypassCn, fine, global }

/// The library uses app-managed routing; legacy local-rule borrowing remains
/// an explicit advanced customization. Resolve old backups without rewriting
/// their stored source or deleting group mappings.
String libraryRuleSource(String? storedSource, {bool solo = false}) =>
    !solo && (storedSource?.startsWith('borrow:') ?? false)
    ? storedSource!
    : 'template:map';

class TemplateOutput {
  const TemplateOutput(
    this.groups,
    this.rules,
    this.ruleProviders, {
    this.extra = const {},
  });
  final Map<String, Object?> extra;
  final List<GenGroup> groups;
  final List<String> rules;
  final Map<String, Map<String, Object?>> ruleProviders;
}

const mainGroup = '节点选择';
const autoGroup = '自动选择';
const fallbackGroup = '故障转移';
const aiGroup = 'AI 服务';
const googleGroup = '谷歌服务';
const mediaGroup = '国际流媒体';
const telegramGroup = '电报消息';
const directGroup = '国内直连';

/// DustinWin/ruleset_geodata (mihomo-ruleset branch, updated daily, ~20 MB repo
/// well under jsDelivr's 150 MB cap). Binary `.mrs` keeps memory usage minimal.
const _dustinWinBase =
    'https://fastly.jsdelivr.net/gh/DustinWin/ruleset_geodata@mihomo-ruleset';

Map<String, Object?> _dwProvider(String name, {required bool ip}) => {
  'type': 'http',
  'behavior': ip ? 'ipcidr' : 'domain',
  'format': 'mrs',
  'url': '$_dustinWinBase/$name.mrs',
  'path': './ruleset/dw-$name.mrs',
  'interval': 86400,
};

RuleTemplate parseRuleTemplate(String? ruleSource) => switch (ruleSource) {
  'template:map' => RuleTemplate.map,
  'template:global' => RuleTemplate.global,
  'template:fine' => RuleTemplate.fine,
  _ => RuleTemplate.bypassCn,
};

TemplateOutput buildTemplate(
  RuleTemplate t,
  List<GenNode> nodes, {
  String testUrl = 'https://www.gstatic.com/generate_204',
  bool ipv6 = true,
  List<String> proxyProviders = const [],
}) {
  // Stale nodes stay selectable by hand but never join automatic groups (SPEC §3.5).
  final all = [for (final n in nodes) NodeRef(n.id)];
  final live = [
    for (final n in nodes)
      if (!n.stale) NodeRef(n.id),
  ];
  final hasAuto = live.isNotEmpty;

  final baseGroups = <GenGroup>[
    GenGroup(
      name: mainGroup,
      spec: const {'type': 'select'},
      members: [
        if (hasAuto) const GroupRef(autoGroup),
        if (hasAuto) const GroupRef(fallbackGroup),
        ...all,
        const BuiltinRef('DIRECT'),
      ],
    ),
    if (hasAuto)
      GenGroup(
        name: autoGroup,
        spec: {
          'type': 'url-test',
          'url': testUrl,
          'interval': 300,
          'tolerance': 50,
          'lazy': true,
        },
        members: live,
      ),
    if (hasAuto)
      GenGroup(
        name: fallbackGroup,
        spec: {'type': 'fallback', 'url': testUrl, 'interval': 300},
        members: live,
      ),
  ];

  switch (t) {
    case RuleTemplate.map:
      // 规则顺序参考 MyClash / myProxyRules；使用随包 GeoSite/GeoIP，无需先下载规则集。
      // 私网优先，具体海外服务先于国内兜底，所有代理规则只指向地图出口。
      return TemplateOutput(
        [
          GenGroup(
            name: mainGroup,
            spec: {
              'type': 'select',
              if (proxyProviders.isNotEmpty) 'use': proxyProviders,
              if (proxyProviders.isNotEmpty)
                'exclude-filter': '(?i)$subscriptionInfoPattern',
            },
            members: all,
          ),
        ],
        const [
          'GEOSITE,private,DIRECT',
          'GEOIP,private,DIRECT,no-resolve',
          'GEOSITE,category-ads-all,REJECT',
          'DOMAIN-SUFFIX,google.cn,$mainGroup',
          'DOMAIN-SUFFIX,g.cn,$mainGroup',
          'DOMAIN-SUFFIX,googleapis.cn,$mainGroup',
          'DOMAIN-SUFFIX,xn--ngstr-lra8j.com,$mainGroup',
          'GEOSITE,google,$mainGroup',
          'GEOSITE,category-ai-!cn,$mainGroup',
          'GEOSITE,github,$mainGroup',
          'GEOSITE,telegram,$mainGroup',
          'GEOSITE,youtube,$mainGroup',
          'GEOSITE,netflix,$mainGroup',
          'GEOSITE,spotify,$mainGroup',
          'GEOSITE,tiktok,$mainGroup',
          'GEOSITE,twitter,$mainGroup',
          'GEOSITE,facebook,$mainGroup',
          'GEOSITE,apple@cn,DIRECT',
          'GEOSITE,microsoft@cn,DIRECT',
          'GEOSITE,category-games@cn,DIRECT',
          'GEOSITE,category-game-platforms-download@cn,DIRECT',
          'GEOSITE,nvidia@cn,DIRECT',
          'GEOSITE,synology,DIRECT',
          'DOMAIN,fsend.cn,DIRECT',
          'DOMAIN,international-gfe.download.nvidia.com,DIRECT',
          'DOMAIN-SUFFIX,ctaiot.com,DIRECT',
          'GEOSITE,geolocation-!cn,$mainGroup',
          'GEOSITE,cn,DIRECT',
          'GEOIP,cn,DIRECT,no-resolve',
          'MATCH,$mainGroup',
        ],
        const {},
        extra: {
          'dns': mapDns(ipv6: ipv6),
          'hosts': const {
            'dns.alidns.com': ['223.5.5.5', '223.6.6.6'],
            'doh.pub': ['1.12.12.12', '120.53.53.53'],
            'cloudflare-dns.com': ['1.1.1.1', '1.0.0.1'],
            'dns.google': ['8.8.8.8', '8.8.4.4'],
            'services.googleapis.cn': 'services.googleapis.com',
          },
        },
      );
    case RuleTemplate.global:
      return TemplateOutput(baseGroups, const ['MATCH,$mainGroup'], const {});
    case RuleTemplate.bypassCn:
      // Template 1: Offline built-in MetaCubeX GeoSite.dat + geoip.metadb
      // (zero external CDN dependency; GEOSITE,google covers Google Translate,
      // google.cn, googleapis.cn, and Play Store APK download CDNs).
      return TemplateOutput(baseGroups, const [
        'GEOSITE,private,DIRECT',
        'GEOIP,private,DIRECT,no-resolve',
        'DOMAIN-SUFFIX,google.cn,$mainGroup',
        'DOMAIN-SUFFIX,g.cn,$mainGroup',
        'GEOSITE,google,$mainGroup',
        'GEOSITE,geolocation-!cn,$mainGroup',
        'GEOSITE,cn,DIRECT',
        'GEOIP,cn,DIRECT',
        'MATCH,$mainGroup',
      ], const {});
    case RuleTemplate.fine:
      // Template 2: Fine-grained DustinWin `.mrs` rulesets with dedicated
      // AI, Google, Media, Telegram, and Direct policy groups.
      List<MemberRef> subGroupMembers() => [
        const GroupRef(mainGroup),
        if (hasAuto) const GroupRef(autoGroup),
        if (hasAuto) const GroupRef(fallbackGroup),
        ...all,
        const BuiltinRef('DIRECT'),
      ];
      final groups = <GenGroup>[
        ...baseGroups,
        GenGroup(
          name: aiGroup,
          spec: const {'type': 'select'},
          members: subGroupMembers(),
        ),
        GenGroup(
          name: googleGroup,
          spec: const {'type': 'select'},
          members: subGroupMembers(),
        ),
        GenGroup(
          name: mediaGroup,
          spec: const {'type': 'select'},
          members: subGroupMembers(),
        ),
        GenGroup(
          name: telegramGroup,
          spec: const {'type': 'select'},
          members: subGroupMembers(),
        ),
        const GenGroup(
          name: directGroup,
          spec: {'type': 'select'},
          members: [BuiltinRef('DIRECT'), GroupRef(mainGroup)],
        ),
      ];
      return TemplateOutput(
        groups,
        const [
          'RULE-SET,dw_private,DIRECT',
          'RULE-SET,dw_privateip,DIRECT,no-resolve',
          'RULE-SET,dw_ai,$aiGroup',
          'DOMAIN-SUFFIX,google.cn,$googleGroup',
          'DOMAIN-SUFFIX,g.cn,$googleGroup',
          'DOMAIN-SUFFIX,googleapis.cn,$googleGroup',
          'DOMAIN-SUFFIX,xn--ngstr-lra8j.com,$googleGroup',
          'GEOSITE,google,$googleGroup',
          'RULE-SET,dw_media,$mediaGroup',
          'RULE-SET,dw_mediaip,$mediaGroup,no-resolve',
          'RULE-SET,dw_telegramip,$telegramGroup,no-resolve',
          'RULE-SET,dw_proxy,$mainGroup',
          'RULE-SET,dw_cn,$directGroup',
          'RULE-SET,dw_cnip,$directGroup',
          'MATCH,$mainGroup',
        ],
        {
          'dw_private': _dwProvider('private', ip: false),
          'dw_privateip': _dwProvider('privateip', ip: true),
          'dw_ai': _dwProvider('ai', ip: false),
          'dw_media': _dwProvider('media', ip: false),
          'dw_mediaip': _dwProvider('mediaip', ip: true),
          'dw_telegramip': _dwProvider('telegramip', ip: true),
          'dw_proxy': _dwProvider('proxy', ip: false),
          'dw_cn': _dwProvider('cn', ip: false),
          'dw_cnip': _dwProvider('cnip', ip: true),
        },
      );
  }
}

/// 节点启动解析走直连，海外业务 DNS 明确经过地图出口，避免解析出口自身时循环。
Map<String, Object?> mapDns({bool ipv6 = true}) {
  const direct = [
    'https://223.5.5.5/dns-query#DIRECT',
    'https://1.12.12.12/dns-query#DIRECT',
  ];
  const proxy = [
    'https://1.1.1.1/dns-query#$mainGroup',
    'https://8.8.8.8/dns-query#$mainGroup',
  ];
  final defaults = defaultDns(ipv6: ipv6);
  return {
    'enable': true,
    'ipv6': ipv6,
    'use-hosts': true,
    'use-system-hosts': true,
    'enhanced-mode': 'fake-ip',
    'fake-ip-range': '198.18.0.1/16',
    'fake-ip-filter-mode': 'rule',
    'fake-ip-filter': [
      'GEOSITE,category-ai-!cn,fake-ip',
      'GEOSITE,github,fake-ip',
      'GEOSITE,geolocation-!cn,fake-ip',
      ...(defaults['fake-ip-filter'] as List),
    ],
    'respect-rules': false,
    'prefer-h3': false,
    'default-nameserver': ['223.5.5.5', '119.29.29.29', 'system'],
    'proxy-server-nameserver': ['system', ...direct],
    'direct-nameserver': direct,
    'nameserver': proxy,
    'nameserver-policy': {
      'geosite:private': ['system'],
      'geosite:google,category-ai-!cn,github,geolocation-!cn': proxy,
      'geosite:cn': direct,
    },
  };
}
