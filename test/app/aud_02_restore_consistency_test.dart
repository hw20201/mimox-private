import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/recovery_barrier.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/settings.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _v1Yaml = '''
proxies:
  - name: OldNode
    type: ss
    server: 1.1.1.1
    port: 443
    cipher: aes-128-gcm
    password: pass
proxy-groups:
  - name: Proxy
    type: select
    proxies: [OldNode]
rules:
  - MATCH,Proxy
''';

const _v2Yaml = '''
proxies:
  - name: NewNode
    type: ss
    server: 2.2.2.2
    port: 443
    cipher: aes-128-gcm
    password: pass
proxy-groups:
  - name: Proxy
    type: select
    proxies: [NewNode]
rules:
  - MATCH,Proxy
''';

class _RunningCoreStub extends CoreController {
  _RunningCoreStub({this.running = true});
  bool running;
  final _ctrl = StreamController<CoreStatus>.broadcast();
  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  Future<bool> start(StartRequest req) async => true;
  @override
  Future<void> stop() async => running = false;
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  void dispose() => _ctrl.close();
}

Future<BackupContents> _makeTargetBackup(Directory scratchParent) async {
  final srcDir = await scratchParent.createTemp('src-');
  final srcHome = await Directory('${srcDir.path}/mihomo').create();
  await File('${srcHome.path}/cache.mrs').writeAsString('new-cache-v2');
  final srcDb = AppDb(NativeDatabase.memory());
  try {
    final repo = ProfileRepo(srcDb, srcDir);
    final subId = await repo.createSubscription(url: 'https://sub.example/v2', name: 'TargetSub');
    await repo.applySubscriptionContent(subId, FetchResult(body: _v2Yaml));
    final zip = await buildBackup(
      db: srcDb,
      dataDir: srcDir,
      mihomoHome: srcHome,
      settings: {'net.mixedPort': 8899, 'run.mode': 'global'},
      repo: repo,
    );
    return readBackup(zip);
  } finally {
    await srcDb.close();
    await srcDir.delete(recursive: true);
  }
}

Future<({Directory dir, Directory home, AppDb db, AppSettings settings, String origRawRel})> _makeLiveEnv() async {
  final dir = await Directory.systemTemp.createTemp('mimox-aud02-');
  addTearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  final home = await Directory('${dir.path}/mihomo').create();
  await File('${home.path}/cache.mrs').writeAsString('old-cache-v1');
  SharedPreferences.setMockInitialValues({'net.mixedPort': 7890, 'run.mode': 'rule'});
  final settings = AppSettings(await SharedPreferences.getInstance());
  final db = AppDb(NativeDatabase.memory());
  addTearDown(db.close);
  final repo = ProfileRepo(db, dir);
  final subId = await repo.createSubscription(url: 'https://sub.example/v1', name: 'OrigSub');
  await repo.applySubscriptionContent(subId, FetchResult(body: _v1Yaml));
  final row = await (db.select(db.profiles)..where((p) => p.id.equals(subId))).getSingle();
  return (dir: dir, home: home, db: db, settings: settings, origRawRel: row.rawRelPath!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AUD-02 two-phase crash-safe restore & mandatory system verification', () {
    test('Phase A crash before DB commit rolls back cleanly with zero split-brain', () async {
      final env = await _makeLiveEnv();
      final backup = await _makeTargetBackup(Directory.systemTemp);

      await expectLater(
        restoreBackup(
          backup,
          db: env.db,
          dataDir: env.dir,
          mihomoHome: env.home,
          settings: env.settings,
          targetEpoch: 'epoch-a-1',
          verifySystemState: () async => null,
          injectCrashAt: (s) {
            if (s == 'before_db_commit') simulateRestoreCrash(s);
          },
        ),
        throwsA(anything),
      );
      expect(await RecoveryBarrier(env.dir).isActive(), isTrue);

      final report = await recoverInterruptedRestoreDetailed(
        db: env.db,
        dataDir: env.dir,
        mihomoHome: env.home,
        settings: env.settings,
        verifySystemState: () async => null,
      );
      expect(report.outcome, RestoreRecoveryOutcome.rolledBack);
      expect(await RecoveryBarrier(env.dir).isActive(), isFalse);
      final profiles = await env.db.select(env.db.profiles).get();
      expect(profiles.any((p) => p.name == 'OrigSub'), isTrue);
      expect(File('${env.dir.path}/${env.origRawRel}').existsSync(), isTrue);
      expect(env.settings.mixedPort, 7890);
    });

    for (final stage in [
      'during_files_swap',
      'after_files_swap',
      'during_settings_import',
      'after_settings_import',
      'before_db_commit',
    ]) {
      test('Phase A crash at $stage rolls back DB, files, and settings cleanly on restart', () async {
        final env = await _makeLiveEnv();
        final backup = await _makeTargetBackup(Directory.systemTemp);

        await expectLater(
          restoreBackup(
            backup,
            db: env.db,
            dataDir: env.dir,
            mihomoHome: env.home,
            settings: env.settings,
            targetEpoch: 'epoch-a-$stage',
            verifySystemState: () async => null,
            injectCrashAt: (s) {
              if (s == stage) simulateRestoreCrash(s);
            },
          ),
          throwsA(anything),
        );
        expect(await RecoveryBarrier(env.dir).isActive(), isTrue);

        final report = await recoverInterruptedRestoreDetailed(
          db: env.db,
          dataDir: env.dir,
          mihomoHome: env.home,
          settings: env.settings,
          verifySystemState: () async => null,
        );
        expect(report.outcome, RestoreRecoveryOutcome.rolledBack);
        expect(await RecoveryBarrier(env.dir).isActive(), isFalse);
        final profiles = await env.db.select(env.db.profiles).get();
        expect(profiles.any((p) => p.name == 'OrigSub'), isTrue);
        expect(File('${env.dir.path}/${env.origRawRel}').existsSync(), isTrue);
        expect(File('${env.home.path}/cache.mrs').readAsStringSync(), 'old-cache-v1');
        expect(env.settings.mixedPort, 7890);
        expect(env.settings.runMode, 'rule');
      });
    }

    for (final stage in [
      'after_db_commit',
      'before_committed_journal',
      'before_journal_delete',
      'before_barrier_clear',
    ]) {
      test('Phase B failure/crash at $stage NEVER runs pre-commit undo and rolls forward deterministically', () async {
        final env = await _makeLiveEnv();
        final backup = await _makeTargetBackup(Directory.systemTemp);

        // Inject a real exception (NOT just _SimulatedCrash) for post-commit fault stages
        // to prove unified catch NEVER rolls back files/settings after SQLite commit!
        final isPostCommitFault = stage == 'before_committed_journal' ||
            stage == 'before_journal_delete' ||
            stage == 'before_barrier_clear';

        await expectLater(
          restoreBackup(
            backup,
            db: env.db,
            dataDir: env.dir,
            mihomoHome: env.home,
            settings: env.settings,
            targetEpoch: 'epoch-b-$stage',
            verifySystemState: () async => null,
            injectCrashAt: isPostCommitFault
                ? null
                : (s) {
                    if (s == stage) simulateRestoreCrash(s);
                  },
            injectFaultAt: isPostCommitFault
                ? (s) async {
                    if (s == stage) throw FileSystemException('injected I/O failure at $stage');
                  }
                : null,
          ),
          throwsA(anything),
        );

        // Immediately after fault: DB MUST remain committed and barrier MUST remain active!
        expect((await env.db.ensureCatalogMeta()).catalogEpoch, 'epoch-b-$stage');
        expect(await RecoveryBarrier(env.dir).isActive(), isTrue);

        if (stage == 'before_committed_journal' || stage == 'before_journal_delete' || stage == 'before_barrier_clear') {
          // Files & settings MUST NOT have been undone after DB commit!
          expect(env.settings.mixedPort, 8899);
          expect(File('${env.home.path}/cache.mrs').readAsStringSync(), 'new-cache-v2');
        }

        // Recovery must succeed deterministically on restart (except before_barrier_clear where journal was already deleted).
        final report = await recoverInterruptedRestoreDetailed(
          db: env.db,
          dataDir: env.dir,
          mihomoHome: env.home,
          settings: env.settings,
          verifySystemState: () async => null,
        );
        if (stage == 'before_barrier_clear') {
          // Journal was already deleted, so barrier stays active until explicit verification clears it.
          expect(report.outcome, RestoreRecoveryOutcome.recoveryRequired);
          expect(await RecoveryBarrier(env.dir).isActive(), isTrue);
        } else {
          expect(report.outcome, RestoreRecoveryOutcome.rolledForward);
          expect(await RecoveryBarrier(env.dir).isActive(), isFalse);
          expect(await File('${env.dir.path}/restore-journal.json').exists(), isFalse);
        }
        // Final state is 100% consistent: DB, files, and settings all match TargetSub (v2)!
        final profiles = await env.db.select(env.db.profiles).get();
        final target = profiles.firstWhere((p) => p.name == 'TargetSub');
        expect(File('${env.dir.path}/${target.rawRelPath!}').existsSync(), isTrue);
        expect(File('${env.home.path}/cache.mrs').readAsStringSync(), 'new-cache-v2');
        expect(env.settings.mixedPort, 8899);
        expect(env.settings.runMode, 'global');
      });
    }

    test('system state verification failure keeps barrier and NEVER undoes committed DB/files/settings', () async {
      final env = await _makeLiveEnv();
      final backup = await _makeTargetBackup(Directory.systemTemp);

      await expectLater(
        restoreBackup(
          backup,
          db: env.db,
          dataDir: env.dir,
          mihomoHome: env.home,
          settings: env.settings,
          targetEpoch: 'epoch-sysfail',
          verifySystemState: () async => 'sysproxy still hijacked',
        ),
        throwsA(isA<BackupException>()),
      );

      // DB, files, settings all stay on target (no split-brain undo!), barrier + journal stay active.
      expect((await env.db.ensureCatalogMeta()).catalogEpoch, 'epoch-sysfail');
      expect(env.settings.mixedPort, 8899);
      expect(await RecoveryBarrier(env.dir).isActive(), isTrue);
      expect(await File('${env.dir.path}/restore-journal.json').exists(), isTrue);

      // Recovery while system state is still unclean MUST keep barrier active.
      final stillBlocked = await recoverInterruptedRestoreDetailed(
        db: env.db,
        dataDir: env.dir,
        mihomoHome: env.home,
        settings: env.settings,
        verifySystemState: () async => 'sysproxy still hijacked',
      );
      expect(stillBlocked.outcome, RestoreRecoveryOutcome.recoveryRequired);
      expect(await RecoveryBarrier(env.dir).isActive(), isTrue);

      // Once system state verifies clean, recovery finishes and clears barrier.
      final recovered = await recoverInterruptedRestoreDetailed(
        db: env.db,
        dataDir: env.dir,
        mihomoHome: env.home,
        settings: env.settings,
        verifySystemState: () async => null,
      );
      expect(recovered.outcome, RestoreRecoveryOutcome.rolledForward);
      expect(await RecoveryBarrier(env.dir).isActive(), isFalse);
    });

    test('repeated crashes during roll-forward (files + settings + committed journal) remain idempotent', () async {
      final env = await _makeLiveEnv();
      final backup = await _makeTargetBackup(Directory.systemTemp);

      await expectLater(
        restoreBackup(
          backup,
          db: env.db,
          dataDir: env.dir,
          mihomoHome: env.home,
          settings: env.settings,
          targetEpoch: 'epoch-repeat',
          verifySystemState: () async => null,
          injectCrashAt: (s) {
            if (s == 'after_db_commit') simulateRestoreCrash(s);
          },
        ),
        throwsA(anything),
      );

      for (final crashStage in ['during_recovery_rollforward', 'during_recovery_settings', 'before_committed_journal']) {
        await expectLater(
          recoverInterruptedRestoreDetailed(
            db: env.db,
            dataDir: env.dir,
            mihomoHome: env.home,
            settings: env.settings,
            verifySystemState: () async => null,
            injectCrashAt: (s) {
              if (s == crashStage) simulateRestoreCrash(s);
            },
          ),
          throwsA(anything),
        );
        expect(await RecoveryBarrier(env.dir).isActive(), isTrue);
        expect(await File('${env.dir.path}/restore-journal.json').exists(), isTrue);
      }

      final ok = await recoverInterruptedRestoreDetailed(
        db: env.db,
        dataDir: env.dir,
        mihomoHome: env.home,
        settings: env.settings,
        verifySystemState: () async => null,
      );
      expect(ok.outcome, RestoreRecoveryOutcome.rolledForward);
      expect(await RecoveryBarrier(env.dir).isActive(), isFalse);
      expect(env.settings.mixedPort, 8899);
    });

    test('AppState startup recovery refuses to clear Recovery Barrier if core is still running', () async {
      final env = await _makeLiveEnv();
      final backup = await _makeTargetBackup(Directory.systemTemp);
      await expectLater(
        restoreBackup(
          backup,
          db: env.db,
          dataDir: env.dir,
          mihomoHome: env.home,
          settings: env.settings,
          targetEpoch: 'epoch-appstate-run',
          verifySystemState: () async => null,
          injectCrashAt: (s) {
            if (s == 'after_db_commit') simulateRestoreCrash(s);
          },
        ),
        throwsA(anything),
      );

      final prefs = await SharedPreferences.getInstance();
      final state = await AppState.openForTest(
        db: env.db,
        core: _RunningCoreStub(running: true),
        prefs: prefs,
        dataDir: env.dir,
        tunSupportedOverride: false,
      );
      addTearDown(state.dispose);

      expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
      expect(state.activeRecoveryBarrier, isNotNull);
      expect(await RecoveryBarrier(env.dir).isActive(), isTrue);
    });
  });
}
