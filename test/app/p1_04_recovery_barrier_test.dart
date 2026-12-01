import 'dart:convert';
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
import 'package:mimox/core_bridge/tun_service.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _subYamlA = '''
proxies:
  - {name: Alpha, type: socks5, server: 10.0.0.1, port: 1080}
proxy-groups:
  - {name: PROXY, type: select, proxies: [Alpha, DIRECT]}
rules:
  - MATCH,PROXY
''';

class _StubCore extends CoreController {
  bool _running = false;
  bool failSysProxyRestore = false;
  bool failStaleSysProxy = false;
  int startCalls = 0;

  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => _running;
  @override
  bool get supportsSystemProxy => true;
  @override
  Future<bool> start(StartRequest req) async {
    startCalls++;
    _running = true;
    return true;
  }

  @override
  Future<void> stop() async => _running = false;
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;

  @override
  Future<SystemProxyResult> setSystemProxyDetailed(bool enabled, {int port = 7890, bool force = false}) async {
    if (!enabled && failSysProxyRestore) {
      return const SystemProxyResult(
        status: 'error',
        classification: 'unknown',
        error: 'registry access denied',
      );
    }
    return enabled ? SystemProxyResult.applied : SystemProxyResult.noop;
  }

  @override
  Future<SystemProxyResult> restoreStaleSystemProxyDetailed({bool force = false}) async {
    if (failStaleSysProxy) {
      return const SystemProxyResult(
        status: 'error',
        classification: 'unknown',
        error: 'stale proxy restore failed',
      );
    }
    return SystemProxyResult.noop;
  }
}

class _FailingStopTunService extends TunService {
  const _FailingStopTunService({this.failStop = true});
  final bool failStop;

  @override
  Future<TunStatus> status() async => const TunStatus(installed: true, running: true, version: 6);

  @override
  Future<TunStatus> stop({String? owner, String? leaseId, int? generation}) async => failStop
      ? const TunStatus(installed: true, running: true, version: 6, error: 'pipe timeout')
      : const TunStatus(installed: true, running: false, version: 6);

  @override
  Future<TunStatus> stopProxify({String? owner, String? leaseId, int? generation}) async => failStop
      ? const TunStatus(installed: true, proxify: true, version: 6, error: 'pipe timeout')
      : const TunStatus(installed: true, proxify: false, version: 6);
}

Future<BackupContents> _makeValidBackup(Directory tempRoot) async {
  final srcDir = await Directory('${tempRoot.path}/src').create(recursive: true);
  final srcHome = await Directory('${tempRoot.path}/src-home').create(recursive: true);
  final srcDb = AppDb(NativeDatabase.memory());
  final srcRepo = ProfileRepo(srcDb, srcDir);
  try {
    final id = await srcRepo.createSubscription(url: 'https://sub.example/a', name: 'SubA');
    await srcRepo.applySubscriptionContent(id, const FetchResult(body: _subYamlA));
    final zip = await buildBackup(
      db: srcDb,
      dataDir: srcDir,
      mihomoHome: srcHome,
      settings: const {'net.mixedPort': 7899},
      repo: srcRepo,
    );
    return readBackup(zip);
  } finally {
    await srcDb.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('P1-04: corrupt restore journal is preserved untouched and enters Recovery Required', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p104-corrupt-j-');
    final home = await Directory('${dir.path}/mihomo').create();
    addTearDown(() => dir.delete(recursive: true));

    final jf = File('${dir.path}/restore-journal.json');
    const brokenContent = '{"version":2,"phase":"switching","targetEpoch":"epoch-x","checksum":"deadbeef"}';
    await jf.writeAsString(brokenContent, flush: true);

    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);

    final report = await recoverInterruptedRestoreDetailed(db: db, dataDir: dir, mihomoHome: home, verifySystemState: () async => null);
    expect(report.outcome, RestoreRecoveryOutcome.recoveryRequired);
    expect(report.reason, 'JOURNAL_CORRUPT');
    expect(report.journalPreserved, isTrue);

    // Original corrupt journal MUST still exist untouched on disk!
    expect(await jf.exists(), isTrue);
    expect(await jf.readAsString(), brokenContent);

    // Recovery barrier MUST be active on disk.
    final barrier = await RecoveryBarrier(dir).read();
    expect(barrier, isNotNull);
    expect(barrier!.reason, 'JOURNAL_CORRUPT');

    // AppState startup must stay in Recovery Required and refuse new deployments.
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final core = _StubCore();
    final state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(state.dispose);

    expect(state.runtimeFacts.outcome, SessionOutcome.recoveryRequired);
    expect(state.runtimeFacts.deploymentPhase, DeploymentPhase.recoveryRequired);
    expect(state.activeRecoveryBarrier, isNotNull);

    await state.connect();
    expect(core.startCalls, 0, reason: 'new deployments must be blocked while recovery barrier is active');
  });

  test('P1-04: missing backup raw file or tampered staged file keeps Recovery Required', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p104-bad-bak-');
    final home = await Directory('${dir.path}/mihomo').create();
    addTearDown(() => dir.delete(recursive: true));

    final valid = await _makeValidBackup(dir);
    // Construct a BackupContents whose profile points to a missing raw file
    final brokenMissingFile = BackupContents(
      valid.manifest,
      valid.tables,
      valid.settings,
      const {}, // missing files!
    );

    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);

    await expectLater(
      restoreBackup(brokenMissingFile, db: db, dataDir: dir, mihomoHome: home, verifySystemState: () async => null),
      throwsA(isA<BackupException>()),
    );
    final barrier = await RecoveryBarrier(dir).read();
    expect(barrier, isNotNull);
    expect(barrier!.reason, 'BACKUP_CORRUPT');

    // Next startup must still see Recovery Required (barrier was NOT cleared).
    final report = await recoverInterruptedRestoreDetailed(db: db, dataDir: dir, mihomoHome: home, verifySystemState: () async => null);
    expect(report.outcome, RestoreRecoveryOutcome.recoveryRequired);
  });

  test('P1-04: staged raw file checksum mismatch during recovery keeps journal and barrier', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p104-hash-');
    final home = await Directory('${dir.path}/mihomo').create();
    addTearDown(() => dir.delete(recursive: true));

    final valid = await _makeValidBackup(dir);
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);

    // Crash right after DB commit so staging dir + journal remain on disk
    await expectLater(
      restoreBackup(
        valid,
        db: db,
        dataDir: dir,
        mihomoHome: home,
        targetEpoch: 'epoch-tamper',
        verifySystemState: () async => null,
        injectCrashAt: (stage) {
          if (stage == 'after_db_commit') simulateRestoreCrash(stage);
        },
      ),
      throwsA(anything),
    );

    // Corrupt restored/staged raw file on disk to simulate storage corruption
    final jf = File('${dir.path}/restore-journal.json');
    final j = Map<String, Object?>.from(jsonDecode(await jf.readAsString()) as Map);
    final rawDir = Directory('${dir.path}/raw');
    final stagedRaw = Directory(j['stagedRawPath'] as String);
    for (final root in [rawDir, stagedRaw]) {
      if (await root.exists()) {
        await for (final entity in root.list(recursive: true)) {
          if (entity is File) {
            await entity.writeAsString('CORRUPTED_BYTES', flush: true);
          }
        }
      }
    }

    final report = await recoverInterruptedRestoreDetailed(db: db, dataDir: dir, mihomoHome: home, verifySystemState: () async => null);
    expect(report.outcome, RestoreRecoveryOutcome.recoveryRequired);
    expect(report.reason, 'BACKUP_CORRUPT');
    expect(await jf.exists(), isTrue, reason: 'journal must remain preserved on checksum mismatch');
    expect(await RecoveryBarrier(dir).isActive(), isTrue);
  });

  test('P1-04: crash during recovery itself leaves journal & barrier intact for next startup', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p104-double-crash-');
    final home = await Directory('${dir.path}/mihomo').create();
    addTearDown(() => dir.delete(recursive: true));

    final valid = await _makeValidBackup(dir);
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance());

    // First crash: after DB commit
    await expectLater(
      restoreBackup(
        valid,
        db: db,
        dataDir: dir,
        mihomoHome: home,
        settings: settings,
        targetEpoch: 'epoch-double',
        verifySystemState: () async => null,
        injectCrashAt: (stage) {
          if (stage == 'after_db_commit') simulateRestoreCrash(stage);
        },
      ),
      throwsA(anything),
    );

    // Second crash: right inside startup recovery roll-forward!
    await expectLater(
      recoverInterruptedRestoreDetailed(
        db: db,
        dataDir: dir,
        mihomoHome: home,
        settings: settings,
        verifySystemState: () async => null,
        injectCrashAt: (stage) {
          if (stage == 'during_recovery_rollforward') simulateRestoreCrash(stage);
        },
      ),
      throwsA(anything),
    );
    expect(await File('${dir.path}/restore-journal.json').exists(), isTrue);
    expect(await RecoveryBarrier(dir).isActive(), isTrue);

    // Third startup without crash: idempotently finishes roll-forward, verifies, and clears barrier!
    final finalReport = await recoverInterruptedRestoreDetailed(
      db: db,
      dataDir: dir,
      mihomoHome: home,
      settings: settings,
      verifySystemState: () async => null,
    );
    expect(finalReport.outcome, RestoreRecoveryOutcome.rolledForward);
    expect(await File('${dir.path}/restore-journal.json').exists(), isFalse);
    expect(await RecoveryBarrier(dir).isActive(), isFalse);
    expect(settings.mixedPort, 7899);
  });

  test('P1-04: post-restore verification failure keeps Recovery Required barrier active', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p104-verify-fail-');
    final home = await Directory('${dir.path}/mihomo').create();
    addTearDown(() => dir.delete(recursive: true));

    final valid = await _makeValidBackup(dir);
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);

    await expectLater(
      restoreBackup(
        valid,
        db: db,
        dataDir: dir,
        mihomoHome: home,
        targetEpoch: 'epoch-vfail',
        verifySystemState: () async => 'injected verification mismatch',
      ),
      throwsA(isA<BackupException>()),
    );

    final barrier = await RecoveryBarrier(dir).read();
    expect(barrier, isNotNull);
    expect(barrier!.reason, 'RESTORE_VERIFICATION_FAILED');
    expect(await File('${dir.path}/restore-journal.json').exists(), isTrue);
  });

  test('P1-04: sysproxy restore failure during restore/startup keeps Recovery Required', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p104-sysproxy-');
    addTearDown(() => dir.delete(recursive: true));

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final core = _StubCore()..failStaleSysProxy = true;
    final state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: prefs,
      dataDir: dir,
      tunSupportedOverride: false,
    );
    addTearDown(state.dispose);

    expect(state.runtimeFacts.outcome, SessionOutcome.recoveryRequired);
    expect(await RecoveryBarrier(dir).isActive(), isTrue);
    await state.connect();
    expect(core.startCalls, 0);

    // Clearing fails while sysproxy is still broken
    expect(await state.verifyAndClearRecoveryBarrier(), isFalse);
    expect(state.runtimeFacts.outcome, SessionOutcome.recoveryRequired);

    // Once sysproxy actually recovers cleanly, verification clears barrier!
    core.failStaleSysProxy = false;
    expect(await state.verifyAndClearRecoveryBarrier(), isTrue);
    expect(state.runtimeFacts.outcome, SessionOutcome.idle);
    expect(await RecoveryBarrier(dir).isActive(), isFalse);
  });

  test('P1-04: TUN stop failure during restore keeps Recovery Required barrier active', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p104-tun-');
    addTearDown(() => dir.delete(recursive: true));

    final valid = await _makeValidBackup(dir);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final core = _StubCore();
    final state = await AppState.openForTest(
      db: AppDb(NativeDatabase.memory()),
      core: core,
      prefs: prefs,
      dataDir: dir,
      tunService: const _FailingStopTunService(failStop: true),
      tunSupportedOverride: true,
    );
    addTearDown(state.dispose);

    // Simulate active TUN before restore
    state.tunStatus = const TunStatus(installed: true, running: true, version: 6);
    await state.restore(valid);

    expect(state.runtimeFacts.outcome, SessionOutcome.recoveryRequired);
    expect(state.activeRecoveryBarrier?.reason, 'TUN_RECOVERY_FAILED');
    expect(await RecoveryBarrier(dir).isActive(), isTrue);
  });
}
