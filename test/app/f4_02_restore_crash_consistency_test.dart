import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/recovery_barrier.dart';
import 'package:mimox/app/settings.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _yamlOld = '''
proxies:
  - name: OldNode
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: old
proxy-groups:
  - name: Proxy
    type: select
    proxies: [OldNode]
rules:
  - MATCH,Proxy
''';

const _yamlNew = '''
proxies:
  - name: NewNode
    type: ss
    server: 2.2.2.2
    port: 443
    cipher: aes-128-gcm
    password: new
proxy-groups:
  - name: Proxy
    type: select
    proxies: [NewNode]
rules:
  - MATCH,Proxy
''';

String _sha256(String text) => sha256.convert(utf8.encode(text)).toString();

Future<BackupContents> _buildRichBackup({
  required Map<String, Object?> settings,
  required Map<String, String> mihomoFiles,
  String subName = 'BackupSub',
}) async {
  final srcDir = await Directory.systemTemp.createTemp('mimox-f402-src-');
  final srcHome = await Directory('${srcDir.path}/mihomo').create();
  for (final e in mihomoFiles.entries) {
    final f = File('${srcHome.path}/${e.key}');
    await f.parent.create(recursive: true);
    await f.writeAsString(e.value);
  }
  final srcDb = AppDb(NativeDatabase.memory());
  try {
    final repo = ProfileRepo(srcDb, srcDir);
    final subId = await repo.createSubscription(url: 'https://sub.example/f402', name: subName);
    await repo.applySubscriptionContent(subId, FetchResult(body: _yamlNew));
    final zip = await buildBackup(
      db: srcDb,
      dataDir: srcDir,
      mihomoHome: srcHome,
      settings: settings,
      repo: repo,
    );
    return readBackup(zip);
  } finally {
    await srcDb.close();
    await srcDir.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F4-02 cross-storage restore crash consistency (SQLite + Settings + Files)', () {
    test('F4-02-A: crash after settings written and before DB commit rolls back DB, Settings, and Files', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f402-a-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final home = await Directory('${dir.path}/mihomo').create();
      await File('${home.path}/existing.mrs').writeAsString('old-provider-v1');
      SharedPreferences.setMockInitialValues({'net.mixedPort': 7890, 'run.mode': 'rule', 'onlyOldKey': 'keepMe'});
      final settings = AppSettings(await SharedPreferences.getInstance());
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProfileRepo(db, dir);
      final oldSub = await repo.createSubscription(url: 'https://sub.example/old', name: 'OldSub');
      await repo.applySubscriptionContent(oldSub, FetchResult(body: _yamlOld));
      final oldRow = await (db.select(db.profiles)..where((p) => p.id.equals(oldSub))).getSingle();
      final origEpoch = (await db.ensureCatalogMeta()).catalogEpoch;

      final backup = await _buildRichBackup(
        settings: {'net.mixedPort': 9999, 'run.mode': 'global', 'onlyNewKey': 'dropOnRollback'},
        mihomoFiles: {'existing.mrs': 'new-provider-v2', 'brand_new.mrs': 'brand-new-v2'},
      );

      // Crash AFTER settings.import() has mutated SharedPreferences, BEFORE SQLite commits!
      await expectLater(
        restoreBackup(
          backup,
          db: db,
          dataDir: dir,
          mihomoHome: home,
          settings: settings,
          targetEpoch: 'epoch-f402-a',
          verifySystemState: () async => null,
          injectCrashAt: (stage) {
            if (stage == 'after_settings_import') simulateRestoreCrash(stage);
          },
        ),
        throwsA(anything),
      );

      // Immediately after crash (before recovery): SQLite rolled back, settings temporarily had NEW values!
      expect((await db.ensureCatalogMeta()).catalogEpoch, origEpoch);
      expect(settings.mixedPort, 9999, reason: 'proves SharedPreferences was already mutated before crash');
      expect(await RecoveryBarrier(dir).isActive(), isTrue);
      expect(await File('${dir.path}/restore-journal.json').exists(), isTrue);

      // Startup recovery rolls back Settings AND Files to match rolled-back SQLite!
      final report = await recoverInterruptedRestoreDetailed(
        db: db,
        dataDir: dir,
        mihomoHome: home,
        settings: settings,
        verifySystemState: () async => null,
      );
      expect(report.outcome, RestoreRecoveryOutcome.rolledBack);
      expect(await RecoveryBarrier(dir).isActive(), isFalse);
      expect(await File('${dir.path}/restore-journal.json').exists(), isFalse);

      // 100% consistent across DB, Settings, raw files, and mihomo files!
      final profiles = await db.select(db.profiles).get();
      expect(profiles.any((p) => p.name == 'OldSub'), isTrue);
      expect(profiles.any((p) => p.name == 'BackupSub'), isFalse);
      expect(settings.mixedPort, 7890);
      expect(settings.runMode, 'rule');
      expect(settings.prefs.getString('onlyOldKey'), 'keepMe');
      expect(settings.prefs.getString('onlyNewKey'), isNull);
      expect(File('${dir.path}/${oldRow.rawRelPath!}').readAsStringSync(), _yamlOld);
      expect(File('${home.path}/existing.mrs').readAsStringSync(), 'old-provider-v1');
      expect(File('${home.path}/brand_new.mrs').existsSync(), isFalse);
    });

    test('F4-02-B: original file did NOT exist + new file promoted -> rollback deletes orphan new file', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f402-b-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final home = await Directory('${dir.path}/mihomo').create();
      // Notice: neither raw/ nor mihomo/nested/brand_new.mrs exists initially!
      SharedPreferences.setMockInitialValues({'net.mixedPort': 7890});
      final settings = AppSettings(await SharedPreferences.getInstance());
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);

      final backup = await _buildRichBackup(
        settings: {'net.mixedPort': 8888},
        mihomoFiles: {'nested/brand_new.mrs': 'orphan-candidate'},
      );

      await expectLater(
        restoreBackup(
          backup,
          db: db,
          dataDir: dir,
          mihomoHome: home,
          settings: settings,
          targetEpoch: 'epoch-f402-b',
          verifySystemState: () async => null,
          injectCrashAt: (stage) {
            if (stage == 'before_db_commit') simulateRestoreCrash(stage);
          },
        ),
        throwsA(anything),
      );
      expect(File('${home.path}/nested/brand_new.mrs').existsSync(), isTrue);

      final report = await recoverInterruptedRestoreDetailed(
        db: db,
        dataDir: dir,
        mihomoHome: home,
        settings: settings,
        verifySystemState: () async => null,
      );
      expect(report.outcome, RestoreRecoveryOutcome.rolledBack);
      expect(File('${home.path}/nested/brand_new.mrs').existsSync(), isFalse);
      expect(Directory('${home.path}/nested').existsSync(), isFalse);
      final rawDir = Directory('${dir.path}/raw');
      if (await rawDir.exists()) {
        expect(await rawDir.list(recursive: true).where((e) => e is File).toList(), isEmpty);
      }
      expect(settings.mixedPort, 7890);
    });

    test('F4-02-C: mihomo partial promotion crash at file N restores all files with exact SHA-256', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f402-c-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final home = await Directory('${dir.path}/mihomo').create();
      final origContents = {
        'a.mrs': 'orig-a-content',
        'b.mrs': 'orig-b-content',
        'sub/c.mrs': 'orig-c-content',
      };
      for (final e in origContents.entries) {
        final f = File('${home.path}/${e.key}');
        await f.parent.create(recursive: true);
        await f.writeAsString(e.value);
      }
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);
      final backup = await _buildRichBackup(
        settings: {'net.mixedPort': 8111},
        mihomoFiles: {
          'a.mrs': 'new-a',
          'b.mrs': 'new-b',
          'sub/c.mrs': 'new-c',
          'sub/d_new.mrs': 'new-d-orphan',
        },
      );

      // Crash right before promoting the 3rd manifest file (mid-mihomo promotion!)
      await expectLater(
        restoreBackup(
          backup,
          db: db,
          dataDir: dir,
          mihomoHome: home,
          targetEpoch: 'epoch-f402-c',
          verifySystemState: () async => null,
          injectCrashAt: (stage) {
            if (stage == 'during_file_swap:2') simulateRestoreCrash(stage);
          },
        ),
        throwsA(anything),
      );

      final report = await recoverInterruptedRestoreDetailed(
        db: db,
        dataDir: dir,
        mihomoHome: home,
        verifySystemState: () async => null,
      );
      expect(report.outcome, RestoreRecoveryOutcome.rolledBack);
      for (final e in origContents.entries) {
        final actual = File('${home.path}/${e.key}').readAsStringSync();
        expect(_sha256(actual), _sha256(e.value), reason: 'SHA-256 must match original for ${e.key}');
      }
      expect(File('${home.path}/sub/d_new.mrs').existsSync(), isFalse);
    });

    test('F4-02-D: crash mid-rollback preserves journal and succeeds idempotently on next restart', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f402-d-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final home = await Directory('${dir.path}/mihomo').create();
      await File('${home.path}/p1.mrs').writeAsString('orig-p1');
      await File('${home.path}/p2.mrs').writeAsString('orig-p2');
      SharedPreferences.setMockInitialValues({'net.mixedPort': 7890});
      final settings = AppSettings(await SharedPreferences.getInstance());
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);

      final backup = await _buildRichBackup(
        settings: {'net.mixedPort': 9001},
        mihomoFiles: {'p1.mrs': 'new-p1', 'p2.mrs': 'new-p2', 'p3_new.mrs': 'new-p3'},
      );

      await expectLater(
        restoreBackup(
          backup,
          db: db,
          dataDir: dir,
          mihomoHome: home,
          settings: settings,
          targetEpoch: 'epoch-f402-d',
          verifySystemState: () async => null,
          injectCrashAt: (stage) {
            if (stage == 'before_db_commit') simulateRestoreCrash(stage);
          },
        ),
        throwsA(anything),
      );

      // Crash TWICE during rollback: first mid-file rollback, then mid-settings rollback!
      for (final crashStage in ['during_recovery_rollback_file:1', 'during_recovery_settings_rollback']) {
        await expectLater(
          recoverInterruptedRestoreDetailed(
            db: db,
            dataDir: dir,
            mihomoHome: home,
            settings: settings,
            verifySystemState: () async => null,
            injectCrashAt: (stage) {
              if (stage == crashStage) simulateRestoreCrash(stage);
            },
          ),
          throwsA(anything),
        );
        expect(await File('${dir.path}/restore-journal.json').exists(), isTrue);
        expect(await RecoveryBarrier(dir).isActive(), isTrue);
      }

      // Third boot completes rollback cleanly!
      final finalReport = await recoverInterruptedRestoreDetailed(
        db: db,
        dataDir: dir,
        mihomoHome: home,
        settings: settings,
        verifySystemState: () async => null,
      );
      expect(finalReport.outcome, RestoreRecoveryOutcome.rolledBack);
      expect(await File('${dir.path}/restore-journal.json').exists(), isFalse);
      expect(await RecoveryBarrier(dir).isActive(), isFalse);
      expect(File('${home.path}/p1.mrs').readAsStringSync(), 'orig-p1');
      expect(File('${home.path}/p2.mrs').readAsStringSync(), 'orig-p2');
      expect(File('${home.path}/p3_new.mrs').existsSync(), isFalse);
      expect(settings.mixedPort, 7890);
    });

    test('F4-02-E: tampered target file hash fails verification, preserves journal, enters RecoveryRequired', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f402-e-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final home = await Directory('${dir.path}/mihomo').create();
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);
      final backup = await _buildRichBackup(
        settings: {'net.mixedPort': 8222},
        mihomoFiles: {'verify.mrs': 'expected-payload'},
      );

      // Tamper with target file immediately after DB commit (before verification!)
      await expectLater(
        restoreBackup(
          backup,
          db: db,
          dataDir: dir,
          mihomoHome: home,
          targetEpoch: 'epoch-f402-e',
          verifySystemState: () async => null,
          injectFaultAt: (stage) async {
            if (stage == 'after_db_commit') {
              await File('${home.path}/verify.mrs').writeAsString('TAMPERED-BYTES');
            }
          },
        ),
        throwsA(isA<BackupException>()),
      );

      expect(await RecoveryBarrier(dir).isActive(), isTrue);
      expect(await File('${dir.path}/restore-journal.json').exists(), isTrue);

      // Startup recovery ALSO refuses to mark success while target hash is mismatched!
      final report = await recoverInterruptedRestoreDetailed(
        db: db,
        dataDir: dir,
        mihomoHome: home,
        verifySystemState: () async => null,
      );
      expect(report.outcome, RestoreRecoveryOutcome.recoveryRequired);
      expect(report.journalPreserved, isTrue);
      expect(await RecoveryBarrier(dir).isActive(), isTrue);
      expect(await File('${dir.path}/restore-journal.json').exists(), isTrue);
    });

    test('F4-02-F: fault injection preserves exact production stage ordering without path divergence', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f402-f-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final home = await Directory('${dir.path}/mihomo').create();
      SharedPreferences.setMockInitialValues({'net.mixedPort': 7890});
      final settings = AppSettings(await SharedPreferences.getInstance());
      final db = AppDb(NativeDatabase.memory());
      addTearDown(db.close);
      final backup = await _buildRichBackup(
        settings: {'net.mixedPort': 8777},
        mihomoFiles: {'order.mrs': 'ordered'},
      );

      final observedStages = <String>[];
      await restoreBackup(
        backup,
        db: db,
        dataDir: dir,
        mihomoHome: home,
        settings: settings,
        targetEpoch: 'epoch-f402-f',
        verifySystemState: () async => null,
        injectFaultAt: (stage) async {
          observedStages.add(stage);
        },
      );

      // Exact unified order: files swap -> settings import -> DB commit -> committed journal -> delete journal -> barrier clear!
      expect(observedStages.indexOf('during_files_swap'), lessThan(observedStages.indexOf('after_files_swap')));
      expect(observedStages.indexOf('after_files_swap'), lessThan(observedStages.indexOf('during_settings_import')));
      expect(observedStages.indexOf('during_settings_import'), lessThan(observedStages.indexOf('after_settings_import')));
      expect(observedStages.indexOf('after_settings_import'), lessThan(observedStages.indexOf('before_db_commit')));
      expect(observedStages.indexOf('before_db_commit'), lessThan(observedStages.indexOf('after_db_commit')));
      expect(observedStages.indexOf('after_db_commit'), lessThan(observedStages.indexOf('before_committed_journal')));
      expect(observedStages.indexOf('before_committed_journal'), lessThan(observedStages.indexOf('before_journal_delete')));
      expect(observedStages.indexOf('before_journal_delete'), lessThan(observedStages.indexOf('before_barrier_clear')));
    });
  });
}
