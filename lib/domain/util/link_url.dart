/// A deliberately forgiving URL splitter for proxy share links.
///
/// `Uri.parse` is too strict for real-world links (unencoded passwords,
/// Chinese names in the fragment) and `Uri.queryParameters` turns `+` into a
/// space, which corrupts base64 values. This keeps raw pieces and decodes
/// percent-escapes only.
class LinkUrl {
  LinkUrl._(this.scheme, this.userInfo, this.host, this.port, this.path, this.query, this.fragment);

  final String scheme;

  /// Decoded user-info (everything before the last '@'), or '' if absent.
  final String userInfo;
  final String host;
  final int? port;
  final String path;

  /// Query parameters, percent-decoded; '+' is kept literally.
  final Map<String, String> query;

  /// Decoded fragment (the node name), or ''.
  final String fragment;

  /// The user-info split on the first ':' (for user:password forms).
  String get user {
    final i = userInfo.indexOf(':');
    return i < 0 ? userInfo : userInfo.substring(0, i);
  }

  String? get password {
    final i = userInfo.indexOf(':');
    return i < 0 ? null : userInfo.substring(i + 1);
  }

  static LinkUrl parse(String input) {
    var s = input.trim();
    final schemeEnd = s.indexOf('://');
    if (schemeEnd <= 0) throw const FormatException('missing scheme');
    final scheme = s.substring(0, schemeEnd).toLowerCase();
    s = s.substring(schemeEnd + 3);

    var fragment = '';
    final hash = s.indexOf('#');
    if (hash >= 0) {
      fragment = pctDecode(s.substring(hash + 1));
      s = s.substring(0, hash);
    }

    var queryStr = '';
    final q = s.indexOf('?');
    if (q >= 0) {
      queryStr = s.substring(q + 1);
      s = s.substring(0, q);
    }

    var path = '';
    // The authority ends at the first '/' after the last '@' (passwords may contain '/').
    final at = s.lastIndexOf('@');
    final slash = s.indexOf('/', at < 0 ? 0 : at);
    if (slash >= 0) {
      path = pctDecode(s.substring(slash));
      s = s.substring(0, slash);
    }

    var userInfo = '';
    var hostPort = s;
    final at2 = s.lastIndexOf('@');
    if (at2 >= 0) {
      userInfo = pctDecode(s.substring(0, at2));
      hostPort = s.substring(at2 + 1);
    }

    String host;
    int? port;
    if (hostPort.startsWith('[')) {
      final close = hostPort.indexOf(']');
      if (close < 0) throw const FormatException('bad IPv6 host');
      host = hostPort.substring(1, close);
      final rest = hostPort.substring(close + 1);
      if (rest.startsWith(':')) port = _port(rest.substring(1));
    } else {
      final colon = hostPort.lastIndexOf(':');
      if (colon >= 0) {
        host = hostPort.substring(0, colon);
        port = _port(hostPort.substring(colon + 1));
      } else {
        host = hostPort;
      }
    }

    return LinkUrl._(scheme, userInfo, host, port, path, parseQuery(queryStr), fragment);
  }

  static int? _port(String s) {
    if (s.isEmpty) return null;
    final p = int.tryParse(s);
    if (p == null || p <= 0 || p > 65535) throw FormatException('bad port "$s"');
    return p;
  }

  static Map<String, String> parseQuery(String s) {
    final out = <String, String>{};
    if (s.isEmpty) return out;
    for (final part in s.split('&')) {
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      final k = pctDecode(eq < 0 ? part : part.substring(0, eq));
      final v = eq < 0 ? '' : pctDecode(part.substring(eq + 1));
      out.putIfAbsent(k, () => v); // first one wins, like Go's Query().Get
    }
    return out;
  }

  /// Percent-decodes; leaves malformed escapes as-is instead of throwing.
  static String pctDecode(String s) {
    if (!s.contains('%')) return s;
    try {
      return Uri.decodeComponent(s);
    } on ArgumentError {
      return s;
    } on FormatException {
      return s;
    }
  }
}

/// Builds a query string with stable key order and RFC 3986 escaping.
String buildQuery(Map<String, String?> params) {
  final parts = <String>[];
  for (final e in params.entries) {
    final v = e.value;
    if (v == null || v.isEmpty) continue;
    parts.add('${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(v)}');
  }
  return parts.join('&');
}

String hostForUrl(String host) => host.contains(':') && !host.startsWith('[') ? '[$host]' : host;
