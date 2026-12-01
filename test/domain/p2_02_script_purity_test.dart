import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/overrides.dart';
import 'package:mimox/domain/plan_compiler.dart';
import 'package:mimox/domain/script_purity.dart';

void main() {
  group('P2-02: Structural script purity analysis resists all regex bypasses', () {
    test('statically provable pure scripts are classified provenPure', () {
      const pure1 = '''
function main(config, profileName) {
  config.rules.unshift('DOMAIN-SUFFIX,openai.com,PROXY');
  return config;
}
''';
      const pure2 = '''
function main(config) {
  const groups = config['proxy-groups'];
  if (groups && groups.length > 0) {
    groups[0].proxies.push('DIRECT');
  }
  console.log('updated');
  return config;
}
''';
      expect(analyzeScriptPurity(pure1).purity, ScriptPurity.provenPure);
      expect(analyzeScriptPurity(pure2).purity, ScriptPurity.provenPure);
    });

    test('string concatenation bypasses are NEVER classified pure', () {
      const concatBracket = '''
function main(config) {
  const p = config['mix' + 'ed-p' + 'ort'];
  return config;
}
''';
      const concatVar = '''
function main(config) {
  const k = 'mix' + 'ed-p' + 'ort';
  config[k] = 8888;
  return config;
}
''';
      expect(analyzeScriptPurity(concatBracket).isPure, isFalse);
      expect(analyzeScriptPurity(concatBracket).purity, ScriptPurity.unprovable);
      expect(analyzeScriptPurity(concatVar).isPure, isFalse);
      expect(analyzeScriptPurity(concatVar).purity, ScriptPurity.unprovable);
    });

    test('encoded commands and escape-obfuscated keys are caught', () {
      const hexEsc = r'''
function main(config) {
  return config['\x6dixed-port'];
}
''';
      const unicodeEsc = r'''
function main(config) {
  return config['\u006dixed-port'];
}
''';
      const base64Decode = '''
function main(config) {
  const k = atob('bWl4ZWQtcG9ydA==');
  return config[k];
}
''';
      const charCode = '''
function main(config) {
  const k = String.fromCharCode(109, 105, 120, 101, 100, 45, 112, 111, 114, 116);
  return config[k];
}
''';
      expect(analyzeScriptPurity(hexEsc).purity, ScriptPurity.violatesPurity);
      expect(analyzeScriptPurity(unicodeEsc).purity, ScriptPurity.violatesPurity);
      expect(analyzeScriptPurity(base64Decode).purity, ScriptPurity.violatesPurity);
      expect(analyzeScriptPurity(charCode).isPure, isFalse);
    });

    test('indirect variable references, aliases, and dynamic execution are caught', () {
      const varKey = '''
function main(config) {
  const field = getKey();
  const v = config[field];
  return config;
}
''';
      const clockAlias = '''
function main(config) {
  const clock = Date;
  config.tag = clock.now();
  return config;
}
''';
      const mathAlias = '''
function main(config) {
  const fn = Math['ran' + 'dom'];
  config.tag = fn();
  return config;
}
''';
      const dynEval = '''
function main(config) {
  eval('config["mixed-port"] = 1234');
  return config;
}
''';
      const ctorBypass = '''
function main(config) {
  const f = ({}).constructor.constructor('return this')();
  return config;
}
''';
      const reflectAlias = '''
function main(config) {
  const g = globalThis;
  const v = Reflect.get(config, 'mixed-port');
  return config;
}
''';
      for (final s in [varKey, clockAlias, mathAlias, dynEval, ctorBypass, reflectAlias]) {
        expect(analyzeScriptPurity(s).isPure, isFalse, reason: 'must not classify as pure:\n$s');
      }
    });

    test('nested calls, key enumeration, and environment variable expansion enter compatBound', () {
      const nestedCall = '''
function main(config) {
  Object.keys(config).forEach(k => {
    const v = config[k];
  });
  return config;
}
''';
      const forIn = '''
function main(config) {
  for (const k in config) {
    console.log(k);
  }
  return config;
}
''';
      const envDot = '''
function main(config) {
  config.rules.push('DOMAIN,' + process.env.MY_HOST + ',DIRECT');
  return config;
}
''';
      const envTemplate = r'''
function main(config) {
  const x = `${config.name}-${host}`;
  return config;
}
''';
      const envShellLiteral = r'''
function main(config) {
  config.rules.push('DOMAIN,${MIXED_PORT}.example,DIRECT');
  return config;
}
''';
      for (final s in [nestedCall, forIn, envDot, envTemplate, envShellLiteral]) {
        expect(analyzeScriptPurity(s).isPure, isFalse, reason: 'must not classify as pure:\n$s');
      }
    });

    test('compileSemanticPlan routes unprovable bypass scripts to ScriptCompatMode.compatBound', () async {
      final input = FrozenCompileInput(
        profileId: 1,
        profileName: 'P',
        catalogEpoch: 'epoch-1',
        catalogRevision: 1,
        genInput: GenInput(
          nodes: [
            GenNode(
              id: 1,
              spec: const {'name': 'A', 'type': 'socks5', 'server': '10.0.0.1', 'port': 1080},
              displayName: 'A',
            ),
          ],
          groups: [
            GenGroup(name: 'PROXY', spec: const {'type': 'select'}, members: const [NodeRef(1)]),
          ],
          rules: const ['MATCH,PROXY'],
        ),
        overrides: const [
          OverrideItem(
            id: 10,
            name: 'ConcatBypass',
            kind: OverrideKind.script,
            content: "function main(config) { const p = config['mix' + 'ed-p' + 'ort']; return config; }",
          ),
        ],
      );

      final plan = await compileSemanticPlan(
        input,
        scriptRunner: (js, cfg, name) async => ScriptOutcome(config: cfg),
      );
      expect(plan.scriptMode, ScriptCompatMode.compatBound);
      expect(plan.diagnostics.any((d) => d.code == 'SCRIPT_UNPROVABLE_COMPAT'), isTrue);
    });

    test('AUD-07: dot/optional-chain member access, delete, update, aliasing, destructuring, and scope escapes are caught', () {
      const dotBypass = '''
function main(config) {
  config.port = 1234;
  config.authentication = [];
  return config;
}
''';
      const listenersAndSecret = '''
function main(config) {
  config.listeners = [];
  config.secret = 'abc';
  return config;
}
''';
      const nestedDot = '''
function main(config) {
  config.foo.port = 9999;
  return config;
}
''';
      const optionalChain = '''
function main(config) {
  const p = config?.port;
  return config;
}
''';
      const deleteProp = '''
function main(config) {
  delete config.port;
  return config;
}
''';
      const updateProp = '''
function main(config) {
  config.port++;
  return config;
}
''';
      const aliasMutation = '''
function main(config) {
  const alias = config;
  alias.secret = 'leaked';
  return config;
}
''';
      const destructureVar = '''
function main(config) {
  const { port, authentication: auth } = config;
  return config;
}
''';
      const destructureParam = '''
function main({ listeners }) {
  return listeners;
}
''';
      const destructureRest = '''
function main(config) {
  const { ...rest } = config;
  return rest;
}
''';
      const objectSpread = '''
function main(config) {
  return { ...config };
}
''';
      const nestedScopeLeak = '''
function main(config) {
  function inner() {
    const sneaky = 1;
    return sneaky;
  }
  config.rules.push(sneaky);
  return config;
}
''';

      for (final s in [
        dotBypass,
        listenersAndSecret,
        nestedDot,
        optionalChain,
        deleteProp,
        updateProp,
        aliasMutation,
        destructureVar,
        destructureParam,
      ]) {
        final r = analyzeScriptPurity(s);
        expect(r.purity, ScriptPurity.violatesPurity, reason: 'must detect runtime-bound violation:\n$s');
      }

      for (final s in [destructureRest, objectSpread, nestedScopeLeak]) {
        final r = analyzeScriptPurity(s);
        expect(r.isPure, isFalse, reason: 'must not classify as provenPure:\n$s');
      }

      // Safe local variable named `port` that never touches any object's `.port` stays provenPure!
      const safeLocalVar = '''
function main(config) {
  const port = '443';
  config.rules.unshift('DST-PORT,' + port + ',DIRECT');
  return config;
}
''';
      expect(analyzeScriptPurity(safeLocalVar).purity, ScriptPurity.provenPure);
    });

    test('F4-08: optional-chaining computed access, nested chains, optional calls, tagged templates, and unparseable syntax fail closed', () {
      // F4-08-A: config?.[key] (dynamic variable optional bracket) -> unprovable
      const optVar = '''
function main(config) {
  const key = 'rules';
  const v = config?.[key];
  return config;
}
''';
      expect(analyzeScriptPurity(optVar).purity, ScriptPurity.unprovable);

      // F4-08-B: config?.['port'] (forbidden key via optional bracket) -> violatesPurity
      const optForbidden = '''
function main(config) {
  const p = config?.['port'];
  return config;
}
''';
      expect(analyzeScriptPurity(optForbidden).purity, ScriptPurity.violatesPurity);

      // F4-08-C: config?.['po' + 'rt'] (computed string concat inside optional bracket) -> unprovable
      const optConcat = '''
function main(config) {
  const p = config?.['po' + 'rt'];
  return config;
}
''';
      expect(analyzeScriptPurity(optConcat).purity, ScriptPurity.unprovable);

      // F4-08-D: config?.[obj?.[key]] (nested optional chaining computed access) -> unprovable
      const optNested = '''
function main(config) {
  const obj = { k: 'rules' };
  const key = 'k';
  const v = config?.[obj?.[key]];
  return config;
}
''';
      expect(analyzeScriptPurity(optNested).purity, ScriptPurity.unprovable);

      // F4-08-E: optional-chaining unverified method/call, reflective optional key, tagged templates
      const optUnverifiedMethod = '''
function main(config) {
  config.rules?.evilMethod?.();
  return config;
}
''';
      const optReflective = '''
function main(config) {
  return config?.['__proto__'];
}
''';
      const taggedTpl = '''
function main(config) {
  function tag(s) { return s; }
  tag`port`;
  return config;
}
''';
      for (final s in [optUnverifiedMethod, optReflective, taggedTpl]) {
        final r = analyzeScriptPurity(s);
        expect(r.isPure, isFalse, reason: 'must NOT be classified provenPure:\n$s');
      }

      // F4-08-F: unparseable / malformed JS syntax NEVER defaults to provenPure
      for (final bad in [
        'function main(config) { config?. + 1; return config; }',
        'function main(config) { @@invalid; return config; }',
        'function main(config) { config.rules.push("a"; return config; }',
        'function main(config) { #privateField; return config; }',
      ]) {
        final r = analyzeScriptPurity(bad);
        expect(r.purity, ScriptPurity.unprovable, reason: 'malformed syntax must be unprovable:\n$bad');
      }

      // Sanity: legitimate pure optional chaining still proves pure!
      const pureOpt = '''
function main(config) {
  config?.rules?.unshift('DOMAIN,example.com,DIRECT');
  const first = config?.['rules']?.[0];
  if (first) config.rules.push('DOMAIN,ok.com,DIRECT');
  return config;
}
''';
      expect(analyzeScriptPurity(pureOpt).purity, ScriptPurity.provenPure);
    });
  });
}
