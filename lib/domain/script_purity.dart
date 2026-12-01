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

/// Identifiers that introduce dynamic scope/receiver indirection whose purity
/// cannot be statically proven (AUD-07).
const _unprovableIdents = <String>{
  'this',
  'arguments',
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

  // Track lexical scopes accurately (AUD-07) so inner function locals never
  // whitelist unknown outer ambient identifiers, while also detecting
  // destructuring patterns (`const { port } = config`, `function main({ secret })`).
  final functionDecls = <String>{};
  final scopes = <Set<String>>[<String>{}];
  // Pending parameters from `function foo(a, b)` or `(a, b) =>` to inject into the next `{` block.
  var pendingBlockParams = <String>{};
  var inObjectLiteralDepth = 0;
  final braceIsObjectLiteral = <bool>[];

  bool isDeclaredInScope(String name) {
    for (var s = scopes.length - 1; s >= 0; s--) {
      if (scopes[s].contains(name)) return true;
    }
    return false;
  }

  void checkDestructuredBrace(int openIdx, int closeIdx) {
    for (var k = openIdx + 1; k < closeIdx; k++) {
      final tok = tokens[k];
      if (tok.kind == _TokKind.punct && tok.value == '...') {
        unprovable.add('rest/spread destructuring at ${tok.pos} cannot be statically proven');
      } else if (tok.kind == _TokKind.punct && tok.value == '[') {
        unprovable.add('computed destructuring key at ${tok.pos} cannot be statically proven');
      } else if (tok.kind == _TokKind.ident || tok.kind == _TokKind.string) {
        final keyLower = tok.value.toLowerCase();
        // Property key in `{ port }` or `{ port: localP }`
        final prevT = k > openIdx + 1 ? tokens[k - 1] : null;
        final nextT = k + 1 < closeIdx ? tokens[k + 1] : null;
        final isAliasTarget = prevT != null && prevT.kind == _TokKind.punct && prevT.value == ':';
        if (!isAliasTarget) {
          if (_forbiddenKeys.contains(keyLower)) {
            violations.add('destructures runtime-bound property "${tok.value}" at ${tok.pos}');
          } else if (_unprovableProps.contains(tok.value)) {
            unprovable.add('destructures unprovable property "${tok.value}" at ${tok.pos}');
          }
        }
        // Record bound local identifier
        if (tok.kind == _TokKind.ident) {
          if (isAliasTarget || nextT == null || nextT.kind != _TokKind.punct || nextT.value != ':') {
            scopes.last.add(tok.value);
          }
        }
      }
    }
  }

  // Pre-scan top-level/named function declarations for hoisting checks.
  for (var i = 0; i + 1 < tokens.length; i++) {
    if (tokens[i].kind == _TokKind.ident &&
        tokens[i].value == 'function' &&
        tokens[i + 1].kind == _TokKind.ident) {
      functionDecls.add(tokens[i + 1].value);
    }
  }

  // 2. Single structured pass with lexical scope tracking.
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    final prev = i > 0 ? tokens[i - 1] : null;
    final next = i + 1 < tokens.length ? tokens[i + 1] : null;

    // 2.0 Scope & brace tracking (distinguish block `{` vs object literal `{` vs destructuring `{`)
    if (t.kind == _TokKind.punct && t.value == '{') {
      final isDestructuring = (prev != null &&
              prev.kind == _TokKind.ident &&
              (prev.value == 'var' || prev.value == 'let' || prev.value == 'const')) ||
          (prev != null && prev.kind == _TokKind.punct && (prev.value == '(' || prev.value == ','));
      final closeIdx = _findMatchingBrace(tokens, i);
      final afterClose = closeIdx >= 0 && closeIdx + 1 < tokens.length ? tokens[closeIdx + 1] : null;
      final isAssignDestructure = closeIdx >= 0 &&
          ((afterClose != null && afterClose.kind == _TokKind.punct && afterClose.value == '=') ||
              (prev != null &&
                  prev.kind == _TokKind.punct &&
                  prev.value == '(' &&
                  afterClose != null &&
                  afterClose.kind == _TokKind.punct &&
                  afterClose.value == ')' &&
                  closeIdx + 2 < tokens.length &&
                  tokens[closeIdx + 2].kind == _TokKind.punct &&
                  tokens[closeIdx + 2].value == '='));
      final isParamDestructure = closeIdx >= 0 &&
          prev != null &&
          prev.kind == _TokKind.punct &&
          (prev.value == '(' || prev.value == ',') &&
          _isInsideParamList(tokens, i);

      if ((isDestructuring && isAssignDestructure) || isAssignDestructure || isParamDestructure) {
        if (closeIdx >= 0) {
          checkDestructuredBrace(i, closeIdx);
          // Skip inside already-checked destructuring pattern to avoid false object-literal flags
          i = closeIdx;
          continue;
        }
      }

      final isObjLit = prev != null &&
          (prev.kind == _TokKind.punct &&
                  (prev.value == '=' ||
                      prev.value == '(' ||
                      prev.value == '[' ||
                      prev.value == ',' ||
                      prev.value == ':' ||
                      prev.value == '?' ||
                      prev.value == '&&' ||
                      prev.value == '||' ||
                      prev.value == '??') ||
              (prev.kind == _TokKind.ident && prev.value == 'return'));
      braceIsObjectLiteral.add(isObjLit);
      if (isObjLit) {
        inObjectLiteralDepth++;
      } else {
        final newScope = <String>{...pendingBlockParams};
        pendingBlockParams = <String>{};
        scopes.add(newScope);
      }
      continue;
    }
    if (t.kind == _TokKind.punct && t.value == '}') {
      if (braceIsObjectLiteral.isNotEmpty) {
        final wasObj = braceIsObjectLiteral.removeLast();
        if (wasObj) {
          inObjectLiteralDepth--;
        } else if (scopes.length > 1) {
          scopes.removeLast();
        }
      }
      continue;
    }

    // Spread `...` inside object literal or call arguments (e.g. `{ ...config }`)
    if (t.kind == _TokKind.punct && t.value == '...') {
      if (inObjectLiteralDepth > 0) {
        unprovable.add('object spread "..." at ${t.pos} enumerates all keys and cannot be statically proven');
      }
      continue;
    }

    // Computed property key inside object literal `{ [expr]: ... }`
    if (inObjectLiteralDepth > 0 && t.kind == _TokKind.punct && t.value == '[') {
      final isKeyPos = prev != null && prev.kind == _TokKind.punct && (prev.value == '{' || prev.value == ',');
      if (isKeyPos) {
        unprovable.add('computed object literal property key at ${t.pos} cannot be statically proven');
      }
    }

    // Variable declarations in current lexical scope (`var`/`let`/`const x`)
    if (t.kind == _TokKind.ident && (t.value == 'var' || t.value == 'let' || t.value == 'const')) {
      if (next != null && next.kind == _TokKind.ident) {
        scopes.last.add(next.value);
      }
      continue;
    }

    // Function declarations & parameter scopes (`function name(p1, p2) { ... }`)
    if (t.kind == _TokKind.ident && t.value == 'function') {
      var j = i + 1;
      if (j < tokens.length && tokens[j].kind == _TokKind.ident) {
        scopes.last.add(tokens[j].value);
        j++;
      }
      if (j < tokens.length && tokens[j].kind == _TokKind.punct && tokens[j].value == '(') {
        final closeP = _findMatchingParen(tokens, j);
        if (closeP > j) {
          for (var k = j + 1; k < closeP; k++) {
            if (tokens[k].kind == _TokKind.punct && tokens[k].value == '{') {
              final closeB = _findMatchingBrace(tokens, k);
              if (closeB > k) {
                checkDestructuredBrace(k, closeB);
                k = closeB;
                continue;
              }
            }
            if (tokens[k].kind == _TokKind.ident && !_jsKeywords.contains(tokens[k].value)) {
              pendingBlockParams.add(tokens[k].value);
            }
          }
          i = closeP;
        }
      }
      continue;
    }

    // Arrow function parameters (`x =>` or `(x, y) =>`)
    if (t.kind == _TokKind.punct && t.value == '=>') {
      if (prev != null && prev.kind == _TokKind.ident) {
        pendingBlockParams.add(prev.value);
      } else if (prev != null && prev.kind == _TokKind.punct && prev.value == ')') {
        var j = i - 2;
        while (j >= 0 && !(tokens[j].kind == _TokKind.punct && tokens[j].value == '(')) {
          if (tokens[j].kind == _TokKind.ident && !_jsKeywords.contains(tokens[j].value)) {
            pendingBlockParams.add(tokens[j].value);
          }
          j--;
        }
      }
      // Single-expression arrow `x => expr` (no `{` block): add params directly to current scope temporarily
      if (next == null || next.kind != _TokKind.punct || next.value != '{') {
        scopes.last.addAll(pendingBlockParams);
        pendingBlockParams = <String>{};
      }
      continue;
    }

    // `delete expr` check (AUD-07): deleting runtime-bound properties or dynamic targets
    if (t.kind == _TokKind.ident && t.value == 'delete') {
      // Member/bracket target will also be checked as tokens advance; flag bare/dynamic delete
      if (next == null || next.kind != _TokKind.ident) {
        unprovable.add('dynamic delete expression at ${t.pos} cannot be statically proven');
      }
      continue;
    }

    // 2a. Explicit decoded string checks (catches hex/unicode escapes like '\x6dixed-port')
    if (t.kind == _TokKind.string || t.kind == _TokKind.templatePlain) {
      // F4-08: Tagged template literals (`tag`...``) invoke an arbitrary function with raw segments.
      if (t.kind == _TokKind.templatePlain &&
          prev != null &&
          ((prev.kind == _TokKind.ident && !_jsKeywords.contains(prev.value)) ||
              (prev.kind == _TokKind.punct && (prev.value == ')' || prev.value == ']')))) {
        unprovable.add('tagged template literal at ${t.pos} cannot be statically proven');
      }
      final lower = t.value.toLowerCase();
      for (final bad in _forbiddenKeys) {
        if (lower == bad || lower.contains('127.0.0.1') || lower.contains('x-mimox-')) {
          violations.add('references runtime-bound literal "$bad" at ${t.pos}');
          break;
        }
      }
      if (RegExp(r'\$\{[A-Za-z_][A-Za-z0-9_]*\}|%[A-Za-z_][A-Za-z0-9_]*%').hasMatch(t.value)) {
        unprovable.add('environment-like expansion pattern in literal at ${t.pos}');
      }
    }

    // F4-08: Validate optional chaining `?.` syntax — must be followed by ident, `[`, or `(`.
    if (t.kind == _TokKind.punct && t.value == '?.') {
      final validNext = next != null &&
          (next.kind == _TokKind.ident ||
              (next.kind == _TokKind.punct && (next.value == '[' || next.value == '(')));
      if (!validNext) {
        unprovable.add('malformed optional chaining "?." at ${t.pos}');
      }
      // Indirect optional call `expr?.()` after `)` or `]` cannot be statically proven.
      if (next != null &&
          next.kind == _TokKind.punct &&
          next.value == '(' &&
          prev != null &&
          prev.kind == _TokKind.punct &&
          (prev.value == ')' || prev.value == ']')) {
        unprovable.add('indirect optional call "?.()" at ${t.pos} cannot be statically proven');
      }
    }

    // 2b. Identifiers & member property access (`.` and optional chaining `?.`)
    if (t.kind == _TokKind.ident) {
      final isPropName = prev != null && prev.kind == _TokKind.punct && (prev.value == '.' || prev.value == '?.');
      if (!isPropName && _forbiddenIdents.contains(t.value)) {
        violations.add('references forbidden ambient identifier "${t.value}" at ${t.pos}');
        continue;
      }
      if (!isPropName && _unprovableIdents.contains(t.value)) {
        unprovable.add('references dynamic receiver/arguments "${t.value}" at ${t.pos}');
        continue;
      }
      if (isPropName) {
        final lowerProp = t.value.toLowerCase();
        // AUD-07: Check ALL forbidden runtime-bound keys on dot & optional-chaining member access!
        // Catches config.port, config.authentication, config.listeners, config.secret,
        // config.foo.port, alias.port, delete config.port, config.port++, config?.port, etc.!
        if (_forbiddenKeys.contains(lowerProp)) {
          violations.add('accesses runtime-bound property ".${t.value}" at ${t.pos}');
          continue;
        }
        if (t.value == 'random' || t.value == 'now' || t.value == 'env') {
          violations.add('accesses runtime/non-deterministic property ".${t.value}" at ${t.pos}');
          continue;
        }
        if (_unprovableProps.contains(t.value)) {
          unprovable.add('accesses reflective/unprovable property ".${t.value}" at ${t.pos}');
          continue;
        }
        // Check method calls on objects: `.foo(...)` and `.foo?.(...)` must be a known pure method
        final isMethodCall = next != null &&
            next.kind == _TokKind.punct &&
            (next.value == '(' ||
                (next.value == '?.' &&
                    i + 2 < tokens.length &&
                    tokens[i + 2].kind == _TokKind.punct &&
                    tokens[i + 2].value == '('));
        if (isMethodCall) {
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

      // Single-param arrow function identifier (`x => ...`) is a local declaration, not an ambient ref
      final isSingleArrowParam = next != null && next.kind == _TokKind.punct && next.value == '=>';
      if (isSingleArrowParam) {
        continue;
      }

      // Catch-block error parameter (`catch (e)`)
      if (prev != null &&
          prev.kind == _TokKind.punct &&
          prev.value == '(' &&
          i >= 2 &&
          tokens[i - 2].kind == _TokKind.ident &&
          tokens[i - 2].value == 'catch') {
        pendingBlockParams.add(t.value);
        continue;
      }

      // Direct function calls `foo(...)` or `foo?.(...)`: only safe globals or locally defined helper functions
      final isDirectCall = next != null &&
          next.kind == _TokKind.punct &&
          (next.value == '(' ||
              (next.value == '?.' &&
                  i + 2 < tokens.length &&
                  tokens[i + 2].kind == _TokKind.punct &&
                  tokens[i + 2].value == '('));
      if (isDirectCall) {
        if (!_jsKeywords.contains(t.value) && !_safeGlobals.contains(t.value) && !isDeclaredInScope(t.value)) {
          unprovable.add('calls unknown/external function "${t.value}()" at ${t.pos}');
        } else if (isDeclaredInScope(t.value) && prev?.value != 'function') {
          if (!functionDecls.contains(t.value)) {
            unprovable.add('indirect call through variable alias "${t.value}()" at ${t.pos}');
          }
        }
      }

      // Standalone identifier that is neither keyword, lexical local, safe global, nor object literal key
      final isObjKey = inObjectLiteralDepth > 0 && next != null && next.kind == _TokKind.punct && next.value == ':';
      if (!isObjKey &&
          !_jsKeywords.contains(t.value) &&
          !_safeGlobals.contains(t.value) &&
          !isDeclaredInScope(t.value)) {
        // Also allow parameter lists right before `)` followed by `=>`
        final isParenArrowParam = _isInsideArrowParamList(tokens, i);
        if (!isParenArrowParam) {
          unprovable.add('references unknown ambient identifier "${t.value}" at ${t.pos}');
        }
      }
    }

    // 2c. Bracket indexing `expr[ ... ]` AND optional-chaining bracket indexing `expr?.[ ... ]` (F4-08)
    // Distinguish array literal `[1, 2]` from property subscript!
    if (t.kind == _TokKind.punct && t.value == '[') {
      final isSubscript = prev != null &&
          ((prev.kind == _TokKind.ident && !_jsKeywords.contains(prev.value)) ||
              prev.kind == _TokKind.string ||
              prev.kind == _TokKind.templatePlain ||
              (prev.kind == _TokKind.punct && (prev.value == ')' || prev.value == ']' || prev.value == '?.')));
      if (isSubscript) {
        final closeIdx = _findMatchingBracket(tokens, i);
        if (closeIdx < 0) {
          unprovable.add('unclosed bracket access at ${t.pos}');
        } else {
          final innerLen = closeIdx - i - 1;
          if (innerLen != 1) {
            // e.g. config['mixed-' + 'port'], config?.['po' + 'rt'], config?.[obj?.[key]] -> UNPROVABLE!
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
              // Variable index `config[k]` / `config?.[k]` — indirect key access cannot be statically proven!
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

int _findMatchingBrace(List<_Tok> tokens, int openIdx) {
  var depth = 0;
  for (var i = openIdx; i < tokens.length; i++) {
    if (tokens[i].kind == _TokKind.punct) {
      if (tokens[i].value == '{') {
        depth++;
      } else if (tokens[i].value == '}') {
        depth--;
        if (depth == 0) return i;
      }
    }
  }
  return -1;
}

int _findMatchingParen(List<_Tok> tokens, int openIdx) {
  var depth = 0;
  for (var i = openIdx; i < tokens.length; i++) {
    if (tokens[i].kind == _TokKind.punct) {
      if (tokens[i].value == '(') {
        depth++;
      } else if (tokens[i].value == ')') {
        depth--;
        if (depth == 0) return i;
      }
    }
  }
  return -1;
}

bool _isInsideParamList(List<_Tok> tokens, int idx) {
  var depth = 0;
  for (var i = idx - 1; i >= 0; i--) {
    if (tokens[i].kind == _TokKind.punct) {
      if (tokens[i].value == ')') {
        depth++;
      } else if (tokens[i].value == '(') {
        if (depth == 0) {
          final closeP = _findMatchingParen(tokens, i);
          if (closeP >= 0 && closeP + 1 < tokens.length && tokens[closeP + 1].value == '=>') return true;
          if (i >= 1 && tokens[i - 1].kind == _TokKind.ident && tokens[i - 1].value == 'function') return true;
          if (i >= 2 && tokens[i - 2].kind == _TokKind.ident && tokens[i - 2].value == 'function') return true;
          return false;
        }
        depth--;
      }
    }
  }
  return false;
}

bool _isInsideArrowParamList(List<_Tok> tokens, int idx) {
  var depth = 0;
  for (var i = idx - 1; i >= 0; i--) {
    if (tokens[i].kind == _TokKind.punct) {
      if (tokens[i].value == ')') {
        depth++;
      } else if (tokens[i].value == '(') {
        if (depth == 0) {
          final closeP = _findMatchingParen(tokens, i);
          return closeP >= 0 && closeP + 1 < tokens.length && tokens[closeP + 1].value == '=>';
        }
        depth--;
      }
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
    // Multi-char operators (including `...`, `===`, `!==`, `??=`, `||=`, `&&=`)
    if (i + 2 < n) {
      final three = src.substring(i, i + 3);
      if (three == '...' ||
          three == '===' ||
          three == '!==' ||
          three == '??=' ||
          three == '||=' ||
          three == '&&=') {
        out.add(_Tok(_TokKind.punct, three, i));
        i += 3;
        continue;
      }
    }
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
          two == '-=' ||
          two == '*=' ||
          two == '/=') {
        out.add(_Tok(_TokKind.punct, two, i));
        i += 2;
        continue;
      }
    }
    // Single-char punctuation — reject unknown/unparseable characters fail-closed (F4-08).
    const validSinglePunct = '(){}[];,.:?+-*/%<>=!&|^~';
    final chStr = src[i];
    if (!validSinglePunct.contains(chStr)) {
      out.add(_Tok(_TokKind.error, 'unrecognized character "$chStr"', i));
    } else {
      out.add(_Tok(_TokKind.punct, chStr, i));
    }
    i++;
  }
  return out;
}
