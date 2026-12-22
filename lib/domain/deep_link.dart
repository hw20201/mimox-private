import 'share_link.dart';

/// Parsed payload of an incoming `clash://`, `acra://` or legacy `mimox://` deep link
/// (SPEC F-IMP-7).
///
/// The app only opens the import preview with [text] and never downloads or
/// saves anything before the user confirms.
class DeepLinkImport {
  const DeepLinkImport({required this.text, this.name});

  /// Content handed to the import preview (e.g. a subscription URL or share link).
  final String text;

  /// Optional suggested subscription name (from `&name=`).
  final String? name;
}

/// Parses a `clash://`, `acra://` or legacy `mimox://` URL into an import preview payload, or
/// returns null when the URL is not a supported deep link or carries no
/// importable payload (e.g. a bare supported scheme only activates the window).
DeepLinkImport? parseDeepLink(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final schemeEnd = s.indexOf('://');
  if (schemeEnd <= 0) return null;
  final scheme = s.substring(0, schemeEnd).toLowerCase();
  if (scheme != 'clash' && scheme != 'acra' && scheme != 'mimox') return null;

  final uri = Uri.tryParse(s);
  if (uri == null) return null;

  final unencodedUrl = _extractUnencodedUrl(uri.query);
  final String action;
  var params = const <String, String>{};
  try {
    action = _actionName(uri);
    if (unencodedUrl?.$2 == null) {
      params = uri.queryParameters;
    }
  } on FormatException {
    return null;
  }
  if (scheme == 'clash' && action.isNotEmpty && action != 'install-config') {
    return null;
  }
  if ((scheme == 'acra' || scheme == 'mimox') &&
      action.isNotEmpty &&
      action != 'install-config' &&
      action != 'import') {
    return null;
  }

  final urlParam = (unencodedUrl?.$1 ?? params['url'])?.trim();
  final nameParam = (unencodedUrl?.$2 ?? params['name'])?.trim();
  final name = (nameParam == null || nameParam.isEmpty) ? null : nameParam;

  if (urlParam != null && urlParam.isNotEmpty) {
    if (!_isAllowedUrlPayload(urlParam)) return null;
    return DeepLinkImport(text: urlParam, name: name);
  }

  if (scheme == 'acra' || scheme == 'mimox') {
    final textParam = (params['text'] ?? params['data'])?.trim();
    if (textParam != null && textParam.isNotEmpty) {
      if (_isForbiddenScheme(textParam)) return null;
      return DeepLinkImport(text: textParam, name: name);
    }
  }
  return null;
}

/// Returns true when [arg] looks like a `clash://`, `acra://` or legacy `mimox://` deep link.
bool isDeepLinkUrl(String arg) {
  final s = arg.trim().toLowerCase();
  return s.startsWith('clash://') ||
      s.startsWith('acra://') ||
      s.startsWith('mimox://');
}

String _actionName(Uri uri) {
  final host = uri.host.trim().toLowerCase();
  if (host.isNotEmpty) return host;
  final segs = uri.pathSegments.where((e) => e.trim().isNotEmpty).toList();
  return segs.isEmpty ? '' : segs.first.trim().toLowerCase();
}

/// Some providers emit `clash://install-config?url=https://a.com/sub?token=x&flag=clash`
/// without percent-encoding `&` inside `url=`. Detect a literal `http://` or
/// `https://` after `url=` and preserve its query parameters up to `&name=`.
(String, String?)? _extractUnencodedUrl(String rawQuery) {
  if (rawQuery.isEmpty) return null;
  final m = RegExp(
    r'(?:^|&)url=(https?://)',
    caseSensitive: false,
  ).firstMatch(rawQuery);
  if (m == null) return null;
  final urlStart = m.start + (rawQuery[m.start] == '&' ? 5 : 4);
  var tail = rawQuery.substring(urlStart);
  String? name;
  final nameMatch = RegExp(
    r'&name=([^&]*)(?:&|$)',
    caseSensitive: false,
  ).firstMatch(tail);
  if (nameMatch != null) {
    try {
      name = Uri.decodeQueryComponent(nameMatch.group(1)!);
    } catch (_) {
      name = nameMatch.group(1);
    }
    tail =
        tail.substring(0, nameMatch.start) +
        (nameMatch.end < tail.length
            ? '&${tail.substring(nameMatch.end)}'
            : '');
  }
  return (tail.trim(), name);
}

bool _isAllowedUrlPayload(String s) {
  if (_isForbiddenScheme(s)) return false;
  final idx = s.indexOf('://');
  if (idx <= 0) return false;
  final scheme = s.substring(0, idx).toLowerCase();
  return scheme == 'http' ||
      scheme == 'https' ||
      supportedSchemes.contains(scheme);
}

bool _isForbiddenScheme(String s) {
  final lower = s.trimLeft().toLowerCase();
  return lower.startsWith('file:') ||
      lower.startsWith('javascript:') ||
      lower.startsWith('content:') ||
      lower.startsWith('data:');
}
