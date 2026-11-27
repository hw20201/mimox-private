import 'en.dart';

/// UI language (SPEC F-SET-6). Chinese is the source language: every
/// user-visible string is written in Chinese and wrapped in [tr], which looks
/// up the English text when English is on. Placeholders are `{0}`, `{1}`, ...
///
/// A missing English entry falls back to Chinese (test/l10n_test.dart checks
/// that none is missing).
class L10n {
  static bool english = false;
}

String tr(String zh, [List<Object?> args = const []]) {
  var s = L10n.english ? (en[zh] ?? zh) : zh;
  for (var i = 0; i < args.length; i++) {
    s = s.replaceAll('{$i}', '${args[i]}');
  }
  return s;
}
