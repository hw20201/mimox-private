import 'dart:convert';

/// Deterministic YAML emitter (SPEC §3.1 ⑥: same input → byte-identical
/// output). Maps keep insertion order; callers build them in a fixed order.
/// Strings are quoted whenever a plain scalar could be misread.
String toYaml(Object? value) {
  final b = StringBuffer();
  _write(b, value, 0, inSeq: false);
  final s = b.toString();
  return s.endsWith('\n') ? s : '$s\n';
}

void _write(StringBuffer b, Object? v, int indent, {required bool inSeq}) {
  final pad = '  ' * indent;
  if (v is Map) {
    if (v.isEmpty) {
      b.writeln('{}');
      return;
    }
    var first = true;
    for (final e in v.entries) {
      // In a sequence item the first key shares the "- " line.
      if (!(inSeq && first)) b.write(pad);
      first = false;
      b.write('${_key(e.key.toString())}:');
      _writeChild(b, e.value, indent);
    }
    return;
  }
  if (v is List) {
    if (v.isEmpty) {
      b.writeln('[]');
      return;
    }
    for (final item in v) {
      b.write('$pad-');
      if (item is Map && item.isNotEmpty) {
        b.write(' ');
        _write(b, item, indent + 1, inSeq: true);
      } else if (item is List && item.isNotEmpty) {
        b.writeln();
        _write(b, item, indent + 1, inSeq: false);
      } else {
        b.writeln(' ${_scalar(item, emptyCollections: true)}');
      }
    }
    return;
  }
  b.writeln(_scalar(v, emptyCollections: true));
}

void _writeChild(StringBuffer b, Object? v, int indent) {
  if (v is Map && v.isNotEmpty) {
    b.writeln();
    _write(b, v, indent + 1, inSeq: false);
  } else if (v is List && v.isNotEmpty) {
    // Short scalar lists read better inline (e.g. alpn: [h2, http/1.1]).
    if (v.every((e) => e is! Map && e is! List) && v.length <= 8) {
      b.writeln(' [${v.map((e) => _scalar(e, emptyCollections: false, inFlow: true)).join(', ')}]');
    } else {
      b.writeln();
      _write(b, v, indent + 1, inSeq: false);
    }
  } else {
    b.writeln(' ${_scalar(v, emptyCollections: true)}');
  }
}

final _plainKey = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_\-./]*$');
final _plainValue = RegExp(r'^[A-Za-z0-9_/][A-Za-z0-9_\-./:@+=]*$');
final _ambiguous = RegExp(
  r'^(true|false|yes|no|on|off|y|n|null|~|[-+]?(\d[\d_]*)?(\.\d*)?([eE][-+]?\d+)?|0x[0-9a-fA-F]+|0o[0-7]+|[-+]?\.(inf|Inf|INF)|\.(nan|NaN|NAN))$',
  caseSensitive: false,
);

String _key(String k) => _plainKey.hasMatch(k) && !_ambiguous.hasMatch(k) ? k : jsonEncode(k);

String _scalar(Object? v, {required bool emptyCollections, bool inFlow = false}) {
  if (v == null) return 'null';
  if (v is bool || v is num) return v.toString();
  if (v is Map) return '{}';
  if (v is List) return '[]';
  final s = v.toString();
  final flowUnsafe = inFlow && (s.contains(',') || s.contains('[') || s.contains(']'));
  if (s.isNotEmpty && _plainValue.hasMatch(s) && !_ambiguous.hasMatch(s) && !flowUnsafe && !s.contains(': ') && !s.endsWith(':')) {
    return s;
  }
  // JSON string syntax is valid YAML double-quoted scalar syntax.
  return jsonEncode(s);
}
