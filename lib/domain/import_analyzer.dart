import 'dart:convert';

import 'clash_profile.dart';
import 'deep_link.dart';
import 'openvpn.dart';
import 'share_link.dart';
import 'singbox.dart';
import 'util/b64.dart';
import 'util/link_url.dart';
import 'wireguard_conf.dart';
import 'xray.dart';
import '../l10n/l10n.dart';

/// What one line (or the whole input) turned out to be (SPEC §4.1).
enum ImportKind {
  /// A subscription URL; nothing has been downloaded yet.
  subscriptionUrl,

  /// A single node parsed from a share link.
  node,

  /// An http(s) URL that could be either an HTTP proxy or a subscription.
  /// The preview must ask the user before any network request.
  ambiguousUrl,

  /// The whole input is a Clash / mihomo YAML config.
  clashYaml,

  /// The whole input is an Xray config; its proxy outbounds become nodes
  /// (SPEC F-IMP-6, §3.10).
  xrayJson,

  /// The whole input is a sing-box JSON config; its proxy outbounds become
  /// nodes (SPEC F-IMP-4).
  singboxJson,

  /// Recognised but not supported in this version.
  unsupported,

  /// Not recognised, or a share link that failed to parse.
  invalid,
}

class ImportItem {
  ImportItem({
    required this.line,
    required this.raw,
    required this.kind,
    this.node,
    this.profile,
    this.error,
    this.xray,
    this.xrayOnly = false,
    this.xrayJson,
    this.singboxJson,
    String? source,
  }) : source = source ?? raw;

  /// The Xray outbound for a node (SPEC §3.10: both specs are tried).
  final XrayOutbound? xray;

  /// mihomo cannot run this node; [node] is only a summary for display.
  final bool xrayOnly;

  /// For [ImportKind.xrayJson].
  final XrayJsonImport? xrayJson;

  /// For [ImportKind.singboxJson].
  final SingboxJsonImport? singboxJson;

  /// 1-based line number in the input (0 for whole-document items).
  final int line;

  /// Redacted original text for display (SPEC §4.1 ④).
  final String raw;

  /// The original, unredacted text. Never shown or logged; only used to act
  /// on the item (e.g. download a subscription the user confirmed).
  final String source;
  final ImportKind kind;
  final ProxyMap? node;
  final ClashProfile? profile;
  final String? error;
}

/// Classifies pasted / scanned text without touching the network.
///
/// Order (SPEC §4.1): whole-document YAML → whole-document JSON → per line,
/// with a single base64 unwrap when the whole input is base64.
List<ImportItem> analyzeImport(String input, {bool nodesOnly = false}) {
  final text = input.trim();
  if (text.isEmpty) return const [];

  // ① Whole document: Clash YAML (only if it really is a mapping with proxies).
  if (text.contains('\n') || text.startsWith('proxies:')) {
    final m = tryLoadYamlMap(text);
    if (m != null && looksLikeClash(m)) {
      try {
        return [ImportItem(line: 0, raw: 'Clash YAML', kind: ImportKind.clashYaml, profile: clashProfileFromMap(m, nodesOnly: nodesOnly))];
      } on FormatException catch (e) {
        return [ImportItem(line: 0, raw: 'Clash YAML', kind: ImportKind.invalid, error: e.message)];
      }
    }
  }

  // ② Whole document: JSON with outbounds (Xray, SPEC F-IMP-6 / sing-box).
  if (text.startsWith('{')) {
    try {
      final j = jsonDecode(text);
      if (looksLikeXrayJson(j)) {
        final x = analyzeXrayJson(j as Map);
        if (x.nodes.isEmpty) {
          return [ImportItem(line: 0, raw: 'Xray JSON', kind: ImportKind.invalid, error: tr('这份 Xray 配置里没有可用的代理出站'))];
        }
        return [ImportItem(line: 0, raw: 'Xray JSON', kind: ImportKind.xrayJson, xrayJson: x)];
      }
      if (looksLikeSingboxJson(j)) {
        final sb = analyzeSingboxJson(j as Map);
        if (sb.nodes.isEmpty) {
          return [
            ImportItem(
              line: 0,
              raw: 'sing-box JSON',
              kind: ImportKind.invalid,
              error: sb.warnings.isNotEmpty ? sb.warnings.first : tr('这份 sing-box 配置里没有可用的代理出站'),
            ),
          ];
        }
        return [ImportItem(line: 0, raw: 'sing-box JSON', kind: ImportKind.singboxJson, singboxJson: sb)];
      }
    } on FormatException {
      // fall through to line-by-line
    }
  }

  // ②.5 Whole document: WireGuard / AmneziaWG INI `.conf` (file, paste, or official QR).
  if (looksLikeWireGuardConf(text)) {
    try {
      final node = parseWireGuardConf(text);
      return [
        ImportItem(
          line: 0,
          raw: 'WireGuard .conf',
          kind: ImportKind.node,
          node: node,
          source: text,
        ),
      ];
    } on FormatException catch (e) {
      return [
        ImportItem(
          line: 0,
          raw: 'WireGuard .conf',
          kind: ImportKind.invalid,
          error: e.message,
        ),
      ];
    }
  }

  // ②.6 Whole document: OpenVPN `.ovpn` client profile.
  if (looksLikeOvpn(text)) {
    try {
      final node = parseOvpn(text);
      return [
        ImportItem(
          line: 0,
          raw: 'OpenVPN .ovpn',
          kind: ImportKind.node,
          node: node,
          source: text,
        ),
      ];
    } on FormatException catch (e) {
      return [
        ImportItem(
          line: 0,
          raw: 'OpenVPN .ovpn',
          kind: ImportKind.invalid,
          error: e.message,
        ),
      ];
    }
  }

  // ③ Whole input is base64 (typical v2rayN subscription body): unwrap once.
  if (!text.contains('://')) {
    final decoded = tryDecodeBase64Text(text);
    if (decoded != null && decoded.contains('://')) {
      return _lines(decoded);
    }
  }

  return _lines(text);
}

List<ImportItem> _lines(String text) {
  final out = <ImportItem>[];
  final lines = const LineSplitter().convert(text);
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) continue;
    out.add(classifyLine(line, i + 1));
  }
  return out;
}

/// Classifies a single line.
ImportItem classifyLine(String line, int lineNo) {
  final schemeEnd = line.indexOf('://');
  if (schemeEnd <= 0) {
    return ImportItem(line: lineNo, raw: redact(line), kind: ImportKind.invalid, error: tr('无法识别的内容'));
  }
  final scheme = line.substring(0, schemeEnd).toLowerCase();

  if (scheme == 'clash' || scheme == 'mimox') {
    final dl = parseDeepLink(line);
    if (dl != null && !dl.text.contains('\n')) {
      return classifyLine(dl.text, lineNo);
    }
  }

  if (scheme == 'http' || scheme == 'https') {
    switch (_httpIntent(line)) {
      case _HttpIntent.subscription:
        return ImportItem(line: lineNo, raw: redact(line), source: line, kind: ImportKind.subscriptionUrl);
      case _HttpIntent.ambiguous:
        return ImportItem(line: lineNo, raw: redact(line), source: line, kind: ImportKind.ambiguousUrl);
      case _HttpIntent.proxy:
        break; // parse as an HTTP proxy node below
    }
  }

  if (!supportedSchemes.contains(scheme)) {
    final known = const {'ssr', 'hysteria', 'mieru', 'snell', 'juicity'}.contains(scheme);
    return ImportItem(
      line: lineNo,
      raw: redact(line),
      kind: known ? ImportKind.unsupported : ImportKind.invalid,
      error: known ? tr('{0} 链接将在后续版本支持', [scheme]) : tr('不支持的链接类型 {0}://', [scheme]),
    );
  }
  XrayOutbound? xray;
  try {
    xray = xrayOutboundFromLink(line);
  } on FormatException {
    xray = null;
  }
  try {
    return ImportItem(line: lineNo, raw: redact(line), source: line, kind: ImportKind.node, node: parseShareLink(line), xray: xray);
  } on FormatException catch (e) {
    if (xray != null) {
      // mihomo cannot read it, Xray can: an Xray-only node.
      String name = '';
      try {
        name = LinkUrl.parse(line).fragment;
      } on FormatException {
        // keep the summary name
      }
      return ImportItem(
        line: lineNo,
        raw: redact(line),
        source: line,
        kind: ImportKind.node,
        node: xraySummary(xray, name: name.isEmpty ? null : name),
        xray: xray,
        xrayOnly: true,
        error: e.message,
      );
    }
    return ImportItem(line: lineNo, raw: redact(line), kind: ImportKind.invalid, error: e.message);
  }
}

enum _HttpIntent { subscription, proxy, ambiguous }

/// SPEC §4.1: a node needs a `#name`; user-info or a bare host:port is
/// ambiguous; anything with a path or query is a subscription.
_HttpIntent _httpIntent(String line) {
  final hasFragment = line.contains('#');
  final rest = line.substring(line.indexOf('://') + 3).split('#').first;
  final authorityEnd = rest.indexOf(RegExp(r'[/?]'));
  final authority = authorityEnd < 0 ? rest : rest.substring(0, authorityEnd);
  final tail = authorityEnd < 0 ? '' : rest.substring(authorityEnd);
  final hasUserInfo = authority.contains('@');
  final hasPathOrQuery = tail.isNotEmpty && tail != '/';

  if (hasFragment && !hasPathOrQuery) return _HttpIntent.proxy;
  if (hasUserInfo || !hasPathOrQuery) return _HttpIntent.ambiguous;
  return _HttpIntent.subscription;
}

/// Masks secrets for display and error messages (SPEC §4.1 ④): user-info,
/// uuid-/password-/token-like query values, and base64 bodies.
String redact(String s) {
  var out = s;
  // user-info in URLs
  out = out.replaceAllMapped(RegExp(r'(://)([^@/?#\s]+)@'), (m) => '${m[1]}***@');
  // sensitive query or semicolon-separated plugin parameters
  out = out.replaceAllMapped(
    RegExp(r'([?&;](?:token|key|password|pass|pwd|auth|uuid|id|pbk|sid|obfs-password|presharedkey|pre-shared-key|privatekey|private-key|secret|sub|u)=)[^&#;\s]*',
        caseSensitive: false),
    (m) => '${m[1]}***',
  );
  // vmess://<base64 json> (even embedded or multi-line)
  out = out.replaceAllMapped(RegExp(r'(vmess://)[^\s#]+', caseSensitive: false), (m) => '${m[1]}***');
  // legacy ss://<base64> (no @)
  out = out.replaceAllMapped(RegExp(r'(ss://)([^@/?#\s]+)(?=$|[\s#])', caseSensitive: false), (m) => '${m[1]}***');
  return out;
}
