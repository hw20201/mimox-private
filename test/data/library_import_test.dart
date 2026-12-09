import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/import_analyzer.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/share_link.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _local = '''
# The exact local source must remain editable.
dns: {enable: true, nameserver: [192.0.2.53]}
custom-field: {keep: original}
proxies:
  - {name: Local A, type: trojan, server: a.example, port: 443, password: synthetic}
  - {name: Local B, type: trojan, server: b.example, port: 443, password: synthetic}
proxy-groups:
  - {name: Local exit, type: select, proxies: [Local A, Local B, DIRECT]}
rules:
  - DOMAIN,local.example,DIRECT
  - MATCH,Local exit
''';

class _Core extends CoreController {
  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => false;
  @override
  Future<bool> start(StartRequest request) async => false;
  @override
  Future<void> stop({String? traceId}) async {}
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async =>
      const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  void dispose() {}
}

void main() {
  late AppState state;
  late Directory dir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('mimox-library-import-');
    state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: _Core(),
      prefs: await SharedPreferences.getInstance(),
      dataDir: dir,
    );
  });
  tearDown(() async {
    state.dispose();
    await state.db.close();
    await dir.delete(recursive: true);
  });

  test('confirmed ordinary imports join the library, deduplicate and restore membership', () async {
    final items = analyzeImport(
      'trojan://synthetic@ordinary.example:443#Ordinary',
    );
    await state.confirmImport(items);
    final nodes = await state.repo.nodesOf(state.libraryId!);
    final id = nodes.single.id;
    expect(await state.repo.libraryPickIds(), [id]);
    await state.repo.setRemark(id, 'Kept remark');
    await state.repo.setFavorite(id, true);
    await state.confirmImport([...items, ...items]);
    expect((await state.repo.nodesOf(state.libraryId!)).map((n) => n.id), [id]);
    expect(await state.repo.libraryPickIds(), [id]);
    await state.repo.removeLibraryPick(id);
    await state.confirmImport(items);
    expect(await state.repo.libraryPickIds(), [id]);
    expect((await state.repo.node(id))!.remark, 'Kept remark');
    expect((await state.repo.node(id))!.favorite, isTrue);
    // Explicit compatibility callers may still save outside the collection.
    await state.confirmImport(
      analyzeImport('trojan://synthetic@solo.example:443#Solo'),
      addToLibrary: false,
    );
    expect(await state.repo.libraryPickIds(), [id]);
    expect(await state.repo.nodesOf(state.libraryId!), hasLength(2));
  });

  test(
    'concurrent source picks are idempotent and preserve original order',
    () async {
      final ids = await state.repo.addToLibrary([
        parseShareLink('trojan://synthetic@one.example:443#One'),
        parseShareLink('trojan://synthetic@two.example:443#Two'),
      ], pick: false);
      await Future.wait([
        state.repo.addLibraryPick(ids[0]),
        state.repo.addLibraryPick(ids[1]),
        state.repo.addLibraryPick(ids[0]),
      ]);
      expect(await state.repo.libraryPickIds(), ids);
      await state.repo.setLibraryPicks([ids[1], ids[0], ids[1]]);
      expect(await state.repo.libraryPickIds(), [ids[1], ids[0]]);
    },
  );

  test('old local records retain identity, raw data, references and active generation on refresh', () async {
    final id = await state.repo.createLocalProfile('Old local', _local);
    final nodes = await state.repo.nodesOf(id);
    await state.repo.setRemark(nodes.first.id, 'Pinned local');
    await state.repo.setFavorite(nodes.first.id, true);
    await (state.db.update(state.db.nodes)
          ..where((n) => n.id.equals(nodes.first.id)))
        .write(const NodesCompanion(userPatch: Value('{"udp":false}')));
    await state.repo.saveSelection(
      id,
      'Local exit',
      NodeRef(nodes.last.id),
      fixed: true,
    );
    await state.repo.setActive(id);
    await state.refreshProfiles();
    final before = await dumpDb(state.db);
    final generated = generateConfig(await state.repo.buildGenInput(id));
    expect(generated.ok, isTrue, reason: '${generated.errors}');
    await state.refreshProfiles();
    expect(state.active!.id, id);
    expect(state.active!.kind, 'local_yaml');
    expect(await dumpDb(state.db), before);
    expect(await state.repo.rawText(id), _local);
    expect(await state.repo.libraryPickIds(), isEmpty);
    expect(
      generateConfig(await state.repo.buildGenInput(id)).yaml,
      generated.yaml,
    );
    final input = await state.repo.buildGenInput(id);
    expect(input.nodes.map((n) => n.id), nodes.map((n) => n.id));
  });

  test('new full YAML import adds references without replacing source rules or active profile', () async {
    final old = await state.repo.createLocalProfile('Existing active', _local);
    await state.repo.setActive(old);
    await state.refreshProfiles();
    final oldGen = generateConfig(await state.repo.buildGenInput(old)).yaml;
    final imported = await state.createLocalProfile('New local', _local);
    expect(imported, isNotNull);
    final nodes = await state.repo.nodesOf(imported!);
    expect(await state.repo.libraryPickIds(), nodes.map((n) => n.id));
    expect(nodes.every((n) => n.ownerProfile == imported), isTrue);
    expect(state.active!.id, old);
    expect(generateConfig(await state.repo.buildGenInput(old)).yaml, oldGen);
    expect(await state.repo.rawText(imported), _local);
    final p = state.profiles.singleWhere((p) => p.id == imported);
    expect(p.kind, 'local_yaml');
    expect(p.ruleSource, isNull);
    final generated = generateConfig(await state.repo.buildGenInput(imported));
    expect(generated.ok, isTrue, reason: '${generated.errors}');
    expect(generated.config['rules'], [
      'DOMAIN,local.example,DIRECT',
      'MATCH,Local exit',
    ]);
    expect(generated.config['dns'], {
      'enable': true,
      'nameserver': ['192.0.2.53'],
    });
    expect(generated.config['custom-field'], {'keep': 'original'});
  });

  test('rejected complete YAML leaves picks, profiles and original raw source intact', () async {
    final id = await state.repo.createLocalProfile('Kept local', _local);
    final before = await dumpDb(state.db);
    final imported = await state.createLocalProfile(
      'Rejected',
      _local.replaceFirst('MATCH,Local exit', 'MATCH,Missing group'),
    );
    expect(imported, isNull);
    expect(state.lastError, isNotNull);
    expect(await dumpDb(state.db), before);
    expect(await state.repo.rawText(id), _local);
  });

  test(
    'a failed node write returns no created identity and preserves membership',
    () async {
      await state.db.customStatement(
        "CREATE TRIGGER reject_new_node BEFORE INSERT ON nodes BEGIN SELECT RAISE(ABORT, 'synthetic write rejected'); END",
      );
      final id = await state.createBuiltNode(
        mihomo: parseShareLink('trojan://synthetic@failed.example:443#Failed'),
        name: 'Failed',
        engine: engineAuto,
      );
      expect(id, isNull);
      expect(state.lastError, contains('synthetic write rejected'));
      expect(await state.repo.nodesOf(state.libraryId!), isEmpty);
      expect(await state.repo.libraryPickIds(), isEmpty);
    },
  );

  test(
    'built nodes return persisted identity and join library by default',
    () async {
      final spec = parseShareLink('trojan://synthetic@built.example:443#Built');
      final id = await state.createBuiltNode(
        mihomo: spec,
        name: 'Built',
        engine: engineAuto,
      );
      expect(id, isNotNull);
      expect(await state.repo.libraryPickIds(), [id]);
      final again = await state.createBuiltNode(
        mihomo: spec,
        name: 'Built',
        engine: engineAuto,
      );
      expect(again, id);
      expect(await state.repo.libraryPickIds(), [id]);
    },
  );
}
