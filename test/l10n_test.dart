import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/l10n/en.dart';
import 'package:mimox/l10n/l10n.dart';

/// F-SET-6: every string wrapped in tr(...) has an English entry, no entry
/// is left over, and placeholders match.
void main() {
  // Whitespace may follow `tr(` when the formatter breaks a long call.
  final call = RegExp(r"\btr\(\s*r?'((?:[^'\\]|\\.)*)'");
  final cjk = RegExp(r'[一-鿿]');

  /// Source escapes → runtime string (the map keys are runtime strings).
  String unescape(String s) => s.replaceAllMapped(RegExp(r"\\(.)"), (m) => switch (m[1]) {
        'n' => '\n',
        't' => '\t',
        _ => m[1]!,
      });

  final used = <String>{};
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.dart') || f.path.contains('l10n')) continue;
    for (final m in call.allMatches(f.readAsStringSync())) {
      used.add(unescape(m[1]!));
    }
  }

  test('every tr() string has an English translation', () {
    final missing = used.where((k) => !en.containsKey(k)).toList();
    expect(missing, isEmpty, reason: missing.join('\n'));
  });

  test('no stale English entries', () {
    final stale = en.keys.where((k) => !used.contains(k)).toList();
    expect(stale, isEmpty, reason: stale.join('\n'));
  });

  test('placeholders match and English has no Chinese left', () {
    final ph = RegExp(r'\{\d\}');
    for (final e in en.entries) {
      expect({...ph.allMatches(e.value).map((m) => m[0])}, {...ph.allMatches(e.key).map((m) => m[0])}, reason: e.key);
      if (e.key != '中文') {
        // Template group names (节点选择) are config content and stay as they are.
        final rest = e.value.replaceAll('节点选择', '');
        expect(cjk.hasMatch(rest), isFalse, reason: '${e.key} → ${e.value}');
      }
    }
  });

  test('tr switches language and fills placeholders', () {
    expect(tr('规则 #{0}「{1}」的目标「{2}」不存在', [3, 'MATCH,X', 'X']), '规则 #3「MATCH,X」的目标「X」不存在');
    L10n.english = true;
    addTearDown(() => L10n.english = false);
    expect(tr('规则 #{0}「{1}」的目标「{2}」不存在', [3, 'MATCH,X', 'X']), 'Rule #3 "MATCH,X": target "X" does not exist');
    expect(tr('不在表里的字符串'), '不在表里的字符串');
  });
}
