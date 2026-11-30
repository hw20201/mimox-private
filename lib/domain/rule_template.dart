import 'generator.dart';
import 'member_ref.dart';

/// Built-in rule templates for pure-node sources (SPEC §3.8): the node
/// library, Base64 subscriptions. Full Clash configs keep their own rules.
enum RuleTemplate { bypassCn, global }

class TemplateOutput {
  const TemplateOutput(this.groups, this.rules, this.ruleProviders);
  final List<GenGroup> groups;
  final List<String> rules;
  final Map<String, Map<String, Object?>> ruleProviders;
}

const mainGroup = '节点选择';
const autoGroup = '自动选择';
const fallbackGroup = '故障转移';

/// MetaCubeX/meta-rules-dat (meta branch) via jsDelivr, which is usually
/// reachable without a proxy. ⚠ SPEC §3.8: bundle initial copies in M2.
const _rulesBase = 'https://fastly.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo';

Map<String, Object?> _provider(String kind, String name) => {
      'type': 'http',
      'behavior': kind == 'geoip' ? 'ipcidr' : 'domain',
      'format': 'mrs',
      'url': '$_rulesBase/$kind/$name.mrs',
      'path': './ruleset/$kind-$name.mrs',
      'interval': 86400,
    };

TemplateOutput buildTemplate(RuleTemplate t, List<GenNode> nodes, {String testUrl = 'https://www.gstatic.com/generate_204'}) {
  // Stale nodes stay selectable by hand but never join automatic groups (SPEC §3.5).
  final all = [for (final n in nodes) NodeRef(n.id)];
  final live = [for (final n in nodes) if (!n.stale) NodeRef(n.id)];
  final hasAuto = live.isNotEmpty;

  final groups = <GenGroup>[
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
      return TemplateOutput(groups, const ['MATCH,$mainGroup'], const {});
    case RuleTemplate.bypassCn:
      return TemplateOutput(
        groups,
        const [
          'RULE-SET,private,DIRECT',
          // Google & Play Store APK download CDNs: geosite:cn includes
          // xn--ngstr-lra8j.com / googleapis.cn, which otherwise sends Play
          // Store updates DIRECT to slow/broken mainland endpoints.
          'DOMAIN-SUFFIX,xn--ngstr-lra8j.com,$mainGroup',
          'DOMAIN-SUFFIX,googleapis.cn,$mainGroup',
          'DOMAIN-SUFFIX,googleapis.com,$mainGroup',
          'DOMAIN-SUFFIX,gvt1.com,$mainGroup',
          'DOMAIN-SUFFIX,gvt2.com,$mainGroup',
          'DOMAIN-SUFFIX,gvt3.com,$mainGroup',
          'DOMAIN-SUFFIX,ggpht.com,$mainGroup',
          'DOMAIN-SUFFIX,googleusercontent.com,$mainGroup',
          'DOMAIN-SUFFIX,google.com,$mainGroup',
          'DOMAIN-SUFFIX,gstatic.com,$mainGroup',
          'RULE-SET,geolocation-!cn,$mainGroup',
          'RULE-SET,cn_domain,DIRECT',
          'RULE-SET,private_ip,DIRECT,no-resolve',
          'RULE-SET,cn_ip,DIRECT',
          'MATCH,$mainGroup',
        ],
        {
          'private': _provider('geosite', 'private'),
          'geolocation-!cn': _provider('geosite', 'geolocation-!cn'),
          'cn_domain': _provider('geosite', 'cn'),
          'private_ip': _provider('geoip', 'private'),
          'cn_ip': _provider('geoip', 'cn'),
        },
      );
  }
}
