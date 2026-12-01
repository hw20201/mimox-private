import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';

const _profileYaml = '''
proxies:
  - {name: node, type: socks5, server: b.example.com, port: 1080}
proxy-groups:
  - {name: PROXY, type: select, proxies: [node, DIRECT]}
rules:
  - MATCH,PROXY
''';

class _RunningCore extends CoreController {
  _RunningCore(this.server, {this.failRollback = false});

  final HttpServer server;
  final bool failRollback;
  final reloads = <String>[];
  bool _failNext = true;

  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => true;
  @override
  Future<bool> start(StartRequest req) async => false;
  @override
  Future<void> stop() async {}
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async {
    reloads.add(configYaml);
    if (_failNext) {
      _failNext = false;
      return 'injected candidate reload failure';
    }
    return failRollback ? 'injected rollback failure' : null;
  }
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => TcpEndpoint('127.0.0.1', server.port, 'test-secret');
}

Future<HttpServer> _controller() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    request.response.headers.contentType = ContentType.json;
    request.response.write('{"version":"test"}');
    await request.response.close();
  });
  return server;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final failRollback in [false, true]) {
    test('failed B reload restores only the captured active A deployment (rollback failure: $failRollback)', () async {
      final server = await _controller();
      final db = AppDb(NativeDatabase.memory());
      final dir = await Directory.systemTemp.createTemp('mimox-m1-');
      final core = _RunningCore(server, failRollback: failRollback);
      final repo = ProfileRepo(db, dir, validator: core.validate);
      final applier = ConfigApplier(repo, core, dir);

      try {
        final a = await repo.createSubscription(url: 'https://a.example/sub', name: 'A');
        await repo.applySubscriptionContent(a, const FetchResult(body: _profileYaml.replaceAll('b.example.com', 'a.example.com')));
        final c = await repo.createSubscription(url: 'https://c.example/sub', name: 'C');
        await repo.applySubscriptionContent(c, const FetchResult(body: _profileYaml.replaceAll('b.example.com', 'c.example.com')));
        final b = await repo.createSubscription(url: 'https://b.example/sub', name: 'B');
        await repo.applySubscriptionContent(b, const FetchResult(body: _profileYaml));

        final aYaml = 'previous-A-deployment';
        final cYaml = 'newer-but-not-running-C-deployment';
        await Directory('${dir.path}/applied').create(recursive: true);
        await File('${dir.path}/applied/a.yaml').writeAsString(aYaml);
        await File('${dir.path}/applied/c.yaml').writeAsString(cYaml);
        await db.into(db.appliedConfigs).insert(AppliedConfigsCompanion.insert(
          profileId: a,
          createdAt: 10,
          contentHash: sha256.convert(utf8.encode(aYaml)).toString(),
          relPath: 'applied/a.yaml',
          status: 'last_good',
        ));
        await db.into(db.appliedConfigs).insert(AppliedConfigsCompanion.insert(
          profileId: c,
          createdAt: 30,
          contentHash: sha256.convert(utf8.encode(cYaml)).toString(),
          relPath: 'applied/c.yaml',
          status: 'last_good',
        ));

        final result = await applier.apply(b, previousProfileId: a);

        expect(result.ok, isFalse);
        expect(core.reloads, hasLength(2));
        expect(core.reloads.last, aYaml, reason: 'must restore the exact profile that was active before B');
        expect(core.reloads, isNot(contains(cYaml)), reason: 'a newer unrelated last_good is not the active deployment');
        if (failRollback) {
          expect(result.rollbackError, contains('injected rollback failure'));
        } else {
          expect(result.rollbackError, isNull);
        }
      } finally {
        core.dispose();
        await server.close(force: true);
        await db.close();
        await dir.delete(recursive: true);
      }
    });
  }
}
