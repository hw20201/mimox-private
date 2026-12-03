// M2-PLAN-01 (data contract §3, D2: DATA-03, DATA-04): a frozen input
// compiles to a semantic plan whose id does not move with runtime bindings,
// keeps every order that matters, and replays a script's recorded output
// instead of running it again. Pure functions only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/compile_plan.dart';
import 'package:mimox/domain/engine_capability.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/overrides.dart';
import 'package:mimox/domain/xray.dart';
import 'package:mimox/l10n/l10n.dart';
import 'package:yaml/yaml.dart';

GenNode node(int id, String name, {Map<String, Object?>? xray}) => GenNode(
  id: id,
  displayName: name,
  xray: xray,
  spec: {
    'name': name,
    'type': 'trojan',
    'server': 'n$id.example.com',
    'port': 443,
    'password': 'p$id',
  },
);

const _vless = {
  'protocol': 'vless',
  'settings': {
    'vnext': [
      {
        'address': 'x.example.com',
        'port': 443,
        'users': [
          {'id': '00000000-0000-0000-0000-000000000000'},
        ],
      },
    ],
  },
};

/// DATA-03 sample: duplicate display names, an Xray node, nested groups,
/// DIRECT / REJECT targets, prepended and appended rules.
GenInput sample({
  ManagedSettings managed = const ManagedSettings(),
  List<String>? rules,
  Map<String, Object?>? extra,
  bool withXray = true,
}) => GenInput(
  baseExtra: extra ?? const {'log-level': 'info', 'unified-delay': true},
  nodes: [
    node(1, 'HK'),
    node(2, 'HK'),
    node(3, 'JP'),
    node(4, 'XR', xray: withXray ? _vless : null),
  ],
  groups: [
    GenGroup(
      name: 'Auto',
      spec: const {'type': 'url-test', 'url': 'http://t/', 'interval': 300},
      members: const [NodeRef(1), NodeRef(2), NodeRef(3)],
    ),
    GenGroup(
      name: 'Proxy',
      spec: const {'type': 'select'},
      members: const [GroupRef('Auto'), NodeRef(4), BuiltinRef('DIRECT')],
    ),
  ],
  prependRules: const ['DOMAIN,ads.example.com,REJECT'],
  rules:
      rules ??
      const ['DOMAIN-SUFFIX,cn,DIRECT', 'GEOIP,CN,DIRECT', 'MATCH,Proxy'],
  appendRules: const [],
  managed: managed,
);

const _layers = (s: 'static', o: 'override', f: 'final');

Future<FrozenOutcome> compile(
  FrozenCompile f, {
  Map<int, XrayEndpoint>? xray,
  ScriptRunner? script,
}) => compileFrozen(
  f,
  xray: xray,
  script: script,
  staticLayer: _layers.s,
  overrideLayer: _layers.o,
  finalLayer: _layers.f,
);

FrozenCompile freeze(
  GenInput i, {
  List<OverrideItem> overrides = const [],
  String profile = 'P',
}) => FrozenCompile.freeze(i, i.managed).withOverrides(overrides, profile);

Future<SemanticPlan> planFor(
  FrozenCompile f, {
  Map<int, XrayEndpoint>? xray,
  ScriptRunner? script,
}) async {
  final out = await compile(f, xray: xray, script: script);
  expect(out.ok, isTrue, reason: '${out.layer}: ${out.error}');
  return planOf(out.gen);
}

OverrideItem merge(int id, String yaml, {int priority = 0}) => OverrideItem(
  id: id,
  name: 'm$id',
  kind: OverrideKind.merge,
  content: yaml,
  priority: priority,
);

OverrideItem script(int id, String js) =>
    OverrideItem(id: id, name: 's$id', kind: OverrideKind.script, content: js);

Future<ShadowReport> shadow(
  FrozenCompile f,
  GenResult? oldGen,
  ScriptTape tape, {
  Map<int, XrayEndpoint>? xray,
  String? oldLayer,
  String? oldError,
}) => shadowCompare(
  frozen: f,
  tape: tape,
  oldGen: oldGen,
  oldLayer: oldLayer,
  oldError: oldError,
  xray: xray,
  staticLayer: _layers.s,
  overrideLayer: _layers.o,
  finalLayer: _layers.f,
);

void main() {
  const lan = ManagedSettings(
    mixedPort: 7890,
    allowLan: true,
    lanUser: 'u',
    lanPassword: 'secret-1',
  );
  const xrayA = {4: XrayEndpoint(41001, 'mxaaaa', 'passaaaa')};
  const xrayB = {4: XrayEndpoint(52002, 'mxbbbb', 'passbbbb')};

  group('D2: one plan for one input', () {
    test('compiling the same input again gives the same plan id', () async {
      final a = await planFor(freeze(sample(managed: lan)), xray: xrayA);
      final b = await planFor(freeze(sample(managed: lan)), xray: xrayA);
      expect(a.planId, b.planId);
      expect(a.bindings, b.bindings);
    });

    test(
      'ports and credentials change: same plan, other bindings, each verified',
      () async {
        final a = await planFor(freeze(sample(managed: lan)), xray: xrayA);
        final b = await planFor(
          freeze(
            sample(
              managed: const ManagedSettings(
                mixedPort: 17890,
                allowLan: true,
                lanUser: 'u',
                lanPassword: 'secret-2',
              ),
            ),
          ),
          xray: xrayB,
        );
        expect(b.planId, a.planId);
        expect(a.bindings['managed.mixed-port'], 7890);
        expect(b.bindings['managed.mixed-port'], 17890);
        expect(a.bindings['managed.authentication'], ['u:secret-1']);
        expect(a.bindings['xray.4.port'], 41001);
        expect(b.bindings['xray.4.port'], 52002);
        expect(b.bindings['xray.4.user'], 'mxbbbb');
        expect(a.unbound, isEmpty);
        expect(verifyBindings(a.bindings), isEmpty);
        // The plan text holds none of the binding values.
        final text = canonicalJson(a.body);
        for (final secret in ['41001', 'mxaaaa', 'passaaaa', 'secret-1']) {
          expect(text, isNot(contains(secret)), reason: secret);
        }
      },
    );

    test('plan and bindings give back the deployed config exactly', () async {
      final out = await compile(freeze(sample(managed: lan)), xray: xrayA);
      final p = planOf(out.gen);
      final deployed = SemanticPlan.extract(
        p.materialize(),
        xrayNodesOf(out.gen),
      );
      expect(
        canonicalEquals(
          p.materialize(),
          canonical(planOf(out.gen).materialize()),
        ),
        isTrue,
      );
      expect(deployed.planId, p.planId);
      // Rebinding is by slot, never by searching the text.
      final moved = p.materialize({...p.bindings, 'xray.4.port': 52002});
      final proxy = (moved['proxies'] as List).cast<Map>().singleWhere(
        (x) => x['name'] == 'XR',
      );
      expect(proxy['port'], 52002);
      final inbound =
          ((moved[xrayPluginKey] as Map)['inbounds'] as List).single as Map;
      expect(inbound['port'], 52002);
      expect(() => p.materialize(const {}), throwsStateError);
    });

    test(
      'an override writing managed fields does not change the plan',
      () async {
        final plain = await planFor(freeze(sample(managed: lan)), xray: xrayA);
        final withManaged = await planFor(
          freeze(
            sample(managed: lan),
            overrides: [
              merge(1, '''
mixed-port: 1234
port: 2345
secret: leaked
external-controller: 0.0.0.0:9090
allow-lan: false
listeners: [{name: x, type: http, port: 3456}]
x-mimox-xray: {inbounds: []}
'''),
            ],
          ),
          xray: xrayA,
        );
        expect(withManaged.planId, plain.planId);
        expect(withManaged.bindings, plain.bindings);
      },
    );

    test('key order does not matter; rule order does', () async {
      final a = await planFor(
        freeze(
          sample(extra: const {'log-level': 'info', 'unified-delay': true}),
        ),
      );
      final b = await planFor(
        freeze(
          sample(extra: const {'unified-delay': true, 'log-level': 'info'}),
        ),
      );
      expect(b.planId, a.planId);

      final swapped = await planFor(
        freeze(
          sample(
            rules: const [
              'GEOIP,CN,DIRECT',
              'DOMAIN-SUFFIX,cn,DIRECT',
              'MATCH,Proxy',
            ],
          ),
        ),
      );
      expect(swapped.planId, isNot(a.planId));
      expect(diffPaths(a.body, swapped.body), ['rules[1]', 'rules[2]']);
    });

    test('bindings are checked on their own: a shared port is reported', () {
      expect(
        verifyBindings({
          'managed.mixed-port': 7890,
          'xray.4.port': 7890,
          'xray.4.user': 'u',
          'xray.4.pass': 'p',
        }),
        ['xray.4.port: same port as managed.mixed-port'],
      );
      expect(
        verifyBindings({'managed.mixed-port': 0, 'xray.4.user': ''}),
        containsAll(['managed.mixed-port: not a port', 'xray.4.user: empty']),
      );
    });
  });

  group('DATA-03: fixed sample', () {
    test('names, ids, order and DIRECT / REJECT targets stay put', () async {
      final out = await compile(freeze(sample()), xray: xrayA);
      expect(out.ok, isTrue);
      expect(out.gen.nameByNodeId, {1: 'HK', 2: 'HK ②', 3: 'JP', 4: 'XR'});
      final p = planOf(out.gen);
      expect(p.body['rules'], [
        'DOMAIN,ads.example.com,REJECT',
        'DOMAIN-SUFFIX,cn,DIRECT',
        'GEOIP,CN,DIRECT',
        'MATCH,Proxy',
      ]);
      final groups = (p.body['proxy-groups'] as List).cast<Map>();
      expect([for (final g in groups) g['name']], ['Auto', 'Proxy']);
      expect(groups[1]['proxies'], ['Auto', 'XR', 'DIRECT']);
      expect(groups[0]['proxies'], ['HK', 'HK ②', 'JP']);
      // The same sample compiled again is the same plan, field for field.
      final again = planOf((await compile(freeze(sample()), xray: xrayA)).gen);
      expect(diffPaths(p.body, again.body), isEmpty);
    });

    test(
      'overrides of the same priority apply in their stored order',
      () async {
        final first = merge(1, 'rules-extra: a', priority: 5);
        final second = merge(2, 'rules-extra: b', priority: 5);
        final ab = await planFor(freeze(sample(), overrides: [first, second]));
        final ab2 = await planFor(freeze(sample(), overrides: [first, second]));
        final ba = await planFor(freeze(sample(), overrides: [second, first]));
        expect(ab.body['rules-extra'], 'b', reason: 'the later one wins');
        expect(ab2.planId, ab.planId);
        expect(ba.body['rules-extra'], 'a');
        expect(ba.planId, isNot(ab.planId));
      },
    );
  });

  group('DATA-04: scripts run once; the shadow replays them', () {
    test('a script whose output changes every run: shadow compares the recorded run', () async {
      var runs = 0;
      Future<ScriptOutcome> real(
        String js,
        Map<String, Object?> cfg,
        String name,
      ) async {
        runs++;
        return ScriptOutcome(
          config: {
            ...cfg,
            'x-run': runs,
            'x-time': DateTime.now().microsecondsSinceEpoch,
          },
        );
      }

      final f = freeze(sample(withXray: false), overrides: [script(9, 'main')]);
      final tape = ScriptTape();
      final old = await compile(f, script: tape.record(real));
      expect(old.ok, isTrue, reason: '${old.error}');
      expect(runs, 1);

      final report = await shadow(f, old.gen, tape);
      expect(runs, 1, reason: 'the shadow never runs the script');
      expect(report.agrees, isTrue, reason: '$report');
      expect(report.scriptsRecorded, 1);
      expect(report.bindingIndependence, BindingIndependence.proven);
      expect(report.checkedBindings, ['managed']);
      expect(
        report.compatReason,
        isNull,
        reason: 'no Xray node: the script cannot see a binding',
      );
    });

    test('a script that copies the Xray local port elsewhere stays on the compatible path', () async {
      Future<ScriptOutcome> real(
        String js,
        Map<String, Object?> cfg,
        String name,
      ) async {
        final xr = (cfg['proxies'] as List).cast<Map>().singleWhere(
          (p) => p['name'] == 'XR',
        );
        return ScriptOutcome(config: {...cfg, 'x-copied-port': xr['port']});
      }

      final f = freeze(sample(managed: lan), overrides: [script(9, 'main')]);
      final tape = ScriptTape();
      final old = await compile(f, xray: xrayA, script: tape.record(real));
      expect(old.ok, isTrue);
      final report = await shadow(f, old.gen, tape, xray: xrayA);
      expect(report.compatReason, contains('Xray local endpoints'));
      expect(report.checkedBindings, [
        'managed',
      ], reason: 'Xray endpoints are not rebound');
      expect(
        report.samePlan,
        isTrue,
        reason: 'the same recorded output on both sides',
      );
      expect(report.agrees, isTrue, reason: '$report');
      // The copied value is part of the plan: rebinding would not reach it.
      expect(planOf(old.gen).body['x-copied-port'], 41001);
    });

    test(
      'a shadow input the recorded run never saw is reported, not run',
      () async {
        final f = freeze(sample(), overrides: [script(9, 'main')]);
        final tape = ScriptTape();
        final old = await compile(
          f,
          script: tape.record((js, cfg, n) async => ScriptOutcome(config: cfg)),
        );
        final other = freeze(
          sample(rules: const ['MATCH,DIRECT']),
          overrides: [script(9, 'main')],
        );
        final report = await shadow(other, old.gen, tape);
        expect(report.agrees, isFalse);
        expect(report.error, contains('TapeMiss'));
      },
    );

    test('a script that fails fails the same way on both sides', () async {
      final f = freeze(sample(), overrides: [script(9, 'main')]);
      final tape = ScriptTape();
      final old = await compile(
        f,
        script: tape.record(
          (js, cfg, n) async => const ScriptOutcome(error: 'boom'),
        ),
      );
      expect(old.layer, _layers.o);
      final report = await shadow(
        f,
        old.gen,
        tape,
        oldLayer: old.layer,
        oldError: old.error,
      );
      // Round 2, P1-01: two failures are compared as failures, never as a plan.
      expect(report.failedAlike, isTrue, reason: '$report');
      expect(report.agrees, isFalse);
      expect(report.newLayer, _layers.o);
    });
  });

  group('shadow comparison finds what it should', () {
    test('an input changed after freezing shows up as plan paths', () async {
      final f = freeze(sample());
      final oldGen = (await compile(
        freeze(sample(rules: const ['MATCH,DIRECT'])),
      )).gen;
      final report = await shadow(f, oldGen, ScriptTape());
      expect(report.agrees, isFalse);
      expect(report.differences, isNotEmpty);
      expect(report.differences.first, startsWith('rules'));
    });

    test('an override that moves the Xray proxy leaves its binding unbound and dependent', () async {
      // Every proxy kept, but the Xray one now points at 127.0.0.2 with its
      // port and account written out literally.
      final base = await compile(freeze(sample(managed: lan)), xray: xrayA);
      final proxies = [
        for (final p in (base.gen.config['proxies'] as List).cast<Map>())
          p['name'] == 'XR' ? {...p, 'server': '127.0.0.2'} : p,
      ];
      final f = freeze(
        sample(managed: lan),
        overrides: [
          merge(3, jsonEncode({'proxies': proxies})),
        ],
      );
      final old = await compile(f, xray: xrayA);
      expect(old.ok, isTrue, reason: '${old.error}');
      final report = await shadow(f, old.gen, ScriptTape(), xray: xrayA);
      expect(report.unbound, [contains('xray.4')]);
      expect(report.bindingIndependence, BindingIndependence.dependent);
      expect(report.agrees, isFalse);
      expect('$report', contains('plan depends on bindings'));
    });

    test(
      'the comparison runs on another isolate with the same result',
      () async {
        Future<ScriptOutcome> real(
          String js,
          Map<String, Object?> cfg,
          String name,
        ) async => ScriptOutcome(config: {...cfg, 'x-script': 1});
        final f = freeze(sample(managed: lan), overrides: [script(9, 'main')]);
        final tape = ScriptTape();
        final old = await compile(f, xray: xrayA, script: tape.record(real));
        final job = ShadowJob(
          frozen: f,
          tape: tape,
          oldGen: old.gen,
          oldLayer: null,
          xray: xrayA,
          staticLayer: _layers.s,
          overrideLayer: _layers.o,
          finalLayer: _layers.f,
          english: false,
        );
        final here = await job.run();
        final there = await job.runIsolated();
        expect(there.error, isNull);
        expect(there.agrees, isTrue, reason: '$there');
        expect(there.oldPlanId, here.oldPlanId);
        expect(there.inputDigest, here.inputDigest);
      },
    );

    test('the frozen input is a copy: later edits to the old objects do not reach it', () async {
      final spec = <String, Object?>{
        'name': 'A',
        'type': 'trojan',
        'server': 'a.example.com',
        'port': 443,
        'password': 'p',
      };
      final input = GenInput(
        nodes: [GenNode(id: 1, displayName: 'A', spec: spec)],
        groups: [
          GenGroup(
            name: 'P',
            spec: const {'type': 'select'},
            members: const [NodeRef(1)],
          ),
        ],
        rules: const ['MATCH,P'],
      );
      final f = FrozenCompile.freeze(input, input.managed);
      final before = f.digest;
      spec['server'] = 'changed.example.com';
      expect(f.digest, before);
      expect(f.input.nodes.single.spec['server'], 'a.example.com');
    });
  });

  // M1/M2 final audit, item 6.
  group('the frozen input keeps why a node cannot run', () {
    const issue = EngineIssue(
      backend: Backend.xray,
      stage: EngineStage.static,
      code: EngineIssueCode.engineUnsupported,
      nodeId: 1,
      field: 'dialer-proxy',
      usable: {Backend.mihomo},
    );

    test('every field survives freezing', () {
      final input = GenInput(
        nodes: [
          GenNode(id: 1, displayName: 'A', spec: const {'name': 'A', 'type': 'vless'}, unavailable: issue),
        ],
        groups: const [],
      );
      final back = FrozenCompile.freeze(input, input.managed).input.nodes.single.unavailable!;
      expect(back.toJson(), issue.toJson());
      expect(back.usable, {Backend.mihomo});
    });

    test('a code this version does not know is refused, never read as another', () {
      expect(() => EngineIssue.fromJson({...issue.toJson(), 'code': 'from_the_future'}), throwsStateError);
      expect(() => EngineIssue.fromJson({...issue.toJson(), 'backend': 'sing-box'}), throwsArgumentError);
    });
  });

  group('P1-01: the independence check really moves the bindings', () {
    test('withManaged changes a compile without overrides', () async {
      final f = freeze(sample(managed: lan, withXray: false));
      expect(f.overrides, isEmpty);
      final moved = f.withManaged(perturbManaged(f.managed));
      expect(
        moved.input.managed.mixedPort,
        7891,
        reason: 'one source for the managed settings',
      );
      final a = await planFor(f);
      final b = await planFor(moved);
      expect(a.bindings['managed.mixed-port'], 7890);
      expect(b.bindings['managed.mixed-port'], 7891);
      expect(a.bindings['managed.authentication'], ['u:secret-1']);
      expect(b.bindings['managed.authentication'], ['u:secret-1-other']);
      expect(b.planId, a.planId);
      expect(b.bindings, isNot(a.bindings));
    });

    test(
      'no overrides: mixed-port and LAN authentication moved, proven',
      () async {
        final f = freeze(sample(managed: lan));
        final old = await compile(f, xray: xrayA);
        final report = await shadow(f, old.gen, ScriptTape(), xray: xrayA);
        expect(report.bindingIndependence, BindingIndependence.proven);
        expect(report.unperturbed, isEmpty);
        expect(report.checkedBindings, ['managed', 'xray']);
        expect(report.agrees, isTrue, reason: '$report');
      },
    );

    test('a perturbation that moves nothing is not proven', () async {
      final f = freeze(sample(managed: lan, withXray: false));
      final old = await compile(f);
      final report = await shadowCompare(
        frozen: f,
        tape: ScriptTape(),
        oldGen: old.gen,
        oldLayer: null,
        xray: null,
        staticLayer: _layers.s,
        overrideLayer: _layers.o,
        finalLayer: _layers.f,
        perturb: (m) => m,
      );
      expect(report.planConsistent, isTrue);
      expect(report.bindingIndependence, BindingIndependence.notChecked);
      expect(
        report.unperturbed,
        containsAll(['managed.mixed-port', 'managed.authentication']),
      );
      expect(report.agrees, isFalse);
      expect('$report', contains('not perturbed managed.mixed-port'));
    });

    test(
      'a perturbation that misses one binding names it and proves nothing',
      () async {
        final f = freeze(sample(managed: lan, withXray: false));
        final old = await compile(f);
        final report = await shadowCompare(
          frozen: f,
          tape: ScriptTape(),
          oldGen: old.gen,
          oldLayer: null,
          xray: null,
          staticLayer: _layers.s,
          overrideLayer: _layers.o,
          finalLayer: _layers.f,
          perturb: (m) => ManagedSettings(
            mixedPort: m.mixedPort + 1,
            allowLan: m.allowLan,
            lanUser: m.lanUser,
            lanPassword: m.lanPassword,
          ),
        );
        expect(report.unperturbed, ['managed.authentication']);
        expect(report.bindingIndependence, BindingIndependence.notChecked);
        expect(report.agrees, isFalse);
      },
    );
  });

  group('P2-01: same-priority overrides keep their stored order', () {
    test('40 script overrides of one priority run in stored order, whatever the sort', () async {
      final order = <String>[];
      final items = [
        for (var i = 1; i <= 40; i++)
          OverrideItem(
            id: i,
            name: 's$i',
            kind: OverrideKind.script,
            content: '$i',
            priority: i % 3 == 0 ? 1 : 0,
          ),
      ];
      await applyOverrides(
        const {'rules': <Object?>[]},
        items,
        profileName: 'P',
        script: (js, cfg, n) async {
          order.add(js);
          return ScriptOutcome(config: cfg);
        },
      );
      expect(order, [
        for (var i = 1; i <= 40; i++)
          if (i % 3 != 0) '$i',
        for (var i = 1; i <= 40; i++)
          if (i % 3 == 0) '$i',
      ]);
      // Reversing the stored order reverses each priority's run order.
      order.clear();
      await applyOverrides(
        const {'rules': <Object?>[]},
        items.reversed.toList(),
        profileName: 'P',
        script: (js, cfg, n) async {
          order.add(js);
          return ScriptOutcome(config: cfg);
        },
      );
      expect(order, [
        for (var i = 40; i >= 1; i--)
          if (i % 3 != 0) '$i',
        for (var i = 40; i >= 1; i--)
          if (i % 3 == 0) '$i',
      ]);
    });
  });

  group('P2-02: the config\'s own x-mimox-slot keys are never slots', () {
    test(
      'user extension fields with the marker round-trip and are not rebound',
      () async {
        final extra = <String, Object?>{
          'log-level': 'info',
          'x-ext': {slotKey: 'managed.mixed-port'},
          'x-list': [
            {slotKey: 'xray.4.port'},
            {'$slotKey~': 'already escaped-looking', slotKey: 'two keys'},
          ],
          slotKey: 'top',
          '$slotKey~~': 3,
        };
        final f = freeze(sample(managed: lan, extra: extra));
        final old = await compile(f, xray: xrayA);
        expect(old.ok, isTrue, reason: '${old.error}');
        final deployed = planOf(old.gen);
        final config = plainYaml(old.gen.yaml!);
        expect(config['x-ext'], {
          slotKey: 'managed.mixed-port',
        }, reason: 'the user map is in the deployed config');

        expect(
          canonicalEquals(deployed.materialize(), config),
          isTrue,
          reason: 'exact round trip',
        );
        final rebound = deployed.materialize({
          ...deployed.bindings,
          'managed.mixed-port': 1234,
          'xray.4.port': 4321,
        });
        expect(rebound['mixed-port'], 1234);
        expect(rebound['x-ext'], {
          slotKey: 'managed.mixed-port',
        }, reason: 'not a slot');
        expect((rebound['x-list'] as List).first, {slotKey: 'xray.4.port'});
        expect(rebound[slotKey], 'top');
        expect(rebound['$slotKey~~'], 3);
        expect(deployed.unbound, isEmpty);

        final report = await shadow(f, old.gen, ScriptTape(), xray: xrayA);
        expect(report.roundTrip, isTrue);
        expect(report.agrees, isTrue, reason: '$report');
      },
    );
  });

  group('P2-03: binding validity apart from plan consistency', () {
    test('LAN authentication: structure and both parts checked', () {
      expect(
        verifyBindings({
          'managed.authentication': ['u:p'],
        }),
        isEmpty,
      );
      expect(verifyBindings({'managed.authentication': 'u:p'}), [
        'managed.authentication: not a list of accounts',
      ]);
      expect(verifyBindings({'managed.authentication': <Object?>[]}), [
        'managed.authentication: not a list of accounts',
      ]);
      expect(
        verifyBindings({
          'managed.authentication': ['nopass', 7, ':p', 'u:'],
        }),
        [
          'managed.authentication[0]: not user:password',
          'managed.authentication[1]: not user:password',
          'managed.authentication[2]: empty user',
          'managed.authentication[3]: empty password',
        ],
      );
    });

    test(
      'an invalid binding: plan consistent, bindings not valid, no full pass',
      () async {
        const empty = ManagedSettings(
          mixedPort: 7890,
          allowLan: true,
          lanUser: 'u',
          lanPassword: '',
        );
        final f = freeze(sample(managed: empty, withXray: false));
        final old = await compile(f);
        final report = await shadow(f, old.gen, ScriptTape());
        expect(report.planConsistent, isTrue);
        expect(report.bindingIndependence, BindingIndependence.proven);
        expect(report.bindingsValid, isFalse);
        expect(report.bindingIssues, [
          'managed.authentication[0]: empty password',
        ]);
        expect(report.agrees, isFalse);
        expect(
          '$report',
          contains('invalid binding managed.authentication[0]: empty password'),
        );
        expect(
          '$report',
          isNot(contains('u:')),
          reason: 'no binding values in the report',
        );
      },
    );

    test('an unbound binding is shown, never passed', () async {
      final base = await compile(freeze(sample(managed: lan)), xray: xrayA);
      final proxies = [
        for (final p in (base.gen.config['proxies'] as List).cast<Map>())
          p['name'] == 'XR' ? {...p, 'server': '127.0.0.2'} : p,
      ];
      final f = freeze(
        sample(managed: lan),
        overrides: [
          merge(3, jsonEncode({'proxies': proxies})),
        ],
      );
      final old = await compile(f, xray: xrayA);
      final report = await shadow(f, old.gen, ScriptTape(), xray: xrayA);
      expect(report.bindingsValid, isFalse);
      expect('$report', contains('unbound xray.4'));
      expect(report.agrees, isFalse);
    });
  });

  group('round 2 P1-01: failed compiles are compared as failures', () {
    // Each side's failure: the old one as the old path reported it, the
    // shadow one from the frozen input.
    Future<ShadowReport> failures(
      GenInput oldInput,
      GenInput newInput, {
      List<OverrideItem> oldOverrides = const [],
      List<OverrideItem> newOverrides = const [],
    }) async {
      final old = await compile(freeze(oldInput, overrides: oldOverrides));
      return shadow(
        freeze(newInput, overrides: newOverrides),
        old.gen,
        ScriptTape(),
        oldLayer: old.layer,
        oldError: old.error,
      );
    }

    test(
      'static check fails on both sides with different errors: not consistent',
      () async {
        final r = await failures(
          sample(rules: const ['MATCH,Missing-secret-a']),
          sample(rules: const ['MATCH,Missing-secret-b']),
        );
        expect(r.oldLayer, _layers.s);
        expect(r.newLayer, _layers.s);
        expect(r.oldPlanId, isNull);
        expect(r.newPlanId, isNull);
        expect(r.samePlan, isFalse, reason: 'two null plan ids are no plan');
        expect(r.planConsistent, isFalse);
        expect(r.failedAlike, isFalse);
        expect(r.agrees, isFalse);
        expect(r.oldFailure, isNot(r.newFailure));
        expect('$r', contains('failure ${_layers.s}'));
        expect('$r', isNot(contains('agrees')));
        expect(
          '$r',
          isNot(contains('secret')),
          reason: 'errors only as fingerprints',
        );
      },
    );

    test(
      'overrides fail on both sides with different errors: not consistent',
      () async {
        final r = await failures(
          sample(),
          sample(),
          oldOverrides: [merge(1, 'rules: [unclosed-secret-a')],
          newOverrides: [merge(1, 'rules: {broken: secret-b')],
        );
        expect(r.oldLayer, _layers.o);
        expect(r.newLayer, _layers.o);
        expect(r.failedAlike, isFalse);
        expect(r.agrees, isFalse);
        expect(r.oldFailure, isNot(r.newFailure));
        expect('$r', isNot(contains('secret')));
      },
    );

    test(
      'the same error on both sides: failed alike, still not a pass',
      () async {
        final r = await failures(
          sample(rules: const ['MATCH,Missing']),
          sample(rules: const ['MATCH,Missing']),
        );
        expect(r.failedAlike, isTrue);
        expect(r.oldFailure, r.newFailure);
        expect(r.samePlan, isFalse);
        expect(r.agrees, isFalse);
        expect('$r', startsWith('shadow failed alike: ${_layers.s}'));
        expect('$r', isNot(contains('agrees (null)')));
      },
    );

    test('one side compiles, the other fails: differs both ways', () async {
      final a = await failures(
        sample(),
        sample(rules: const ['MATCH,Missing']),
      );
      expect(a.oldLayer, isNull);
      expect(a.oldPlanId, isNotNull);
      expect(a.newLayer, _layers.s);
      expect(a.agrees, isFalse);
      expect(a.failedAlike, isFalse);
      expect('$a', contains('outcome compiled → ${_layers.s}'));

      final b = await failures(
        sample(rules: const ['MATCH,Missing']),
        sample(),
      );
      expect(b.newPlanId, isNotNull);
      expect(b.agrees, isFalse);
      expect(b.failedAlike, isFalse);
      expect('$b', contains('outcome ${_layers.s} → compiled'));
    });
  });

  group('round 2 P1-02: the tape is the ordered list of real calls', () {
    // A real script runner: counts calls, returns what [answer] says for
    // call n (1-based).
    (ScriptRunner, List<int>) runner(
      Map<String, Object?> Function(int n, Map<String, Object?> cfg) answer,
    ) {
      final calls = <int>[];
      return (
        (js, cfg, name) async {
          calls.add(calls.length + 1);
          return ScriptOutcome(config: answer(calls.length, cfg));
        },
        calls,
      );
    }

    test(
      'A + F: two calls with the same script and input are two records',
      () async {
        final (real, calls) = runner((n, cfg) => cfg);
        final f = freeze(
          sample(withXray: false),
          overrides: [script(1, 'same'), script(2, 'same')],
        );
        final tape = ScriptTape();
        final old = await compile(f, script: tape.record(real));
        expect(old.ok, isTrue);
        expect(calls, [1, 2]);
        expect(tape.length, 2);
        expect(
          tape.records[0].inputDigest,
          tape.records[1].inputDigest,
          reason: 'same script, same input',
        );
        final r = await shadow(f, old.gen, tape);
        expect(calls, [1, 2], reason: 'the shadow ran nothing');
        expect(r.scriptsRecorded, 2, reason: 'calls, not distinct inputs');
        expect(r.scriptsReplayed, 2);
        expect(r.agrees, isTrue, reason: '$r');
      },
    );

    test(
      'B: the first call leaves the config, the second changes it',
      () async {
        final (real, calls) = runner(
          (n, cfg) => n == 1 ? cfg : {...cfg, 'x-second': true},
        );
        final f = freeze(
          sample(withXray: false),
          overrides: [script(1, 'same'), script(2, 'same')],
        );
        final tape = ScriptTape();
        final old = await compile(f, script: tape.record(real));
        expect(planOf(old.gen).body['x-second'], isTrue);
        final r = await shadow(f, old.gen, tape);
        expect(
          r.error,
          isNull,
          reason: 'call 1 replays call 1, call 2 replays call 2',
        );
        expect(r.agrees, isTrue, reason: '$r');
      },
    );

    test(
      'C: two real calls answer differently; each is replayed in its place',
      () async {
        final (real, calls) = runner(
          (n, cfg) => {
            ...cfg,
            'x-run-$n': DateTime.now().microsecondsSinceEpoch + n,
          },
        );
        final f = freeze(
          sample(withXray: false),
          overrides: [script(1, 'a'), script(2, 'b')],
        );
        final tape = ScriptTape();
        final old = await compile(f, script: tape.record(real));
        final r = await shadow(f, old.gen, tape);
        expect(r.agrees, isTrue, reason: '$r');
        expect(r.newPlanId, r.oldPlanId);
        expect(calls, [1, 2]);
      },
    );

    test(
      'D: one tape, independent replays: each session starts at the first call',
      () async {
        final (real, _) = runner((n, cfg) => {...cfg, 'x-run': n});
        final f = freeze(
          sample(withXray: false),
          overrides: [script(1, 'same'), script(2, 'same')],
        );
        final tape = ScriptTape();
        final old = await compile(f, script: tape.record(real));
        final first = await shadow(f, old.gen, tape);
        final second = await shadow(f, old.gen, tape);
        expect(first.agrees, isTrue, reason: '$first');
        expect(second.agrees, isTrue, reason: '$second');
        expect(second.oldPlanId, first.oldPlanId);

        final (fresh, _) = runner((n, cfg) => {...cfg, 'x-run': n});
        final direct = ScriptTape();
        final rec = direct.record(fresh);
        await rec('same', const {'k': 1}, 'P');
        await rec('same', const {'k': 1}, 'P');
        final s1 = direct.session(), s2 = direct.session();
        expect(
          (await s1.runner('same', const {'k': 1}, 'P')).config?['x-run'],
          1,
        );
        expect(
          (await s1.runner('same', const {'k': 1}, 'P')).config?['x-run'],
          2,
        );
        expect(s1.consumed, 2);
        expect(s2.consumed, 0, reason: 'a session has its own cursor');
        expect(
          (await s2.runner('same', const {'k': 1}, 'P')).config?['x-run'],
          1,
        );
      },
    );

    test(
      'a call out of order or with another input is a miss naming the call',
      () async {
        final (real, _) = runner((n, cfg) => {...cfg, 'x-run': n});
        final tape = ScriptTape();
        final rec = tape.record(real);
        await rec('a', const {'k': 1}, 'P');
        await rec('b', const {'k': 2}, 'P');

        final swapped = tape.session();
        await expectLater(
          swapped.runner('b', const {'k': 2}, 'P'),
          throwsA(
            isA<TapeMiss>().having(
              (e) => e.message,
              'message',
              contains('call #1'),
            ),
          ),
        );

        final other = tape.session();
        await other.runner('a', const {'k': 1}, 'P');
        await expectLater(
          other.runner('b', const {'k': 3}, 'P'),
          throwsA(
            isA<TapeMiss>().having(
              (e) => e.message,
              'message',
              contains('call #2: input differs'),
            ),
          ),
        );

        final extra = tape.session();
        await extra.runner('a', const {'k': 1}, 'P');
        await extra.runner('b', const {'k': 2}, 'P');
        await expectLater(
          extra.runner('c', const {}, 'P'),
          throwsA(
            isA<TapeMiss>().having(
              (e) => e.message,
              'message',
              contains('only 2'),
            ),
          ),
        );
      },
    );

    test('a replay that misses is reported, never passed', () async {
      final (real, _) = runner((n, cfg) => cfg);
      final f = freeze(sample(withXray: false), overrides: [script(1, 'a')]);
      final tape = ScriptTape();
      final old = await compile(f, script: tape.record(real));
      final more = freeze(
        sample(withXray: false),
        overrides: [script(1, 'a'), script(2, 'b')],
      );
      final r = await shadow(more, old.gen, tape);
      expect(r.error, contains('TapeMiss'));
      expect(r.agrees, isFalse);
      expect(r.scriptsRecorded, 1);
    });

    test('E: bindings moved under a script that sees Xray endpoints: compatible path, managed proven', () async {
      final (real, calls) = runner((n, cfg) => cfg);
      final f = freeze(
        sample(managed: lan),
        overrides: [script(1, 'a'), script(2, 'a')],
      );
      final tape = ScriptTape();
      final old = await compile(f, xray: xrayA, script: tape.record(real));
      final r = await shadow(f, old.gen, tape, xray: xrayA);
      expect(calls, [1, 2]);
      expect(r.compatReason, contains('Xray local endpoints'));
      expect(r.checkedBindings, ['managed']);
      expect(
        r.bindingIndependence,
        BindingIndependence.proven,
        reason: 'the perturbed replay started at call 1 again',
      );
      expect(r.agrees, isTrue, reason: '$r');
    });

    test('E: replaying under moved Xray endpoints is a miss (why such a config is never rebound)', () async {
      final (real, calls) = runner((n, cfg) => cfg);
      final f = freeze(sample(managed: lan), overrides: [script(1, 'a')]);
      final tape = ScriptTape();
      await compile(f, xray: xrayA, script: tape.record(real));
      // The script's input holds the Xray proxy's local port: with other
      // endpoints call 1 gets another input and the replay refuses it.
      final session = tape.session();
      await expectLater(
        compile(f, xray: xrayB, script: session.runner),
        throwsA(
          isA<TapeMiss>().having(
            (e) => e.message,
            'message',
            contains('call #1: input differs'),
          ),
        ),
      );
      expect(session.consumed, 0);
      expect(calls, [1], reason: 'nothing ran again');
      // Moving only the managed bindings, which no script sees, replays fine.
      final managed = tape.session();
      final out = await compile(
        f.withManaged(perturbManaged(f.managed)),
        xray: xrayA,
        script: managed.runner,
      );
      expect(out.ok, isTrue);
      expect(managed.consumed, 1);
    });
  });

  group('round 2 P2-01: backend compatibility version', () {
    test('is part of the plan id and equals both pinned backends', () async {
      String pin(String path, String module) {
        final line = File(path)
            .readAsLinesSync()
            .firstWhere((l) => l.trim().startsWith('$module v'));
        return line.trim().split(RegExp(r'\s+'))[1];
      }

      final mihomo = pin('core/go.mod', 'github.com/metacubex/mihomo');
      final xray = pin('plugins/xray/go.mod', 'github.com/xtls/xray-core');
      expect(
        backendCompatVersion,
        'mihomo/$mihomo+xray-core/$xray',
        reason: 'bump backendCompatVersion with the go.mod pins',
      );

      final p = await planFor(freeze(sample(withXray: false)));
      expect(
        p.planId,
        digestOf({
          'format': planFormatVersion,
          'generator': generatorVersion,
          'backend': backendCompatVersion,
          'plan': p.body,
        }),
      );
      expect(
        p.planId,
        isNot(
          digestOf({
            'format': planFormatVersion,
            'generator': generatorVersion,
            'backend': 'other',
            'plan': p.body,
          }),
        ),
      );
    });
  });

  group(
    'round 3 P2-01: the shadow isolate compiles in the frozen language',
    () {
      setUp(() => L10n.english = false);
      tearDown(() => L10n.english = false);

      // The old path compiles on this isolate in [english]; the job freezes
      // that language and runs on a real other isolate.
      Future<(FrozenOutcome, ShadowJob)> failing(
        bool english,
        GenInput oldIn,
        GenInput newIn, {
        List<OverrideItem> oldOverrides = const [],
        List<OverrideItem> newOverrides = const [],
      }) async {
        L10n.english = english;
        final old = await compile(freeze(oldIn, overrides: oldOverrides));
        final job = ShadowJob(
          frozen: freeze(newIn, overrides: newOverrides),
          tape: ScriptTape(),
          oldGen: old.gen,
          oldLayer: old.layer,
          oldError: old.error,
          xray: null,
          staticLayer: _layers.s,
          overrideLayer: _layers.o,
          finalLayer: _layers.f,
          english: L10n.english,
        );
        L10n.english = false;
        return (old, job);
      }

      final missing = sample(withXray: false, rules: const ['MATCH,Missing']);
      final missingOther = sample(
        withXray: false,
        rules: const ['MATCH,Elsewhere'],
      );

      test('A: English, the same error on both sides, through Isolate.run: failed alike', () async {
        final (old, job) = await failing(true, missing, missing);
        L10n.english = false;
        final zh = await compile(freeze(missing));
        expect(
          old.error,
          isNot(zh.error),
          reason: 'the error text really is translated',
        );

        final r = await job.runIsolated();
        expect(r.error, isNull);
        expect(r.failedAlike, isTrue, reason: '$r');
        expect(r.agrees, isFalse);
        expect('$r', isNot(contains('differs')));

        // What the isolate did before: generate in its own default language.
        final unfrozen = ShadowJob(
          frozen: job.frozen,
          tape: job.tape,
          oldGen: job.oldGen,
          oldLayer: job.oldLayer,
          oldError: job.oldError,
          xray: null,
          staticLayer: _layers.s,
          overrideLayer: _layers.o,
          finalLayer: _layers.f,
          english: false,
        );
        expect(
          (await unfrozen.runIsolated()).failedAlike,
          isFalse,
          reason: 'the bug this round fixes',
        );
      });

      test('B: English, different errors: not alike, not a pass', () async {
        final (_, job) = await failing(true, missing, missingOther);
        final r = await job.runIsolated();
        expect(r.failedAlike, isFalse);
        expect(r.agrees, isFalse);
        expect('$r', contains('failure ${_layers.s}'));
      });

      test(
        'C: Chinese, the same error: the same result as in English',
        () async {
          final (_, job) = await failing(false, missing, missing);
          final r = await job.runIsolated();
          expect(r.failedAlike, isTrue, reason: '$r');
          expect(r.agrees, isFalse);
          final (_, jobB) = await failing(false, missing, missingOther);
          expect((await jobB.runIsolated()).failedAlike, isFalse);
        },
      );

      test(
        'D: the language changes after the job is made: the job keeps its own',
        () async {
          final (_, job) = await failing(true, missing, missing);
          L10n.english = false; // the user switches before the comparison runs
          final r = await job.runIsolated();
          expect(r.failedAlike, isTrue, reason: '$r');
          expect(
            L10n.english,
            isFalse,
            reason: 'the caller\'s language is untouched',
          );

          L10n.english = true;
          final (_, zhJob) = await failing(false, missing, missing);
          L10n.english = true;
          expect((await zhJob.runIsolated()).failedAlike, isTrue);
          expect(L10n.english, isTrue);
        },
      );

      test('D: switched during the build: generated in one language, the error worded in the other', () async {
        // The old path: generation in Chinese, the user switches to English
        // while a script runs, the override error is worded in English.
        final bad = [merge(1, 'rules: [unclosed')];
        L10n.english = false;
        final old = await compileFrozen(
          freeze(missing.copyWithRules(const ['MATCH,Proxy']), overrides: bad),
          staticLayer: _layers.s,
          overrideLayer: _layers.o,
          finalLayer: _layers.f,
          afterGenerate: () => L10n.english = true,
        );
        expect(old.layer, _layers.o);
        L10n.english = false;
        final zh = await compile(
          freeze(missing.copyWithRules(const ['MATCH,Proxy']), overrides: bad),
        );
        expect(
          old.error,
          isNot(zh.error),
          reason: 'the override error is translated',
        );

        ShadowJob job({required bool outcomeEnglish}) => ShadowJob(
          frozen: freeze(
            missing.copyWithRules(const ['MATCH,Proxy']),
            overrides: bad,
          ),
          tape: ScriptTape(),
          oldGen: old.gen,
          oldLayer: old.layer,
          oldError: old.error,
          xray: null,
          staticLayer: _layers.s,
          overrideLayer: _layers.o,
          finalLayer: _layers.f,
          english: false,
          outcomeEnglish: outcomeEnglish,
        );
        expect(
          (await job(outcomeEnglish: true).runIsolated()).failedAlike,
          isTrue,
        );
        expect(
          (await job(outcomeEnglish: false).runIsolated()).failedAlike,
          isFalse,
          reason: 'only the language the outcome was settled in matches',
        );
      });

      test(
        'E: run() on the calling isolate puts the caller\'s language back',
        () async {
          final (_, job) = await failing(true, missing, missing);
          expect(L10n.english, isFalse);
          final r = await job.run();
          expect(r.failedAlike, isTrue, reason: '$r');
          expect(L10n.english, isFalse, reason: 'set only while comparing');

          L10n.english = true;
          final (_, zhJob) = await failing(false, missing, missing);
          L10n.english = true;
          expect((await zhJob.run()).failedAlike, isTrue);
          expect(L10n.english, isTrue);

          // Also when the comparison itself fails inside.
          final broken = ShadowJob(
            frozen: job.frozen,
            tape: ScriptTape(),
            oldGen: null,
            oldLayer: null,
            xray: null,
            staticLayer: _layers.s,
            overrideLayer: _layers.o,
            finalLayer: _layers.f,
            english: false,
          );
          await broken.run();
          expect(L10n.english, isTrue);
        },
      );
    },
  );
}

extension on GenInput {
  GenInput copyWithRules(List<String> rules) => GenInput(
    baseExtra: baseExtra,
    nodes: nodes,
    groups: groups,
    prependRules: prependRules,
    rules: rules,
    appendRules: appendRules,
    managed: managed,
  );
}

Map<String, Object?> plainYaml(String yaml) =>
    (jsonDecode(jsonEncode(loadYaml(yaml))) as Map).cast<String, Object?>();
