import 'dart:convert';

/// Subscription response headers (SPEC §5.2).
class SubscriptionInfo {
  const SubscriptionInfo({this.upload, this.download, this.total, this.expire});

  /// Bytes; null means the provider did not say (show "未提供", never 0).
  final int? upload;
  final int? download;
  final int? total;

  /// Unix seconds; null means not provided. 0 is treated as "no expiry".
  final int? expire;

  bool get isEmpty => upload == null && download == null && total == null && expire == null;
}

/// `subscription-userinfo: upload=123; download=456; total=789; expire=1700000000`
SubscriptionInfo? parseUserInfo(String? header) {
  if (header == null || header.trim().isEmpty) return null;
  final values = <String, int>{};
  for (final part in header.split(';')) {
    final eq = part.indexOf('=');
    if (eq < 0) continue;
    final k = part.substring(0, eq).trim().toLowerCase();
    final v = num.tryParse(part.substring(eq + 1).trim());
    if (v != null && v.isFinite) values[k] = v.toInt();
  }
  final info = SubscriptionInfo(
    upload: values['upload'],
    download: values['download'],
    total: values['total'],
    expire: values['expire'],
  );
  return info.isEmpty ? null : info;
}

/// `profile-update-interval: 24` (hours)
int? parseUpdateIntervalHours(String? header) {
  final v = int.tryParse(header?.trim() ?? '');
  return v != null && v > 0 ? v : null;
}

/// `content-disposition: attachment; filename*=UTF-8''%E6%9C%BA%E5%9C%BA` or `filename="x.yaml"`
String? parseFileName(String? header) {
  if (header == null) return null;
  final star = RegExp(r"filename\*\s*=\s*([^']*)''([^;]+)", caseSensitive: false).firstMatch(header);
  String? name;
  if (star != null) {
    try {
      name = Uri.decodeComponent(star.group(2)!.trim());
    } on ArgumentError {
      name = star.group(2)!.trim();
    }
  } else {
    final plain = RegExp(r'filename\s*=\s*"?([^";]+)"?', caseSensitive: false).firstMatch(header);
    name = plain?.group(1)?.trim();
  }
  if (name == null || name.isEmpty) return null;
  return name.replaceFirst(RegExp(r'\.(ya?ml|txt|json|conf)$', caseSensitive: false), '');
}

/// `profile-title: base64:5py65Zy6` or a plain title (used by several panels).
String? parseProfileTitle(String? header) {
  if (header == null || header.trim().isEmpty) return null;
  var v = header.trim();
  if (v.toLowerCase().startsWith('base64:')) {
    try {
      v = utf8.decode(base64.decode(base64.normalize(v.substring(7).trim())));
    } catch (_) {
      return null;
    }
  }
  v = v.trim();
  return v.isEmpty ? null : v;
}

/// A readable default name when the server sends none: the registrable
/// part of the host ("209bc2….yukihasu.vip" → "yukihasu").
String subscriptionNameFromUrl(String url) {
  final host = Uri.tryParse(url.trim())?.host ?? '';
  if (host.isEmpty) return '订阅';
  if (RegExp(r'^[\d.:\[\]]+$').hasMatch(host)) return host; // IP address
  final labels = host.split('.').where((l) => l.isNotEmpty).toList();
  if (labels.length < 2) return host;
  var i = labels.length - 2;
  // co.uk, com.hk, net.cn …
  const second = {'com', 'net', 'org', 'co', 'edu', 'gov', 'ac'};
  if (i > 0 && labels.last.length == 2 && second.contains(labels[i])) i--;
  return labels[i];
}
