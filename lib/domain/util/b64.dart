import 'dart:convert';

/// Lenient base64: accepts standard and URL-safe alphabets, missing padding,
/// and embedded whitespace (subscriptions are often wrapped at 76 chars).
/// Returns null when the input is not base64.
List<int>? tryDecodeBase64(String input) {
  var s = input.replaceAll(RegExp(r'\s'), '');
  if (s.isEmpty) return null;
  s = s.replaceAll('-', '+').replaceAll('_', '/');
  if (!RegExp(r'^[A-Za-z0-9+/]*={0,2}$').hasMatch(s)) return null;
  s = s.replaceAll('=', '');
  final rem = s.length % 4;
  if (rem == 1) return null;
  if (rem > 0) s = s.padRight(s.length + (4 - rem), '=');
  try {
    return base64.decode(s);
  } on FormatException {
    return null;
  }
}

/// Lenient base64 → UTF-8 text, or null.
String? tryDecodeBase64Text(String input) {
  final bytes = tryDecodeBase64(input);
  if (bytes == null) return null;
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return null;
  }
}

String encodeBase64UrlNoPad(String text) => base64Url.encode(utf8.encode(text)).replaceAll('=', '');
