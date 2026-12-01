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
  });
}
