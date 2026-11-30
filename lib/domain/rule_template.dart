import 'generator.dart';
import 'member_ref.dart';

/// Built-in rule templates for pure-node sources (SPEC §3.8): the node
/// library, Base64 subscriptions. Full Clash configs keep their own rules.
enum RuleTemplate { bypassCn, fine, global }

class TemplateOutput {
  const TemplateOutput(this.groups, this.rules, this.ruleProviders);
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
const _dustinWinBase = 'https://fastly.jsdelivr.net/gh/DustinWin/ruleset_geodata@mihomo-ruleset';

Map<String, Object?> _dwProvider(String name, {required bool ip}) => {
      'type': 'http',
      'behavior': ip ? 'ipcidr' : 'domain',
      'format': 'mrs',
      'url': '$_dustinWinBase/$name.mrs',
      'path': './ruleset/dw-$name.mrs',
      'interval': 86400,
    };

RuleTemplate parseRuleTemplate(String? ruleSource) => switch (ruleSource) {
      'template:global' => RuleTemplate.global,
      'template:fine' => RuleTemplate.fine,
      _ => RuleTemplate.bypassCn,
    };

TemplateOutput buildTemplate(RuleTemplate t, List<GenNode> nodes, {String testUrl = 'https://www.gstatic.com/generate_204'}) {
  // Stale nodes stay selectable by hand but never join automatic groups (SPEC §3.5).
  final all = [for (final n in nodes) NodeRef(n.id)];
  final live = [for (final n in nodes) if (!n.stale) NodeRef(n.id)];
  final hasAuto = live.isNotEmpty;

  final baseGroups = <GenGroup>[
    GenGroup(name: mainGroup, spec: const {'type': 'select'}, members: [
      if (hasAuto) const GroupRef(autoGroup),
      if (hasAuto) const GroupRef(fallbackGroup),
      ...all,
      const BuiltinRef('DIRECT'),
    ]),
    if (hasAuto)
      GenGroup(
        name: autoGroup,
        spec: {'type': 'url-test', 'url': testUrl, 'interval': 300, 'tolerance': 50, 'lazy': true},
        members: live,
      ),
    if (hasAuto)
      GenGroup(name: fallbackGroup, spec: {'type': 'fallback', 'url': testUrl, 'interval': 300}, members: live),
  ];

  switch (t) {
    case RuleTemplate.global:
      return TemplateOutput(baseGroups, const ['MATCH,$mainGroup'], const {});
    case RuleTemplate.bypassCn:
      // Template 1: Offline built-in MetaCubeX GeoSite.dat + geoip.metadb
      // (zero external CDN dependency; GEOSITE,google covers Google Translate,
      // google.cn, googleapis.cn, and Play Store APK download CDNs).
      return TemplateOutput(
        baseGroups,
        const [
          'GEOSITE,private,DIRECT',
          'GEOIP,private,DIRECT,no-resolve',
          'DOMAIN-SUFFIX,google.cn,$mainGroup',
          'DOMAIN-SUFFIX,g.cn,$mainGroup',
          'GEOSITE,google,$mainGroup',
          'GEOSITE,geolocation-!cn,$mainGroup',
          'GEOSITE,cn,DIRECT',
          'GEOIP,cn,DIRECT',
          'MATCH,$mainGroup',
        ],
        const {},
      );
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
        GenGroup(name: aiGroup, spec: const {'type': 'select'}, members: subGroupMembers()),
        GenGroup(name: googleGroup, spec: const {'type': 'select'}, members: subGroupMembers()),
        GenGroup(name: mediaGroup, spec: const {'type': 'select'}, members: subGroupMembers()),
        GenGroup(name: telegramGroup, spec: const {'type': 'select'}, members: subGroupMembers()),
        const GenGroup(name: directGroup, spec: {'type': 'select'}, members: [BuiltinRef('DIRECT'), GroupRef(mainGroup)]),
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
