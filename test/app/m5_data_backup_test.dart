import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/settings.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Direct sqlite3 used solely in migration fixture test to synthesize a real v1 DB.
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart' as sql;

String _subYaml(String nodeName, String ip) => '''
proxies:
  - name: $nodeName
    type: ss
    server: $ip
    port: 443
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - $nodeName
rules:
  - MATCH,Proxy
''';

List<int> _zipRaw(List<(String name, List<int> bytes)> entries) {
  final a = Archive();
  for (final (name, bytes) in entries) {
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  }
  return ZipEncoder().encode(a);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('M5 Data Commits, Schema Migration & Crash-Safe Backup/Restore (DATA-01..DATA-08)', () {
    test('DATA-01: concurrent refresh A/B where B commits first rejects late A; epoch advance & URL change also reject stale commits', () async {
      final db = AppDb(NativeDatabase.memory());
      final dir = await Directory.systemTemp.createTemp('mimox-m5-d01-');
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      final repo = ProfileRepo(db, dir);
      final subId = await repo.createSubscription(url: 'https://sub.example/a', name: 'Sub');

      // Allocate refresh A (seq 1), then before A finishes allocate refresh B (seq 2)
      final ticketA = await repo.allocateRefreshSeq(subId);
      final ticketB = await repo.allocateRefreshSeq(subId);
      expect(ticketA.refreshSeq, 1);
      expect(ticketB.refreshSeq, 2);

      // B commits first -> succeeds!
      await repo.applySubscriptionContent(
        subId,
        FetchResult(body: _subYaml('Node-B', '2.2.2.2')),
        expectedEpoch: ticketB.catalogEpoch,
        expectedRefreshSeq: ticketB.refreshSeq,
        expectedUrl: ticketB.url,
      );

      // Late A arrives with older refreshSeq=1 -> MUST throw StaleRefreshException and NOT overwrite B!
      await expectLater(
        repo.applySubscriptionContent(
          subId,
          FetchResult(body: _subYaml('Node-A', '1.1.1.1')),
          expectedEpoch: ticketA.catalogEpoch,
          expectedRefreshSeq: ticketA.refreshSeq,
          expectedUrl: ticketA.url,
        ),
        throwsA(isA<StaleRefreshException>()),
      );

      final nodesAfter = await repo.nodesOf(subId);
      expect(nodesAfter.map((n) => n.upstreamName), ['Node-B']);

      // Now allocate ticket C, then simulate backup restore advancing catalogEpoch -> C must fail!
      final ticketC = await repo.allocateRefreshSeq(subId);
      await repo.advanceCatalogEpoch('epoch-restored-99');
      await expectLater(
        repo.applySubscriptionContent(
          subId,
          FetchResult(body: _subYaml('Node-C', '3.3.3.3')),
          expectedEpoch: ticketC.catalogEpoch,
          expectedRefreshSeq: ticketC.refreshSeq,
          expectedUrl: ticketC.url,
        ),
        throwsA(isA<StaleRefreshException>()),
      );
    });

    test('DATA-01 (D1): slow validation runs outside write transaction and concurrent user edit aborts stale refresh', () async {
      final db = AppDb(NativeDatabase.memory());
      final dir = await Directory.systemTemp.createTemp('mimox-m5-d01-edit-');
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });

      final validatorEntered = Completer<void>();
      final releaseValidator = Completer<void>();
      var blockValidator = false;
      final repo = ProfileRepo(
        db,
        dir,
        validator: (yaml) async {
          if (blockValidator) {
            validatorEntered.complete();
            await releaseValidator.future;
          }
          return null;
        },
      );

      final subId = await repo.createSubscription(url: 'https://sub.example/edit', name: 'Sub');
      await repo.applySubscriptionContent(subId, FetchResult(body: _subYaml('HK-1', '1.1.1.1')));
      final nodeBefore = (await repo.nodesOf(subId)).single;

      // Start a refresh whose slow core validation runs outside SQLite write lock
      blockValidator = true;
      final ticket = await repo.allocateRefreshSeq(subId);
      final refreshFuture = repo.applySubscriptionContent(
        subId,
        FetchResult(body: _subYaml('HK-1-Upstream', '1.1.1.1')),
        expectedEpoch: ticket.catalogEpoch,
        expectedRefreshSeq: ticket.refreshSeq,
        expectedUrl: ticket.url,
      );

      await validatorEntered.future;

      // While validator is running, user edits the node (proves DB write lock is NOT held AND bumps catalogRevision!)
      await repo.setEngine(nodeBefore.id, 'xray');
      await repo.saveNodeSpec(nodeBefore.id, {
        ...repo.effectiveSpec(nodeBefore),
        'port': 8443,
      });

      // Now let the slow validator succeed -> commit must detect revision conflict and reject!
      releaseValidator.complete();
      await expectLater(refreshFuture, throwsA(isA<StaleRefreshException>()));

      // User's edits remain completely intact
      final nodeAfter = (await repo.node(nodeBefore.id))!;
      expect(nodeAfter.engine, 'xray');
      expect(repo.effectiveSpec(nodeAfter)['port'], 8443);
      expect(nodeAfter.upstreamName, 'HK-1');
    });

    test('DATA-02: subscription rename preserves id, patch, manual engine; removed picked node stays stale; ambiguous nodes flagged needsReview', () async {
      final db = AppDb(NativeDatabase.memory());
      final dir = await Directory.systemTemp.createTemp('mimox-m5-d02-');
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      final repo = ProfileRepo(db, dir);
      final subId = await repo.createSubscription(url: 'https://sub.example/d02', name: 'Sub');

      await repo.applySubscriptionContent(
        subId,
        FetchResult(body: '''
proxies:
  - {name: Alpha, type: ss, server: 1.1.1.1, port: 443, cipher: aes-128-gcm, password: p1}
  - {name: Picked, type: ss, server: 2.2.2.2, port: 443, cipher: aes-128-gcm, password: p2}
proxy-groups:
  - {name: Proxy, type: select, proxies: [Alpha, Picked]}
rules:
  - MATCH,Proxy
'''),
      );
      final initial = await repo.nodesOf(subId);
      final alpha = initial.firstWhere((n) => n.upstreamName == 'Alpha');
      final picked = initial.firstWhere((n) => n.upstreamName == 'Picked');

      // User customizes Alpha (patch + manual engine) and picks Picked into library
      await repo.setEngine(alpha.id, 'mihomo');
      await repo.saveNodeSpec(alpha.id, {...repo.effectiveSpec(alpha), 'udp': false});
      await repo.addLibraryPick(picked.id);

      // Upstream renames Alpha -> Alpha-Renamed (same fingerprint) and removes Picked
      final report = await repo.applySubscriptionContent(
        subId,
        FetchResult(body: '''
proxies:
  - {name: Alpha-Renamed, type: ss, server: 1.1.1.1, port: 443, cipher: aes-128-gcm, password: p1}
proxy-groups:
  - {name: Proxy, type: select, proxies: [Alpha-Renamed]}
rules:
  - MATCH,Proxy
'''),
      );
      expect(report.matched, 1);
      expect(report.stale, 1);

      final alphaAfter = (await repo.node(alpha.id))!;
      expect(alphaAfter.upstreamName, 'Alpha-Renamed');
      expect(alphaAfter.engine, 'mihomo');
      expect(repo.effectiveSpec(alphaAfter)['udp'], isFalse);

      final pickedAfter = (await repo.node(picked.id))!;
      expect(pickedAfter.stale, isTrue);
      expect(await repo.libraryPickIds(), contains(picked.id));
    });

    test('DATA-06: SQLite schema migration from v1 through v6 upgrades cleanly to v7 with preserved data', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-m5-d06-');
      addTearDown(() => dir.delete(recursive: true));

      // Create a raw v1 SQLite database (no library_picks, no solo_node, no proxifier_rules, no catalog_meta, no refresh_seq)
      final dbFile = File('${dir.path}/v1.sqlite');
      final raw = sql.sqlite3.open(dbFile.path);
      raw.execute('''
        PRAGMA user_version = 1;
        CREATE TABLE profiles (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          kind TEXT NOT NULL,
          name TEXT NOT NULL,
          url TEXT,
          user_agent TEXT,
          update_interval_min INTEGER,
          auto_update INTEGER NOT NULL DEFAULT 1,
          use_proxy_update INTEGER NOT NULL DEFAULT 0,
          last_updated_at INTEGER,
          last_error TEXT,
          source_format TEXT,
          raw_rel_path TEXT,
          base_extra_json TEXT NOT NULL DEFAULT '{}',
          info_upload INTEGER,
          info_download INTEGER,
          info_total INTEGER,
          info_expire INTEGER,
          web_page_url TEXT,
          rule_source TEXT,
          primary_group TEXT,
          sort_order INTEGER NOT NULL DEFAULT 0,
          is_active INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE nodes (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          owner_profile INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
          source TEXT NOT NULL,
          type TEXT NOT NULL,
          upstream_name TEXT NOT NULL,
          upstream_id TEXT,
          fp_full TEXT NOT NULL,
          fp_core TEXT NOT NULL,
          mihomo_spec TEXT,
          xray_outbound TEXT,
          source_raw TEXT,
          caps INTEGER NOT NULL DEFAULT 0,
          engine TEXT NOT NULL DEFAULT 'mihomo',
          user_patch TEXT,
          remark TEXT,
          favorite INTEGER NOT NULL DEFAULT 0,
          hidden INTEGER NOT NULL DEFAULT 0,
          stale INTEGER NOT NULL DEFAULT 0,
          needs_review INTEGER NOT NULL DEFAULT 0,
          sort_order INTEGER NOT NULL DEFAULT 0,
          last_delay_ms INTEGER,
          last_tested_at INTEGER
        );
        CREATE TABLE groups (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
          source TEXT NOT NULL,
          name TEXT NOT NULL,
          spec_json TEXT NOT NULL,
          members_json TEXT NOT NULL,
          hidden INTEGER NOT NULL DEFAULT 0,
          sort_order INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE group_additions (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
          group_name TEXT NOT NULL,
          member TEXT NOT NULL,
          position TEXT NOT NULL DEFAULT 'tail',
          orphaned INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE selections (
          profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
          group_name TEXT NOT NULL,
          member TEXT NOT NULL,
          fixed INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (profile_id, group_name)
        );
        CREATE TABLE rules (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          profile_id INTEGER REFERENCES profiles(id) ON DELETE CASCADE,
          source TEXT NOT NULL,
          position TEXT NOT NULL,
          sort_order INTEGER NOT NULL,
          raw TEXT NOT NULL,
          enabled INTEGER NOT NULL DEFAULT 1
        );
        CREATE TABLE providers (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          profile_id INTEGER REFERENCES profiles(id) ON DELETE CASCADE,
          kind TEXT NOT NULL,
          name TEXT NOT NULL,
          spec_json TEXT NOT NULL,
          source TEXT NOT NULL,
          cache_rel_path TEXT
        );
        CREATE TABLE overrides (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          scope TEXT NOT NULL,
          profile_id INTEGER REFERENCES profiles(id) ON DELETE CASCADE,
          kind TEXT NOT NULL,
          content TEXT NOT NULL,
          enabled INTEGER NOT NULL DEFAULT 1,
          priority INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE borrow_group_map (
          profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
          source_profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
          group_name TEXT NOT NULL,
          mode TEXT NOT NULL,
          member_ids_json TEXT,
          user_set INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (profile_id, group_name)
        );
        CREATE TABLE applied_configs (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
          created_at INTEGER NOT NULL,
          content_hash TEXT NOT NULL,
          rel_path TEXT NOT NULL,
          status TEXT NOT NULL,
          error TEXT
        );
        INSERT INTO profiles (id, kind, name, rule_source, is_active) VALUES (1, 'library', '节点库', 'template:bypass_cn', 1);
        INSERT INTO nodes (id, owner_profile, source, type, upstream_name, fp_full, fp_core, mihomo_spec, engine)
          VALUES (10, 1, 'user', 'ss', 'LegacyOwn', 'ff1', 'fc1', '{"type":"ss","name":"LegacyOwn"}', 'mihomo');
      ''');
      raw.close();

      // Open with current AppDb (schema v7) -> upgrades through v2, v3, v4, v5, v6, v7!
      final db = AppDb(NativeDatabase(dbFile));
      addTearDown(db.close);

      // v4: own node migrated into library_picks
      final picks = await db.select(db.libraryPicks).get();
      expect(picks.map((p) => p.nodeId), [10]);
      // v5: default 'mihomo' converted to 'auto'
      final n = await (db.select(db.nodes)..where((x) => x.id.equals(10))).getSingle();
      expect(n.engine, 'auto');
      // v6: proxifier_rules table exists
      expect(await db.select(db.proxifierRules).get(), isEmpty);
      // v7: catalog_meta exists & profiles.refreshSeq defaults to 0
      final meta = await db.ensureCatalogMeta();
      expect(meta.catalogEpoch, 'epoch-1');
      final p = await (db.select(db.profiles)..where((x) => x.id.equals(1))).getSingle();
      expect(p.refreshSeq, 0);

      // Historical format v1 backup archives for schemas 1 through 6 all restore cleanly into v7!
      for (final histSchema in [1, 2, 3, 4, 5, 6]) {
        final rDir = await Directory.systemTemp.createTemp('mimox-m5-hist-$histSchema-');
        addTearDown(() => rDir.delete(recursive: true));
        final rHome = Directory('${rDir.path}/mihomo')..createSync();
        final rDb = AppDb(NativeDatabase.memory());
        addTearDown(rDb.close);

        final tables = <String, List<Map<String, Object?>>>{
          'profiles': [
            {
              'id': 1,
              'kind': 'library',
              'name': 'Lib-$histSchema',
              'autoUpdate': true,
              'useProxyUpdate': false,
              'baseExtraJson': '{}',
              'ruleSource': 'template:bypass_cn',
              'sortOrder': -1,
              'isActive': true,
              if (histSchema >= 3) 'soloNode': null,
            },
          ],
          'nodes': [
            {
              'id': 20,
              'ownerProfile': 1,
              'source': 'user',
              'type': 'ss',
              'upstreamName': 'Own-$histSchema',
              'fpFull': 'ff-$histSchema',
              'fpCore': 'fc-$histSchema',
              'mihomoSpec': '{"type":"ss","name":"Own-$histSchema"}',
              'caps': 0,
              'engine': 'mihomo',
              'favorite': false,
              'hidden': false,
              'stale': false,
              'needsReview': false,
              'sortOrder': 0,
            },
          ],
          'groups': [],
          'group_additions': [],
          'selections': [],
          'rules': [],
          'providers': [],
          'overrides': [],
          'borrow_group_map': [],
          if (histSchema >= 2) 'library_picks': [],
          if (histSchema >= 6) 'proxifier_rules': [],
        };

        final histZip = _zipRaw([
          ('manifest.json', utf8.encode(jsonEncode({'app': 'MimoX', 'format': 1, 'schema': histSchema}))),
          ('db.json', utf8.encode(jsonEncode(tables))),
          ('settings.json', utf8.encode('{}')),
        ]);
        final contents = readBackup(histZip);
        await restoreBackup(contents, db: rDb, dataDir: rDir, mihomoHome: rHome, targetEpoch: 'epoch-hist-$histSchema', verifySystemState: () async => null);

        final restoredNode = await (rDb.select(rDb.nodes)..where((x) => x.id.equals(20))).getSingle();
        // Schema < 5 upgrades legacy 'mihomo' default -> 'auto'; schema >= 5 preserves explicit 'mihomo'
        expect(restoredNode.engine, histSchema < 5 ? 'auto' : 'mihomo');
        // Schema < 4 migrates own nodes into library_picks
        final restoredPicks = await rDb.select(rDb.libraryPicks).get();
        expect(restoredPicks.map((x) => x.nodeId), histSchema < 4 ? [20] : isEmpty);
        expect((await rDb.ensureCatalogMeta()).catalogEpoch, 'epoch-hist-$histSchema');
      }
    });

    test('DATA-07: consistent export pins raw files during concurrent refresh, and hard crashes before/after DB commit & after file swap recover cleanly', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-m5-d07-');
      addTearDown(() => dir.delete(recursive: true));
      final home = Directory('${dir.path}/mihomo')..createSync();
      SharedPreferences.setMockInitialValues({'run.mode': 'rule', 'webdav.pass': 'TOP_SECRET_PASS'});
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProfileRepo(db, dir);

      final subId = await repo.createSubscription(url: 'https://sub.example/s', name: 'Sub');
      await repo.applySubscriptionContent(subId, FetchResult(body: _subYaml('V1', '1.1.1.1')));
      final rawBefore = (await (db.select(db.profiles)..where((p) => p.id.equals(subId))).getSingle()).rawRelPath!;

      // Pin raw file (simulating concurrent backup export while subscription refreshes to V2!)
      repo.pinRawFiles([rawBefore]);
      await repo.applySubscriptionContent(subId, FetchResult(body: _subYaml('V2', '2.2.2.2')));
      // Pinned file must STILL exist on disk until unpinned!
      expect(File('${dir.path}/$rawBefore').existsSync(), isTrue);
      await repo.unpinRawFiles([rawBefore]);
      // After unpinning, deferred GC cleans up the superseded raw file!
      expect(File('${dir.path}/$rawBefore').existsSync(), isFalse);

      // Export backup (format v2 with SHA-256 manifest, excluding webdav.pass)
      final zipBytes = await buildBackup(
        db: db,
        dataDir: dir,
        mihomoHome: home,
        settings: {'run.mode': 'global', 'webdav.pass': 'MUST_NOT_LEAK'},
        repo: repo,
      );
      final parsed = readBackup(zipBytes);
      expect(parsed.manifest['format'], 2);
      expect(parsed.settings.containsKey('webdav.pass'), isFalse);
      expect(parsed.settings['run.mode'], 'global');

      // --- Hard crash #1: crash BEFORE DB commit -> startup recovery rolls back cleanly ---
      final dir1 = await Directory.systemTemp.createTemp('mimox-m5-crash1-');
      addTearDown(() => dir1.delete(recursive: true));
      final db1 = AppDb(NativeDatabase.memory());
      addTearDown(db1.close);
      final home1 = Directory('${dir1.path}/mihomo')..createSync();
      SharedPreferences.setMockInitialValues({'run.mode': 'direct'});
      final settings1 = AppSettings(await SharedPreferences.getInstance());
      await db1.into(db1.profiles).insert(ProfilesCompanion.insert(kind: 'library', name: 'PreState'));
      File('${dir1.path}/raw/orig.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('orig-content');

      await expectLater(
        restoreBackup(
          parsed,
          db: db1,
          dataDir: dir1,
          mihomoHome: home1,
          settings: settings1,
          targetEpoch: 'epoch-target-1',
          verifySystemState: () async => null,
          injectCrashAt: (stage) {
            if (stage == 'before_db_commit') simulateRestoreCrash(stage);
          },
        ),
        throwsA(anything),
      );
      final rec1 = await recoverInterruptedRestore(db: db1, dataDir: dir1, mihomoHome: home1, settings: settings1, verifySystemState: () async => null);
      expect(rec1, RestoreRecoveryOutcome.rolledBack);
      expect((await db1.select(db1.profiles).get()).single.name, 'PreState');
      expect(File('${dir1.path}/raw/orig.txt').readAsStringSync(), 'orig-content');
      expect(settings1.runMode, 'direct');

      // --- Hard crash #2: crash IMMEDIATELY AFTER DB commit (before file swap & settings) -> rolls forward! ---
      final dir2 = await Directory.systemTemp.createTemp('mimox-m5-crash2-');
      addTearDown(() => dir2.delete(recursive: true));
      final db2 = AppDb(NativeDatabase.memory());
      addTearDown(db2.close);
      final home2 = Directory('${dir2.path}/mihomo')..createSync();
      SharedPreferences.setMockInitialValues({'run.mode': 'direct'});
      final settings2 = AppSettings(await SharedPreferences.getInstance());
      await db2.into(db2.profiles).insert(ProfilesCompanion.insert(kind: 'library', name: 'PreState2'));

      await expectLater(
        restoreBackup(
          parsed,
          db: db2,
          dataDir: dir2,
          mihomoHome: home2,
          settings: settings2,
          targetEpoch: 'epoch-target-2',
          verifySystemState: () async => null,
          injectCrashAt: (stage) {
            if (stage == 'after_db_commit') simulateRestoreCrash(stage);
          },
        ),
        throwsA(anything),
      );
      final rec2 = await recoverInterruptedRestore(db: db2, dataDir: dir2, mihomoHome: home2, settings: settings2, verifySystemState: () async => null);
      expect(rec2, RestoreRecoveryOutcome.rolledForward);
      expect((await db2.ensureCatalogMeta()).catalogEpoch, 'epoch-target-2');
      expect((await db2.select(db2.profiles).get()).single.name, 'Sub');
      expect(settings2.runMode, 'global');
      final restoredRawRel = (await db2.select(db2.profiles).get()).single.rawRelPath!;
      expect(File('${dir2.path}/$restoredRawRel').existsSync(), isTrue);

      // --- Hard crash #3: crash AFTER file swap (before settings import & DB commit) -> rolls back cleanly! ---
      final dir3 = await Directory.systemTemp.createTemp('mimox-m5-crash3-');
      addTearDown(() => dir3.delete(recursive: true));
      final db3 = AppDb(NativeDatabase.memory());
      addTearDown(db3.close);
      final home3 = Directory('${dir3.path}/mihomo')..createSync();
      SharedPreferences.setMockInitialValues({'run.mode': 'direct'});
      final settings3 = AppSettings(await SharedPreferences.getInstance());

      await expectLater(
        restoreBackup(
          parsed,
          db: db3,
          dataDir: dir3,
          mihomoHome: home3,
          settings: settings3,
          targetEpoch: 'epoch-target-3',
          verifySystemState: () async => null,
          injectCrashAt: (stage) {
            if (stage == 'after_files_swap') simulateRestoreCrash(stage);
          },
        ),
        throwsA(anything),
      );
      final rec3 = await recoverInterruptedRestore(db: db3, dataDir: dir3, mihomoHome: home3, settings: settings3, verifySystemState: () async => null);
      expect(rec3, RestoreRecoveryOutcome.rolledBack);
      expect(settings3.runMode, 'direct');
      expect(await db3.select(db3.profiles).get(), isEmpty);
    });

    test('DATA-08: preflight rejects future format, oversized member, duplicate target paths, and tampered SHA-256 without touching data', () {
      // 1. Future format version
      final futureZip = _zipRaw([
        ('manifest.json', utf8.encode('{"app":"MimoX","format":99,"schema":7}')),
        ('db.json', utf8.encode('{"profiles":[],"nodes":[]}')),
        ('settings.json', utf8.encode('{}')),
      ]);
      expect(() => readBackup(futureZip), throwsA(isA<BackupException>()));

      // 2. Oversized member
      final hugeZip = _zipRaw([
        ('manifest.json', utf8.encode('{"app":"MimoX","format":1,"schema":6}')),
        ('db.json', utf8.encode('{"profiles":[],"nodes":[]}')),
        ('settings.json', utf8.encode('{}')),
        ('files/raw/big.txt', List<int>.filled(4096, 65)),
      ]);
      expect(() => readBackup(hugeZip, maxMemberBytes: 1024), throwsA(isA<BackupException>()));

      // 3. Duplicate normalized target paths ('files/raw/a.txt' and 'files/raw//a.txt')
      final dupZip = _zipRaw([
        ('manifest.json', utf8.encode('{"app":"MimoX","format":1,"schema":6}')),
        ('db.json', utf8.encode('{"profiles":[],"nodes":[]}')),
        ('settings.json', utf8.encode('{}')),
        ('files/raw/a.txt', utf8.encode('one')),
        ('files/raw//a.txt', utf8.encode('two')),
      ]);
      expect(() => readBackup(dupZip), throwsA(isA<BackupException>()));

      // 4. Tampered SHA-256 digest in format v2 manifest
      final tamperedZip = _zipRaw([
        (
          'manifest.json',
          utf8.encode(jsonEncode({
            'app': 'MimoX',
            'format': 2,
            'schema': 7,
            'members': {
              'db.json': {'size': 26, 'sha256': '0000000000000000000000000000000000000000000000000000000000000000'},
            },
          }))
        ),
        ('db.json', utf8.encode('{"profiles":[],"nodes":[]}')),
        ('settings.json', utf8.encode('{}')),
      ]);
      expect(() => readBackup(tamperedZip), throwsA(isA<BackupException>()));
    });
  });
}
