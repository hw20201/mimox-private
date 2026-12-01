import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/diagnostics.dart';
import 'package:mimox/app/version.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';

/// M6 Automated Architecture & Release Gates (ARCHITECTURE §4 & §6, coding-standards §8 & §9, Q1–Q3).
void main() {
  group('M6 Architecture Dependency Boundaries', () {
    final importRe = RegExp(r'''^\s*import\s+['"]([^'"]+)['"]''', multiLine: true);

    test('lib/domain must not depend on Flutter, Riverpod, Drift, SharedPreferences, UI, or Data layers', () {
      const forbiddenPrefixes = [
        'package:flutter/',
        'package:flutter_riverpod/',
        'package:material_ui/',
        'package:drift/',
        'package:shared_preferences/',
        '../ui/',
        '../data/',
        '../app/',
        '../core_bridge/',
      ];
      final violations = <String>[];
      for (final f in Directory('lib/domain').listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final src = f.readAsStringSync();
        for (final m in importRe.allMatches(src)) {
          final uri = m.group(1)!;
          for (final bad in forbiddenPrefixes) {
            if (uri.startsWith(bad)) {
              violations.add('${f.path}: forbidden import "$uri"');
            }
          }
        }
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });

    test('core session and runtime fact models stay independent of Flutter widgets and Riverpod', () {
      const files = ['lib/app/runtime_facts.dart', 'lib/app/session_coordinator.dart'];
      const forbidden = ['package:flutter/', 'package:flutter_riverpod/', 'package:material_ui/', '../ui/'];
      final violations = <String>[];
      for (final path in files) {
        final src = File(path).readAsStringSync();
        for (final m in importRe.allMatches(src)) {
          final uri = m.group(1)!;
          if (forbidden.any(uri.startsWith)) {
            violations.add('$path: forbidden import "$uri"');
          }
        }
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });
  });

  group('M6 Release & Observability Gates (Q2 / Q3)', () {
    test('Q2: pubspec.yaml version matches lib/app/version.dart appVersion', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true).firstMatch(pubspec);
      expect(match, isNotNull);
      expect(match!.group(1), appVersion);
    });

    test('Q3 / coding-standards §5: diagnostics bundle redacts synthetic secrets across all outputs', () {
      const synthPass = 'SYNTH_SUPER_SECRET_PASS_9981';
      const synthUuid = 'deadbeef-1234-5678-90ab-cdef12345678';
      const synthToken = 'SYNTH_SUB_TOKEN_XYZ77';
      const synthPem = '-----BEGIN PRIVATE KEY-----\nSYNTH_PEM_BODY_LINE\n-----END PRIVATE KEY-----';

      final zipBytes = buildDiagnosticsBundle(
        deviceInfo: {
          'lastError': 'failed fetching https://user:$synthPass@sub.example/sub?token=$synthToken',
        },
        runningConfigYaml: '''
proxies:
  - name: N1
    type: vless
    server: 1.2.3.4
    port: 443
    uuid: $synthUuid
    password: $synthPass
    private-key: |
      $synthPem
''',
        recentLogs: [
          LogLine(DateTime.utc(2026, 12, 1), 'error', 'connect vless://$synthUuid@1.2.3.4:443?pbk=$synthToken#node'),
        ],
      );

      final archive = ZipDecoder().decodeBytes(zipBytes);
      for (final file in archive.files) {
        if (!file.isFile) continue;
        final content = utf8.decode(file.content);
        expect(content, isNot(contains(synthPass)), reason: '${file.name} leaked password');
        expect(content, isNot(contains(synthUuid)), reason: '${file.name} leaked uuid');
        expect(content, isNot(contains(synthToken)), reason: '${file.name} leaked token');
        expect(content, isNot(contains('SYNTH_PEM_BODY_LINE')), reason: '${file.name} leaked PEM key');
      }
    });
  });
}
