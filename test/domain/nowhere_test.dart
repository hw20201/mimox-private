import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/node_identity.dart';
import 'package:mimox/domain/nowhere.dart';
import 'package:mimox/domain/share_link.dart';

const _key = '0123456789abcdef0123456789abcdef';
const _otherKey = '1123456789abcdef0123456789abcdef';
const _pin = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

Map<String, Object?> _node([Map<String, Object?> extra = const {}]) => {
  'name': 'Nowhere fixture',
  'type': 'nowhere',
  'server': 'relay.example',
  'port': 2000,
  'password': _key,
  ...extra,
};

void main() {
  group('Nowhere sharing', () {
    test('legacy link defaults reach the public import path', () {
      const link = 'nowhere://$_key@relay.example:2000';
      expect(supportedSchemes, contains('nowhere'));
      final p = parseShareLink(link);
      expect(
        p,
        _node({
          'name': 'relay.example:2000',
          'network': 'tcp',
          'udp': true,
          'morph': true,
          'grade': 'full',
          'cipher': 'chacha',
        }),
      );
      final imported = analyzeImport(link);
      expect(imported.single.kind, ImportKind.node);
      expect(imported.single.node, p);
      expect(nowhereConfigProblem(p), isNull);
      for (final key in [
        'tls',
        'skip-cert-verify',
        'client-fingerprint',
        'alpn',
        'reality-opts',
        'ech-opts',
        'dialer-proxy',
      ]) {
        expect(p.containsKey(key), isFalse);
      }
    });

    test(
      'carrier, Morph and target UDP combinations survive both dispatches',
      () {
        for (final carrier in ['tcp', 'udp']) {
          for (final morph in [true, false]) {
            for (final grade in ['full', 'core']) {
              for (final cipher in ['chacha', 'aes']) {
                for (final udp in [true, false]) {
                  final source = _node({
                    'network': carrier,
                    'morph': morph,
                    'grade': grade,
                    'cipher': cipher,
                    'udp': udp,
                  });
                  final result = exportShareLink(source);
                  expect(result.link, startsWith('nowhere://'));
                  expect(result.lostFields, isEmpty);
                  expect(parseShareLink(result.link!), source);
                }
              }
            }
          }
        }
      },
    );

    test('IPv6, encoded names and advanced fields survive a round trip', () {
      final source = _node({
        'name': '合成 Core / 测试 #1',
        'server': '2001:db8::1',
        'network': 'udp',
        'udp': false,
        'morph': true,
        'grade': 'core',
        'cipher': 'aes',
        'sni': 'portal.example',
        'pin': _pin,
        'tcp-prelude': 'full8',
        'udp-prelude': 'low7',
        'handshake-timeout': 5000,
        'setup-timeout': 300000,
      });
      final used = <String>{};
      final link = exportNowhereLink(source, used);
      expect(link, contains('@[2001:db8::1]:2000?'));
      expect(link, contains('grade=core'));
      expect(link, contains('udp=0'));
      expect(parseNowhereLink(link), source);
      expect(used, containsAll(source.keys));
    });

    test(
      'omitted YAML UDP stays disabled rather than taking the link default',
      () {
        final source = _node();
        final exported = exportShareLink(source);
        final parsed = parseShareLink(exported.link!);
        expect(parsed['udp'], isFalse);
        expect(parsed['network'], 'tcp');
        expect(parsed['morph'], isTrue);
        expect(parsed['grade'], 'full');
        expect(parsed['cipher'], 'chacha');
        expect(fingerprint(parsed).full, fingerprint(source).full);
      },
    );

    test('explicit zero timeouts and every prelude are retained', () {
      for (final prelude in ['fade', 'full8', 'low7']) {
        final p = _node({
          'network': 'tcp',
          'morph': false,
          'grade': 'core',
          'cipher': 'aes',
          'udp': true,
          'tcp-prelude': prelude,
          'udp-prelude': prelude,
          'handshake-timeout': 0,
          'setup-timeout': 0,
        });
        expect(parseShareLink(exportShareLink(p).link!), p);
      }
    });

    test('unrepresented map fields remain visible in export warnings', () {
      final result = exportShareLink(_node({'fixture-extra': 1}));
      expect(result.link, isNotNull);
      expect(result.lostFields, ['fixture-extra']);
    });

    test('first duplicate query value wins without overwriting Core', () {
      final p = parseNowhereLink(
        'nowhere://$_key@relay.example:2000?grade=core&grade=full&cipher=aes&cipher=chacha',
      );
      expect(p['grade'], 'core');
      expect(p['cipher'], 'aes');
    });
  });

  group('Nowhere validation', () {
    test('strict key and pin formats apply even without Morph', () {
      for (final password in ['', '0123', _key.toUpperCase(), 'g' * 32]) {
        final p = _node({'password': password, 'morph': false});
        expect(nowhereConfigProblem(p), contains('password'));
        expect(() => exportNowhereLink(p, {}), throwsFormatException);
      }
      for (final pin in ['1234', _pin.toUpperCase(), 'none', 'a' * 63]) {
        expect(nowhereConfigProblem(_node({'pin': pin})), contains('pin'));
      }
      expect(
        nowhereConfigProblem(_node({'pin': _pin, 'morph': false})),
        isNull,
      );
    });

    test('invalid enum values and malformed flag values are refused', () {
      final queries = [
        'net=quic',
        'net=',
        'net=UDP',
        'morph=2',
        'morph=true',
        'morph=',
        'udp=2',
        'udp=false',
        'grade=CORE',
        'grade=',
        'grade=bad',
        'cipher=AES',
        'cipher=aes-128-ctr',
        'cipher=',
        'tcp-prelude=random',
        'udp-prelude=FULL8',
      ];
      for (final query in queries) {
        expect(
          () => parseShareLink('nowhere://$_key@relay.example:2000?$query'),
          throwsFormatException,
          reason: query,
        );
      }
      expect(
        nowhereConfigProblem(_node({'morph': false, 'grade': 'invalid'})),
        contains('grade'),
      );
      expect(
        nowhereConfigProblem(_node({'morph': false, 'cipher': 'invalid'})),
        contains('cipher'),
      );
    });

    test('advanced timeout bounds reject truncation and invalid numbers', () {
      for (final field in ['handshake-timeout', 'setup-timeout']) {
        for (final value in ['-1', '300001', '1.5', '', 'abc']) {
          expect(
            () => parseNowhereLink(
              'nowhere://$_key@relay.example:2000?$field=$value',
            ),
            throwsFormatException,
            reason: field,
          );
        }
        expect(nowhereConfigProblem(_node({field: 0})), isNull);
        expect(nowhereConfigProblem(_node({field: 300000})), isNull);
        expect(nowhereConfigProblem(_node({field: 1.5})), contains(field));
      }
    });

    test(
      'stored YAML nodes are checked before generating a running config',
      () {
        final node = _node({'sni': 'portal.example&pin=none'});
        final result = generateConfig(
          GenInput(
            nodes: [GenNode(id: 1, spec: node, displayName: 'fixture')],
            groups: const [],
            rules: const ['MATCH,DIRECT'],
          ),
        );
        expect(result.ok, isFalse);
        expect(result.errors.map((e) => e.message).join(), contains('SNI'));
        expect(
          result.errors.map((e) => e.message).join(),
          isNot(contains(_key)),
        );
        expect(node['sni'], 'portal.example&pin=none');
      },
    );

    test(
      'final overrides cannot inject unsafe Nowhere transport parameters',
      () {
        final result = generateConfig(
          GenInput(
            nodes: [GenNode(id: 1, spec: _node(), displayName: 'fixture')],
            groups: const [],
            rules: const ['MATCH,DIRECT'],
          ),
        );
        expect(result.ok, isTrue);
        final overridden = Map<String, Object?>.from(result.config)
          ..['proxies'] = [
            _node({'sni': 'relay.example&pin=$_pin'}),
          ];
        finalizeConfig(result, overridden, const ManagedSettings());
        expect(result.ok, isFalse);
        expect(result.errors.map((e) => e.message).join(), contains('SNI'));
        expect(
          result.errors.map((e) => e.message).join(),
          isNot(contains(_pin)),
        );
      },
    );

    test('DNS fields cannot inject parameters into the core transport URL', () {
      for (final field in ['sni', 'server']) {
        for (final host in [
          'portal.example&pin=none',
          'portal.example&morph=0',
          'portal.example=udp',
          'portal.example%26pin%3Dnone',
        ]) {
          expect(nowhereConfigProblem(_node({field: host})), isNotNull);
          expect(
            () => exportNowhereLink(_node({field: host}), {}),
            throwsFormatException,
          );
        }
      }
    });

    test('SNI must stay a DNS name while pin uses exact lowercase hex', () {
      for (final sni in [
        '127.0.0.1',
        '::1',
        's.example/path',
        's.example?x',
        's.example#x',
        's.example@other',
        's.example:443',
        '非ASCII.example',
        's example',
        'a' * 254,
      ]) {
        expect(nowhereConfigProblem(_node({'sni': sni})), contains('SNI'));
      }
      for (final sni in ['', 'none', 'portal.example']) {
        expect(nowhereConfigProblem(_node({'sni': sni})), isNull);
      }
    });

    test(
      'rejects unsafe authority shapes, credentials and malformed escapes',
      () {
        final links = [
          'nowhere://$_key:secret@relay.example:2000',
          'nowhere://$_key@relay.example:2000/',
          'nowhere://$_key@relay.example/tcp:2000',
          'nowhere://$_key@relay.example',
          'nowhere://$_key@relay.example:0',
          'nowhere://$_key@relay.example:65536',
          'nowhere://$_key@2001:db8::1:2000',
          'nowhere://$_key@[not-an-ip]:2000',
          'nowhere://$_key@relay.example:2000?grade=%GG',
          'nowhere://$_key@relay.example:2000?%FF=core',
          'nowhere://$_key@relay.example:2000#bad%FF',
        ];
        for (final link in links) {
          expect(() => parseNowhereLink(link), throwsFormatException);
        }
      },
    );

    test(
      'generic TLS and front proxy fields cannot masquerade as supported',
      () {
        for (final field in [
          'tls',
          'insecure',
          'skip-cert-verify',
          'client-fingerprint',
          'alpn',
          'reality-opts',
          'ech-opts',
          'dialer-proxy',
        ]) {
          expect(
            () =>
                parseNowhereLink('nowhere://$_key@relay.example:2000?$field=1'),
            throwsFormatException,
          );
        }
        for (final extra in <Map<String, Object?>>[
          {'tls': false},
          {'skip-cert-verify': true},
          {'client-fingerprint': 'chrome'},
          {
            'alpn': ['h3'],
          },
          {'reality-opts': {}},
          {'ech-opts': {}},
          {'dialer-proxy': 'fixture'},
        ]) {
          expect(nowhereConfigProblem(_node(extra)), isNotNull);
        }
      },
    );

    test('parse and export errors do not include credentials or the URL', () {
      const secret = 'SYNTHETIC-CREDENTIAL';
      const link = 'nowhere://$secret@relay.example:2000';
      try {
        parseNowhereLink(link);
        fail('invalid key accepted');
      } on FormatException catch (e) {
        expect(e.toString(), isNot(contains(secret)));
        expect(e.toString(), isNot(contains(link)));
      }
      expect(
        nowhereConfigProblem(_node({'password': secret})),
        isNot(contains(secret)),
      );
    });
  });

  group('Nowhere identity', () {
    test(
      'wire options change full identity without changing account identity',
      () {
        final original = fingerprint(_node());
        for (final extra in <Map<String, Object?>>[
          {'network': 'udp'},
          {'morph': false},
          {'grade': 'core'},
          {'cipher': 'aes'},
          {'udp': true},
          {'sni': 'portal.example'},
          {'pin': _pin},
          {'tcp-prelude': 'fade'},
          {'udp-prelude': 'low7'},
          {'handshake-timeout': 5000},
          {'setup-timeout': 10000},
        ]) {
          final changed = fingerprint(_node(extra));
          expect(changed.core, original.core);
          expect(changed.full, isNot(original.full), reason: extra.keys.single);
        }
        final renamed = fingerprint(_node({'name': 'renamed fixture'}));
        expect(renamed.full, original.full);
        final account = fingerprint(_node({'password': _otherKey}));
        expect(account.core, isNot(original.core));
        expect(account.full, isNot(original.full));
      },
    );

    test('matching normalizes omitted Nowhere defaults without changing other types', () {
      final raw = _node();
      final explicit = _node({
        'network': 'tcp',
        'udp': false,
        'morph': true,
        'grade': 'full',
        'cipher': 'chacha',
        'sni': '',
        'pin': '',
        'tcp-prelude': '',
        'udp-prelude': '',
        'handshake-timeout': 0,
        'setup-timeout': 0,
      });
      expect(fingerprint(raw).full, fingerprint(explicit).full);
      final vless = <String, Object?>{
        'type': 'vless',
        'server': 'relay.example',
        'port': 2000,
        'uuid': 'fixture',
      };
      expect(
        fingerprint(vless).full,
        fingerprint({...vless, 'morph': false, 'grade': 'core', 'pin': _pin})
            .full,
      );
    });

    test(
      'same-named Full and Core nodes stay separate across reordered updates',
      () {
        final full = _node({'grade': 'full'});
        final core = _node({'grade': 'core'});
        final first = planUpdate(const [], [full, core]);
        expect(first.inserts, [0, 1]);
        expect(first.duplicates, isEmpty);
        final stored = [
          StoredNode(
            id: 1,
            type: 'nowhere',
            upstreamName: 'Nowhere fixture',
            fp: fingerprint(full),
            hasUserData: true,
          ),
          StoredNode(
            id: 2,
            type: 'nowhere',
            upstreamName: 'Nowhere fixture',
            fp: fingerprint(core),
            hasUserData: true,
          ),
        ];
        final plan = planUpdate(stored, [core, full]);
        expect(plan.matched[0], (2, MatchStep.fullFingerprint));
        expect(plan.matched[1], (1, MatchStep.fullFingerprint));
        expect(plan.inserts, isEmpty);
        expect(plan.stale, isEmpty);
      },
    );
  });
}
