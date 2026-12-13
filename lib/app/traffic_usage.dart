import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../core_bridge/mihomo_api.dart';
import '../data/db.dart';

enum TrafficUsagePeriod { day, week, month }

class TrafficUsageBucket {
  const TrafficUsageBucket({
    required this.at,
    required this.upload,
    required this.download,
  });

  final DateTime at;
  final int upload;
  final int download;
  int get total => upload + download;
}

class TrafficUsageReport {
  const TrafficUsageReport({
    required this.period,
    required this.start,
    required this.end,
    required this.buckets,
  });

  final TrafficUsagePeriod period;
  final DateTime start;
  final DateTime end;
  final List<TrafficUsageBucket> buckets;
  int get upload => buckets.fold(0, (sum, item) => sum + item.upload);
  int get download => buckets.fold(0, (sum, item) => sum + item.download);
  int get total => upload + download;
}

class TrafficUsageHistory {
  TrafficUsageHistory(this._db);
  TrafficUsageHistory.memory() : _db = null;

  static const retentionDays = 400;
  static const _stateId = 1;

  final AppDb? _db;
  final Map<String, List<int>> _hours = {};
  Future<void> _queue = Future.value();
  Future<void>? _loadFuture;
  int? _lastUpload;
  int? _lastDownload;
  String? _lastPrunedDay;

  int revision = 0;
  bool hasError = false;
  static DateTime oldestDay(DateTime now) =>
      DateTime(now.year, now.month, now.day - retentionDays + 1);
  int get todayTotal =>
      _hours[_dayKey(DateTime.now())]?.fold<int>(0, (a, b) => a + b) ?? 0;

  Future<void> load() => _loadFuture ??= _load();

  Future<void> _load() async {
    final db = _db;
    if (db == null) return;
    final rows = await db.select(db.trafficUsageHours).get();
    for (final row in rows) {
      if (row.hour < 0 ||
          row.hour >= 24 ||
          row.upload < 0 ||
          row.download < 0) {
        continue;
      }
      final hours = _hours.putIfAbsent(row.day, () => List<int>.filled(48, 0));
      hours[row.hour * 2] = row.upload;
      hours[row.hour * 2 + 1] = row.download;
    }
    final state = await (db.select(
      db.trafficUsageState,
    )..where((row) => row.id.equals(_stateId))).getSingleOrNull();
    _lastUpload = state?.upload;
    _lastDownload = state?.download;
  }

  Future<void> get drained => _queue;

  /// Android's service owns the counters, even with the UI process gone.
  /// Read inside the queue so two lifecycle callbacks cannot race snapshots.
  Future<void> syncJournal(
    File file, {
    DateTime? now,
    bool requiredSample = false,
  }) => _enqueue(() async {
    await load();
    if (!await file.exists()) {
      if (requiredSample) {
        throw const FormatException('Missing traffic journal');
      }
      return;
    }
    const limit = 600000;
    final handle = await file.open();
    final String text;
    try {
      final size = await handle.length();
      if (size <= 0 || size > limit) {
        throw const FormatException('Invalid journal length');
      }
      text = ascii.decode(await handle.read(size));
    } finally {
      await handle.close();
    }
    final lines = const LineSplitter().convert(text);
    if (lines.length < 2 ||
        lines.length > retentionDays * 24 + 1 ||
        !text.endsWith('\n')) {
      throw const FormatException('Incomplete traffic journal');
    }
    int count(String value) {
      final n = int.tryParse(value, radix: 10);
      if (n == null || n < 0) throw const FormatException('Invalid byte count');
      return n;
    }

    final header = lines.first.split(' ');
    if (header.length != 3 || header.first != 'v1') {
      throw const FormatException('Invalid journal header');
    }
    var up = count(header[1]);
    var down = count(header[2]);
    final savedUp = _lastUpload ?? 0;
    final savedDown = _lastDownload ?? 0;
    final date = now ?? DateTime.now();
    final cutoff = _dayKey(oldestDay(date));
    final today = _dayKey(date);
    final changes = <(String, int), (int, int)>{};
    for (final line in lines.skip(1)) {
      final fields = line.split(' ');
      if (fields.length != 4) {
        throw const FormatException('Invalid traffic slot');
      }
      final day = fields.first;
      final hour = count(fields[1]);
      final nextUp = count(fields[2]);
      final nextDown = count(fields[3]);
      if (!validDay(day) || hour > 23 || nextUp < up || nextDown < down) {
        throw const FormatException('Invalid traffic sequence');
      }
      // A previously committed sample may lie partway through a slot.
      final du = math.max<int>(0, nextUp - math.max<int>(savedUp, up));
      final dd = math.max<int>(0, nextDown - math.max<int>(savedDown, down));
      up = nextUp;
      down = nextDown;
      if (day.compareTo(cutoff) < 0 || (du == 0 && dd == 0)) continue;
      final key = (day, hour);
      final old = _hours[day];
      final (u, d) =
          changes[key] ?? (old?[2 * hour] ?? 0, old?[2 * hour + 1] ?? 0);
      changes[key] = (u + du, d + dd);
    }
    if (up < savedUp || down < savedDown) {
      throw const FormatException('Stale traffic journal');
    }
    if (_lastPrunedDay == today && up == _lastUpload && down == _lastDownload) {
      return;
    }
    await _commit(changes, up, down, date);
    // The service uses this only to compact completed hours. Losing the
    // receipt is harmless: SQLite's checkpoint is the authority on replay.
    try {
      final tmp = File('${file.path}.ack.tmp');
      await tmp.writeAsString('$up $down\n');
      await tmp.rename('${file.path}.ack');
    } on FileSystemException {
      stderr.writeln('Traffic journal compaction deferred');
    }
  });

  static bool validDay(String day) {
    if (day.length != 10) return false;
    final parsed = DateTime.tryParse(day);
    return parsed != null && _dayKey(parsed) == day;
  }

  /// Non-Android controllers expose cumulative counters through /connections.
  Future<void> record(NetStats counters, {DateTime? observedAt}) {
    final at = observedAt ?? DateTime.now();
    return _enqueue(() => _record(counters, at));
  }

  Future<void> _record(NetStats counters, DateTime at) async {
    await load();
    final upload = math.max(0, counters.upTotal);
    final download = math.max(0, counters.downTotal);
    final reset =
        _lastUpload != null &&
        (upload < _lastUpload! || download < _lastDownload!);
    final addUpload = _lastUpload == null || reset
        ? upload
        : upload - _lastUpload!;
    final addDownload = _lastDownload == null || reset
        ? download
        : download - _lastDownload!;
    final day = _dayKey(at);
    final hour = at.hour;
    final oldDay = _hours[day];
    final nextUpload = (oldDay?[hour * 2] ?? 0) + addUpload;
    final nextDownload = (oldDay?[hour * 2 + 1] ?? 0) + addDownload;
    if (_lastPrunedDay == day &&
        _lastUpload == upload &&
        _lastDownload == download) {
      return;
    }
    await _commit(
      {
        if (addUpload != 0 || addDownload != 0)
          (day, hour): (nextUpload, nextDownload),
      },
      upload,
      download,
      at,
    );
  }

  // Publish to memory only after the hours and checkpoint commit together.
  Future<void> _commit(
    Map<(String, int), (int, int)> changes,
    int upload,
    int download,
    DateTime at,
  ) async {
    final day = _dayKey(at);
    final cutoff = _dayKey(oldestDay(at));
    final shouldPrune = _lastPrunedDay != day;
    final db = _db;
    if (db != null) {
      await db.transaction(() async {
        await db.batch((batch) {
          for (final entry in changes.entries) {
            final (date, hour) = entry.key;
            final (up, down) = entry.value;
            batch.insert(
              db.trafficUsageHours,
              TrafficUsageHoursCompanion.insert(
                day: date,
                hour: hour,
                upload: Value(up),
                download: Value(down),
              ),
              mode: InsertMode.insertOrReplace,
            );
          }
        });
        await db
            .into(db.trafficUsageState)
            .insertOnConflictUpdate(
              TrafficUsageStateCompanion.insert(
                id: const Value(_stateId),
                upload: upload,
                download: download,
              ),
            );
        if (shouldPrune) {
          await (db.delete(
            db.trafficUsageHours,
          )..where((row) => row.day.isSmallerThanValue(cutoff))).go();
        }
      });
    }

    for (final entry in changes.entries) {
      final (date, hour) = entry.key;
      final (up, down) = entry.value;
      final hours = _hours.putIfAbsent(date, () => List<int>.filled(48, 0));
      hours[hour * 2] = up;
      hours[hour * 2 + 1] = down;
    }
    revision++;
    _lastUpload = upload;
    _lastDownload = download;
    if (shouldPrune) {
      _hours.removeWhere((key, _) => key.compareTo(cutoff) < 0);
      _lastPrunedDay = day;
    }
  }

  Future<void> resetCoreCounters() => _enqueue(() async {
    await load();
    final db = _db;
    if (db != null) {
      await (db.delete(
        db.trafficUsageState,
      )..where((row) => row.id.equals(_stateId))).go();
    }
    _lastUpload = null;
    _lastDownload = null;
  });

  Future<void> reload() => _enqueue(() async {
    _hours.clear();
    _lastUpload = null;
    _lastDownload = null;
    _lastPrunedDay = null;
    _loadFuture = null;
    await load();
    revision++;
  });

  Future<void> _enqueue(Future<void> Function() action) {
    final task = _queue.then((_) => action());
    _queue = task.then<void>(
      (_) {
        if (hasError) revision++;
        hasError = false;
      },
      onError: (Object _) {
        hasError = true;
        revision++;
      },
    );
    return task;
  }

  TrafficUsageReport report({
    required TrafficUsagePeriod period,
    int offset = 0,
    DateTime? now,
  }) {
    final date = now ?? DateTime.now();
    final today = DateTime(date.year, date.month, date.day);
    final DateTime start;
    final DateTime end;
    switch (period) {
      case TrafficUsagePeriod.day:
        start = DateTime(date.year, date.month, date.day - offset);
        end = start;
      case TrafficUsagePeriod.week:
        start = DateTime(
          date.year,
          date.month,
          date.day - today.weekday + 1 - offset * 7,
        );
        end = DateTime(start.year, start.month, start.day + 6);
      case TrafficUsagePeriod.month:
        start = DateTime(date.year, date.month - offset, 1);
        end = DateTime(start.year, start.month + 1, 0);
    }

    final buckets = <TrafficUsageBucket>[];
    if (period == TrafficUsagePeriod.day) {
      final hours = _hours[_dayKey(start)];
      for (var hour = 0; hour < 24; hour++) {
        buckets.add(
          TrafficUsageBucket(
            at: DateTime(start.year, start.month, start.day, hour),
            upload: hours?[hour * 2] ?? 0,
            download: hours?[hour * 2 + 1] ?? 0,
          ),
        );
      }
    } else {
      for (
        var day = start;
        !day.isAfter(end);
        day = DateTime(day.year, day.month, day.day + 1)
      ) {
        final hours = _hours[_dayKey(day)];
        var upload = 0;
        var download = 0;
        if (hours != null) {
          for (var hour = 0; hour < 24; hour++) {
            upload += hours[hour * 2];
            download += hours[hour * 2 + 1];
          }
        }
        buckets.add(
          TrafficUsageBucket(at: day, upload: upload, download: download),
        );
      }
    }
    return TrafficUsageReport(
      period: period,
      start: start,
      end: end,
      buckets: buckets,
    );
  }

  static String _dayKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
}
