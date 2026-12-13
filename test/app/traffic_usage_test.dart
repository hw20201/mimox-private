import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/traffic_usage.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';

void main() {
  group('service journal', () {
    late Directory temp;
    late File file;
    late File database;
    late AppDb db;
    late TrafficUsageHistory history;
    final now = DateTime(2027, 1, 1, 12);
    const snapshot = 'v1 0 0\n2026-12-31 23 100 300\n2027-01-01 0 270 1110\n';

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('mimox-usage-');
      file = File('${temp.path}/usage-v1');
      database = File('${temp.path}/test.sqlite');
      db = AppDb(NativeDatabase(database));
      history = TrafficUsageHistory(db);
    });
    tearDown(() async {
      await db.close();
      await temp.delete(recursive: true);
    });

    Future<void> sync() => history.syncJournal(file, now: now);
    TrafficUsageReport report(TrafficUsagePeriod period, [int offset = 0]) =>
        history.report(period: period, offset: offset, now: now);

    test(
      'replays the service fixture across midnight and a cold UI restart',
      () async {
        await file.writeAsString('v1 0 0\n2026-12-31 23 80 120\n');
        await sync();
        await file.writeAsString(snapshot);
        await Future.wait([sync(), sync()]);
        expect(report(TrafficUsagePeriod.day, 1).total, 400);
        final today = report(TrafficUsagePeriod.day);
        expect((today.upload, today.download, today.total), (170, 810, 980));
        expect(today.buckets.first.total, 980);
        expect(report(TrafficUsagePeriod.week).total, 1380);
        expect(report(TrafficUsagePeriod.month, 1).total, 400);
        expect(report(TrafficUsagePeriod.month).total, 980);
        await db.close();
        db = AppDb(NativeDatabase(database));
        history = TrafficUsageHistory(db);
        await sync();
        expect(report(TrafficUsagePeriod.week).total, 1380);
        await file.writeAsString('v1 100 300\n2027-01-01 0 300 1200\n');
        await sync();
        expect(report(TrafficUsagePeriod.week).total, 1500);
        expect(await File('${file.path}.ack').readAsString(), '300 1200\n');
      },
    );

    test(
      'checkpoint failure rolls back hours and leaves the same file retryable',
      () async {
        await file.writeAsString(snapshot);
        await db.customStatement(
          'CREATE TRIGGER fail_checkpoint BEFORE INSERT ON traffic_usage_state BEGIN SELECT RAISE(ABORT, \'checkpoint failed\'); END',
        );
        await expectLater(sync(), throwsA(anything));
        expect(await db.select(db.trafficUsageHours).get(), isEmpty);
        expect(report(TrafficUsagePeriod.week).total, 0);
        expect(await File('${file.path}.ack').exists(), isFalse);
        expect(history.hasError, isTrue);
        await db.customStatement('DROP TRIGGER fail_checkpoint');
        await sync();
        await sync();
        expect(history.hasError, isFalse);
        expect(report(TrafficUsagePeriod.week).total, 1380);
      },
    );

    test(
      'invalid or stale snapshots never change totals or receipts',
      () async {
        await file.writeAsString(snapshot);
        await sync();
        for (final invalid in [
          'v1 0 0\n2027-01-01 0 1 1\n',
          'v1 0 0\n2027-02-30 0 300 1200\n',
          'v1 0 0\n2027-01-01 0 300 1200',
          'v1 0 0\n2027-01-01 24 300 1200\n',
          'v1 0 0\n2027-01-01 0 300 1200\n2027-01-01 1 299 1400\n',
        ]) {
          await file.writeAsString(invalid);
          await expectLater(sync(), throwsFormatException);
          expect(report(TrafficUsagePeriod.week).total, 1380);
          expect(await File('${file.path}.ack').readAsString(), '270 1110\n');
        }
      },
    );

    test(
      'schema 6 migration keeps profiles and accepts the older backup',
      () async {
        await db
            .into(db.profiles)
            .insert(
              ProfilesCompanion.insert(kind: 'library', name: 'Before upgrade'),
            );
        final old = await dumpDb(db)
          ..remove('traffic_usage_hours');
        await db.customStatement('DROP TABLE traffic_usage_hours');
        await db.customStatement('DROP TABLE traffic_usage_state');
        await db.customStatement('PRAGMA user_version = 6');
        await db.close();
        db = AppDb(NativeDatabase(database));
        expect(
          (await db.select(db.profiles).getSingle()).name,
          'Before upgrade',
        );
        expect(await db.select(db.trafficUsageHours).get(), isEmpty);
        history = TrafficUsageHistory(db);
        await file.writeAsString(snapshot);
        await sync();
        final current = await dumpDb(db);
        Future<void> restore(BackupContents contents) async {
          await restoreBackup(
            contents,
            db: db,
            dataDir: temp,
            mihomoHome: Directory('${temp.path}/home'),
          );
          await history.reload();
          await sync();
        }

        await restore(BackupContents({'schema': 6}, old, {}, {}));
        expect(
          (await db.select(db.profiles).getSingle()).name,
          'Before upgrade',
        );
        expect(report(TrafficUsagePeriod.week).total, 1380);
        await file.writeAsString('v1 100 300\n2027-01-01 0 300 1200\n');
        await sync();
        expect(report(TrafficUsagePeriod.week).total, 1500);
        await restore(BackupContents({'schema': 7}, current, {}, {}));
        expect(report(TrafficUsagePeriod.week).total, 1380);
      },
    );
  });
  test('aggregates counter deltas by hour, day, week, and month', () async {
    final history = TrafficUsageHistory.memory();
    await history.record(
      const NetStats(100, 300, 0),
      observedAt: DateTime(2026, 12, 7, 23, 59),
    );
    await history.record(
      const NetStats(140, 400, 0),
      observedAt: DateTime(2026, 12, 8, 0, 1),
    );
    await history.record(
      const NetStats(200, 500, 0),
      observedAt: DateTime(2026, 12, 9, 12),
    );

    final day = history.report(
      period: TrafficUsagePeriod.day,
      offset: 2,
      now: DateTime(2026, 12, 9, 20),
    );
    expect(day.buckets, hasLength(24));
    expect(day.upload, 100);
    expect(day.download, 300);
    expect(day.buckets[23].total, 400);

    final week = history.report(
      period: TrafficUsagePeriod.week,
      now: DateTime(2026, 12, 9),
    );
    expect(week.start, DateTime(2026, 12, 7));
    expect(week.buckets, hasLength(7));
    expect(week.upload, 200);
    expect(week.download, 500);
    expect(week.total, 700);

    final month = history.report(
      period: TrafficUsagePeriod.month,
      now: DateTime(2026, 12, 9),
    );
    expect(month.buckets, hasLength(31));
    expect(month.total, 700);
    expect(
      history
          .report(
            period: TrafficUsagePeriod.week,
            offset: 1,
            now: DateTime(2026, 12, 9),
          )
          .total,
      0,
    );
  });

  test(
    're-baselines a counter reset without recording a negative delta',
    () async {
      final history = TrafficUsageHistory.memory();
      await history.record(
        const NetStats(500, 300, 0),
        observedAt: DateTime(2026, 12, 7, 10),
      );
      await history.record(
        const NetStats(700, 450, 0),
        observedAt: DateTime(2026, 12, 7, 10, 1),
      );
      await history.resetCoreCounters();
      await history.record(
        const NetStats(20, 30, 0),
        observedAt: DateTime(2026, 12, 8, 10),
      );
      expect(
        history
            .report(period: TrafficUsagePeriod.day, now: DateTime(2026, 12, 8))
            .total,
        50,
      );
      expect(
        history
            .report(
              period: TrafficUsagePeriod.day,
              offset: 1,
              now: DateTime(2026, 12, 8),
            )
            .total,
        1150,
      );
    },
  );

  test(
    'persists hourly records and exports them, but not device counter state',
    () async {
      final db = AppDb(NativeDatabase.memory());
      try {
        final history = TrafficUsageHistory(db);
        await history.load();
        await history.record(
          const NetStats(1024, 4096, 0),
          observedAt: DateTime(2026, 12, 13, 14),
        );

        final reopened = TrafficUsageHistory(db);
        await reopened.load();
        final report = reopened.report(
          period: TrafficUsagePeriod.day,
          now: DateTime(2026, 12, 13),
        );
        expect(report.upload, 1024);
        expect(report.download, 4096);

        final tables = await dumpDb(db);
        expect(tables, contains('traffic_usage_hours'));
        expect(tables['traffic_usage_hours'], hasLength(1));
        expect(tables, isNot(contains('traffic_usage_state')));
      } finally {
        await db.close();
      }
    },
  );
}
