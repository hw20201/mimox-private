/// Static structural purity analyzer for JavaScript override scripts (P2-02).
///
/// Replaces bypassable denylist regexes with a real JS tokenizer + fail-closed
/// structural verifier that explicitly distinguishes three outcomes:
/// - [ScriptPurity.provenPure]: statically proven deterministic and free of
///   runtime-bound field access/mutation or dynamic indirection.
/// - [ScriptPurity.violatesPurity]: explicitly references runtime-bound fields,
///   non-deterministic clocks/randomness, or forbidden ambient execution APIs.
/// - [ScriptPurity.unprovable]: contains dynamic indexing, string construction,
///   aliasing, reflection, encoding, or unrecognized constructs whose safety
///   cannot be statically proven; MUST run in `compatBound` mode rather than
///   being misclassified as pure.
enum ScriptPurity {
  provenPure,
  violatesPurity,
  unprovable,
}

class ScriptPurityReport {
  const ScriptPurityReport({
    required this.purity,
    this.reasons = const [],
  });

  final ScriptPurity purity;
  final List<String> reasons;

  bool get isPure => purity == ScriptPurity.provenPure;
}

enum _TokKind {
  ident,
  string,
  templatePlain,
  templateExpr,
  number,
  punct,
  error,
}

class _Tok {
  const _Tok(this.kind, this.value, this.pos);
  final _TokKind kind;
  final String value;
  final int pos;
}

/// Keys owned by runtime bindings / materialization that a pure semantic plan
/// script must never read or mutate.
const _forbiddenKeys = <String>{
  'mixed-port',
  'socks-port',
  'port',
  'redir-port',
  'tproxy-port',
  'authentication',
  'secret',
  'external-controller',
  'external-controller-tls',
  'external-controller-unix',
  'external-controller-pipe',
  'listeners',
  'tunnels',
  'bind-address',
  'x-mimox-xray',
  'x-mimox-select',
  '127.0.0.1',
};

/// Identifiers that explicitly violate purity / determinism / isolation.
const _forbiddenIdents = <String>{
  'eval',
  'Function',
  'Date',
  'process',
  'Deno',
  'Bun',
  'require',
  'import',
  'fetch',
  'XMLHttpRequest',
  'WebSocket',
  'globalThis',
  'window',
  'self',
  'global',
  'Proxy',
  'Reflect',
  'Intl',
  'performance',
  'crypto',
  'setTimeout',
  'setInterval',
  'Buffer',
  'TextDecoder',
  'atob',
  'btoa',
  'unescape',
  'decodeURI',
  'decodeURIComponent',
  'with',
};

/// Property names whose access indicates prototype/metaprogramming indirection
/// or runtime environment / non-determinism.
const _unprovableProps = <String>{
  'constructor',
  '__proto__',
  'prototype',
  '__defineGetter__',
  '__defineSetter__',
  '__lookupGetter__',
  '__lookupSetter__',
  'apply',
  'call',
  'bind',
  'fromCharCode',
  'fromCodePoint',
  'env',
  'random',
  'now',
  'keys',
  'values',
  'entries',
  'getOwnPropertyNames',
  'getOwnPropertySymbols',
  'getOwnPropertyDescriptor',
  'defineProperty',
  'defineProperties',
  'assign',
  'setPrototypeOf',
  'getPrototypeOf',
  'stringify',
  'parse',
};

/// Safe pure methods permitted on arrays/strings/console in `provenPure` scripts.
const _safeMethods = <String>{
  'push',
  'pop',
  'shift',
  'unshift',
  'concat',
  'slice',
  'splice',
  'filter',
  'map',
  'forEach',
  'find',
  'findIndex',
  'some',
  'every',
  'includes',
  'indexOf',
  'lastIndexOf',
  'join',
  'sort',
  'reverse',
  'flat',
  'flatMap',
  'trim',
  'trimStart',
  'trimEnd',
  'startsWith',
  'endsWith',
  'split',
  'replace',
  'replaceAll',
  'toLowerCase',
  'toUpperCase',
  'substring',
  'substr',
  'charAt',
  'match',
  'test',
  'log',
  'warn',
  'info',
  'isArray',
  'floor',
  'ceil',
  'round',
  'min',
  'max',
  'abs',
};

/// Safe top-level identifiers allowed in `provenPure` scripts.
const _safeGlobals = <String>{
  'Array',
  'String',
  'Number',
  'Boolean',
  'Math',
  'RegExp',
  'Set',
  'Map',
  'console',
  'undefined',
  'null',
  'true',
  'false',
  'NaN',
  'Infinity',
  'parseInt',
  'parseFloat',
  'isNaN',
  'isFinite',
};

const _jsKeywords = <String>{
  'function',
  'return',
  'var',
  'let',
  'const',
  'if',
  'else',
  'for',
  'while',
  'do',
  'break',
  'continue',
  'switch',
  'case',
  'default',
  'try',
  'catch',
  'finally',
  'throw',
  'new',
  'typeof',
  'instanceof',
  'in',
  'of',
  'void',
  'delete',
};

/// Analyzes [script] and returns a fail-closed [ScriptPurityReport] (P2-02).
ScriptPurityReport analyzeScriptPurity(String script) {
  final tokens = _tokenize(script);
  final violations = <String>[];
  final unprovable = <String>[];

  if (tokens.isEmpty) {
    return const ScriptPurityReport(purity: ScriptPurity.provenPure);
  }

  // 1. Check lexer errors and balanced delimiters first (fail closed on malformed input).
  final stack = <String>[];
  for (final t in tokens) {
    if (t.kind == _TokKind.error) {
      unprovable.add('lexer error at ${t.pos}: ${t.value}');
      continue;
    }
    if (t.kind == _TokKind.templateExpr) {
      unprovable.add('template literal interpolation at ${t.pos} cannot be statically proven');
    }
    if (t.kind == _TokKind.punct) {
      if (t.value == '(' || t.value == '[' || t.value == '{') {
        stack.add(t.value);
      } else if (t.value == ')' || t.value == ']' || t.value == '}') {
        final expected = t.value == ')' ? '(' : (t.value == ']' ? '[' : '{');
        if (stack.isEmpty || stack.removeLast() != expected) {
          unprovable.add('unbalanced delimiter ${t.value} at ${t.pos}');
        }
      }
    }
  }
  if (stack.isNotEmpty) {
    unprovable.add('unclosed delimiter ${stack.last}');
  }

  // Track declared parameter/local identifiers (to spot ambient/aliased globals).
  final declaredLocals = <String>{};
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    if (t.kind == _TokKind.ident && (t.value == 'var' || t.value == 'let' || t.value == 'const')) {
      if (i + 1 < tokens.length && tokens[i + 1].kind == _TokKind.ident) {
        declaredLocals.add(tokens[i + 1].value);
      }
    }
    if (t.kind == _TokKind.ident && t.value == 'function') {
      var j = i + 1;
      if (j < tokens.length && tokens[j].kind == _TokKind.ident) {
        declaredLocals.add(tokens[j].value);
        j++;
      }
      if (j < tokens.length && tokens[j].kind == _TokKind.punct && tokens[j].value == '(') {
        j++;
        while (j < tokens.length && !(tokens[j].kind == _TokKind.punct && tokens[j].value == ')')) {
          if (tokens[j].kind == _TokKind.ident) {
            declaredLocals.add(tokens[j].value);
          }
          j++;
        }
      }
    }
    // Arrow function single-param or parenthesized params: `x =>` or `(x, y) =>`
    if (t.kind == _TokKind.punct && t.value == '=>') {
      if (i > 0 && tokens[i - 1].kind == _TokKind.ident) {
        declaredLocals.add(tokens[i - 1].value);
      } else if (i > 0 && tokens[i - 1].kind == _TokKind.punct && tokens[i - 1].value == ')') {
        var j = i - 2;
        while (j >= 0 && !(tokens[j].kind == _TokKind.punct && tokens[j].value == '(')) {
          if (tokens[j].kind == _TokKind.ident) declaredLocals.add(tokens[j].value);
          j--;
        }
      }
    }
  }

  // 2. Inspect every token and structural construct.
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    final prev = i > 0 ? tokens[i - 1] : null;
    final next = i + 1 < tokens.length ? tokens[i + 1] : null;

    // 2a. Explicit decoded string checks (catches hex/unicode escapes like '\x6dixed-port')
    if (t.kind == _TokKind.string || t.kind == _TokKind.templatePlain) {
      final lower = t.value.toLowerCase();
      for (final bad in _forbiddenKeys) {
        if (lower == bad || lower.contains('127.0.0.1') || lower.contains('x-mimox-')) {
          violations.add('references runtime-bound literal "$bad" at ${t.pos}');
          break;
        }
      }
      // Suspicious shell/env expansion patterns inside strings
      if (RegExp(r'\$\{[A-Za-z_][A-Za-z0-9_]*\}|%[A-Za-z_][A-Za-z0-9_]*%').hasMatch(t.value)) {
        unprovable.add('environment-like expansion pattern in literal at ${t.pos}');
      }
    }

    // 2b. Forbidden ambient identifiers & keywords
    if (t.kind == _TokKind.ident) {
      final isPropName = prev != null && prev.kind == _TokKind.punct && prev.value == '.';
      if (!isPropName && _forbiddenIdents.contains(t.value)) {
        violations.add('references forbidden ambient identifier "${t.value}" at ${t.pos}');
        continue;
      }
      if (isPropName) {
        if (t.value == 'random' || t.value == 'now' || t.value == 'env') {
          violations.add('accesses runtime/non-deterministic property ".${t.value}" at ${t.pos}');
          continue;
        }
        if (_unprovableProps.contains(t.value)) {
          unprovable.add('accesses reflective/unprovable property ".${t.value}" at ${t.pos}');
          continue;
        }
        // Check method calls on objects: `.foo(...)` must be a known pure method
        if (next != null && next.kind == _TokKind.punct && next.value == '(') {
          if (!_safeMethods.contains(t.value)) {
            unprovable.add('calls unverified method ".${t.value}()" at ${t.pos}');
          }
        }
        continue;
      }

      // `for (... in ...)` enumerates all keys including runtime-bound slots
      if (t.value == 'in') {
        unprovable.add('dynamic key enumeration "in" at ${t.pos} cannot be statically proven');
      }

      // Direct function calls `foo(...)`: only safe globals or locally defined helper functions
      if (next != null && next.kind == _TokKind.punct && next.value == '(') {
        if (!_jsKeywords.contains(t.value) &&
            !_safeGlobals.contains(t.value) &&
            !declaredLocals.contains(t.value)) {
          unprovable.add('calls unknown/external function "${t.value}()" at ${t.pos}');
        } else if (declaredLocals.contains(t.value) && prev?.value != 'function') {
          // Local function or variable alias called dynamically (could be `const fn = eval` or helper)
          // Check if it was declared with `function name(` vs assigned as variable alias!
          if (!_isFunctionDeclaration(tokens, t.value)) {
            unprovable.add('indirect call through variable alias "${t.value}()" at ${t.pos}');
          }
        }
      }

      // Standalone identifier that is neither keyword, local, safe global, nor object literal key
      final isObjKey = next != null && next.kind == _TokKind.punct && next.value == ':';
      if (!isObjKey &&
          !_jsKeywords.contains(t.value) &&
          !_safeGlobals.contains(t.value) &&
          !declaredLocals.contains(t.value)) {
        unprovable.add('references unknown ambient identifier "${t.value}" at ${t.pos}');
      }
    }

    // 2c. Bracket indexing `expr[ ... ]` — distinguish array literal `[1, 2]` from property subscript!
    if (t.kind == _TokKind.punct && t.value == '[') {
      final isSubscript = prev != null &&
          (prev.kind == _TokKind.ident && !_jsKeywords.contains(prev.value) ||
              prev.kind == _TokKind.punct && (prev.value == ')' || prev.value == ']'));
      if (isSubscript) {
        final closeIdx = _findMatchingBracket(tokens, i);
        if (closeIdx < 0) {
          unprovable.add('unclosed bracket access at ${t.pos}');
        } else {
          final innerLen = closeIdx - i - 1;
          if (innerLen != 1) {
            // e.g. config['mixed-' + 'port'], config[a || b], config[fn()] -> UNPROVABLE!
            unprovable.add('computed bracket expression at ${t.pos} cannot be statically proven');
          } else {
            final inner = tokens[i + 1];
            if (inner.kind == _TokKind.string || inner.kind == _TokKind.templatePlain) {
              final k = inner.value.toLowerCase();
              if (_forbiddenKeys.contains(k)) {
                violations.add('bracket access to runtime-bound key "$k" at ${inner.pos}');
              } else if (_unprovableProps.contains(inner.value)) {
                unprovable.add('bracket access to reflective property "${inner.value}" at ${inner.pos}');
              }
            } else if (inner.kind == _TokKind.number) {
              // Constant numeric index into an array (e.g. rules[0]) — safe!
            } else {
              // Variable index `config[k]` — indirect key access cannot be statically proven!
              unprovable.add('indirect variable bracket access "[${inner.value}]" at ${inner.pos}');
            }
          }
        }
      }
    }
  }

  if (violations.isNotEmpty) {
    return ScriptPurityReport(purity: ScriptPurity.violatesPurity, reasons: violations);
  }
  if (unprovable.isNotEmpty) {
    return ScriptPurityReport(purity: ScriptPurity.unprovable, reasons: unprovable);
  }
  return const ScriptPurityReport(purity: ScriptPurity.provenPure);
}

bool _isFunctionDeclaration(List<_Tok> tokens, String name) {
  for (var i = 0; i + 1 < tokens.length; i++) {
    if (tokens[i].kind == _TokKind.ident &&
        tokens[i].value == 'function' &&
        tokens[i + 1].kind == _TokKind.ident &&
        tokens[i + 1].value == name) {
      return true;
    }
  }
  return false;
}

int _findMatchingBracket(List<_Tok> tokens, int openIdx) {
  var depth = 0;
  for (var i = openIdx; i < tokens.length; i++) {
    if (tokens[i].kind == _TokKind.punct) {
      if (tokens[i].value == '[') {
        depth++;
      } else if (tokens[i].value == ']') {
        depth--;
        if (depth == 0) return i;
      }
    }
  }
  return -1;
}

List<_Tok> _tokenize(String src) {
  final out = <_Tok>[];
  var i = 0;
  final n = src.length;

  bool isIdentStart(int c) =>
      (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x24;
  bool isIdentPart(int c) => isIdentStart(c) || (c >= 0x30 && c <= 0x39);
  bool isDigit(int c) => c >= 0x30 && c <= 0x39;

  while (i < n) {
    final c = src.codeUnitAt(i);
    // Whitespace
    if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
      i++;
      continue;
    }
    // Line comment
    if (c == 0x2F && i + 1 < n && src.codeUnitAt(i + 1) == 0x2F) {
      i += 2;
      while (i < n && src.codeUnitAt(i) != 0x0A) {
        i++;
      }
      continue;
    }
    // Block comment
    if (c == 0x2F && i + 1 < n && src.codeUnitAt(i + 1) == 0x2A) {
      final start = i;
      i += 2;
      var closed = false;
      while (i + 1 < n) {
        if (src.codeUnitAt(i) == 0x2A && src.codeUnitAt(i + 1) == 0x2F) {
          i += 2;
          closed = true;
          break;
        }
        i++;
      }
      if (!closed) {
        out.add(_Tok(_TokKind.error, 'unterminated block comment', start));
        break;
      }
      continue;
    }
    // Single or double quoted string (decodes \xNN and \uNNNN / \u{...} escapes!)
    if (c == 0x27 || c == 0x22) {
      final start = i;
      final quote = c;
      i++;
      final buf = StringBuffer();
      var closed = false;
      while (i < n) {
        final ch = src.codeUnitAt(i);
        if (ch == quote) {
          i++;
          closed = true;
          break;
        }
        if (ch == 0x5C && i + 1 < n) {
          final esc = src.codeUnitAt(i + 1);
          if (esc == 0x78 && i + 3 < n) {
            final hex = int.tryParse(src.substring(i + 2, i + 4), radix: 16);
            if (hex != null) {
              buf.writeCharCode(hex);
              i += 4;
              continue;
            }
          } else if (esc == 0x75) {
            if (i + 2 < n && src.codeUnitAt(i + 2) == 0x7B) {
              final endBrace = src.indexOf('}', i + 3);
              if (endBrace > i + 3) {
                final cp = int.tryParse(src.substring(i + 3, endBrace), radix: 16);
                if (cp != null) {
                  buf.writeCharCode(cp);
                  i = endBrace + 1;
                  continue;
                }
              }
            } else if (i + 5 < n) {
              final hex = int.tryParse(src.substring(i + 2, i + 6), radix: 16);
              if (hex != null) {
                buf.writeCharCode(hex);
                i += 6;
                continue;
              }
            }
          }
          i += 2;
          switch (esc) {
            case 0x6E:
              buf.write('\n');
            case 0x72:
              buf.write('\r');
            case 0x74:
              buf.write('\t');
            default:
              buf.writeCharCode(esc);
          }
          continue;
        }
        buf.writeCharCode(ch);
        i++;
      }
      if (!closed) {
        out.add(_Tok(_TokKind.error, 'unterminated string literal', start));
        break;
      }
      out.add(_Tok(_TokKind.string, buf.toString(), start));
      continue;
    }
    // Template literal `...`
    if (c == 0x60) {
      final start = i;
      i++;
      final buf = StringBuffer();
      var hasExpr = false;
      var closed = false;
      while (i < n) {
        final ch = src.codeUnitAt(i);
        if (ch == 0x60) {
          i++;
          closed = true;
          break;
        }
        if (ch == 0x5C && i + 1 < n) {
          buf.writeCharCode(src.codeUnitAt(i + 1));
          i += 2;
          continue;
        }
        if (ch == 0x24 && i + 1 < n && src.codeUnitAt(i + 1) == 0x7B) {
          hasExpr = true;
        }
        buf.writeCharCode(ch);
        i++;
      }
      if (!closed) {
        out.add(_Tok(_TokKind.error, 'unterminated template literal', start));
        break;
      }
      out.add(_Tok(hasExpr ? _TokKind.templateExpr : _TokKind.templatePlain, buf.toString(), start));
      continue;
    }
    // Identifier (also detects unicode escapes \u... in identifiers as unprovable/error)
    if (isIdentStart(c)) {
      final start = i;
      i++;
      while (i < n && isIdentPart(src.codeUnitAt(i))) {
        i++;
      }
      out.add(_Tok(_TokKind.ident, src.substring(start, i), start));
      continue;
    }
    if (c == 0x5C) {
      out.add(_Tok(_TokKind.error, 'escaped identifier cannot be statically proven', i));
      i++;
      continue;
    }
    // Number
    if (isDigit(c)) {
      final start = i;
      while (i < n && (isDigit(src.codeUnitAt(i)) || src.codeUnitAt(i) == 0x2E || src.codeUnitAt(i) == 0x78 || src.codeUnitAt(i) == 0x58 || (src.codeUnitAt(i) >= 0x41 && src.codeUnitAt(i) <= 0x46) || (src.codeUnitAt(i) >= 0x61 && src.codeUnitAt(i) <= 0x66))) {
        i++;
      }
      out.add(_Tok(_TokKind.number, src.substring(start, i), start));
      continue;
    }
    // Multi-char operators
    if (i + 1 < n) {
      final two = src.substring(i, i + 2);
      if (two == '=>' ||
          two == '==' ||
          two == '!=' ||
          two == '<=' ||
          two == '>=' ||
          two == '&&' ||
          two == '||' ||
          two == '??' ||
          two == '?.' ||
          two == '++' ||
          two == '--' ||
          two == '+=' ||
          two == '-=') {
        if (i + 2 < n && (src.substring(i, i + 3) == '===' || src.substring(i, i + 3) == '!==')) {
          out.add(_Tok(_TokKind.punct, src.substring(i, i + 3), i));
          i += 3;
          continue;
        }
        out.add(_Tok(_TokKind.punct, two, i));
        i += 2;
        continue;
      }
    }
    // Single-char punctuation
    out.add(_Tok(_TokKind.punct, src[i], i));
    i++;
  }
  return out;
}
