import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'db.dart';

/// M2-CAT-01: the catalog revision as a digest of the business data, read
/// in one query sequence (call it inside a transaction for one snapshot).
///
/// Until a persisted revision counter exists (M5, conditional writes), the
/// content stands in for it: any business write that changes the catalog
/// changes the digest. Telemetry and display-only columns are left out, so
/// a speed test or a card's last-updated time never forces a revalidation.
/// The node id allocator is included: an insert elsewhere moves the ids a
/// refresh would give its new nodes.
const _tables = [
  'profiles',
  'nodes',
  'groups',
  'group_additions',
  'rules',
  'providers',
  'overrides',
  'borrow_group_map',
  'library_picks',
  'proxifier_rules',
];

/// Columns that are telemetry or display preferences, per table.
const catalogVolatileColumns = {
  'profiles': {
    'last_updated_at',
    'last_error',
    'info_upload',
    'info_download',
    'info_total',
    'info_expire',
    'web_page_url',
    'is_active',
    'sort_order',
  },
  'nodes': {'last_delay_ms', 'last_tested_at'},
};

Future<String> catalogRevision(AppDb db) async {
  final out = _Sink<Digest>();
  final sink = sha256.startChunkedConversion(out);
  void add(Object? v) => sink.add(utf8.encode('${jsonEncode(v)}\n'));
  for (final t in _tables) {
    final skip = catalogVolatileColumns[t] ?? const <String>{};
    add(t);
    for (final row
        in await db.customSelect('SELECT * FROM "$t" ORDER BY rowid').get()) {
      final keys = row.data.keys.where((k) => !skip.contains(k)).toList()
        ..sort();
      add([for (final k in keys) row.data[k]]);
    }
  }
  final seq = await db
      .customSelect("SELECT seq FROM sqlite_sequence WHERE name = 'nodes'")
      .getSingleOrNull();
  add(['nodes-seq', seq?.data['seq']]);
  sink.close();
  return out.events.single.toString();
}

/// The id the next inserted node gets (AUTOINCREMENT: never reused).
Future<int> nextNodeId(AppDb db) async {
  final seq = await db
      .customSelect("SELECT seq FROM sqlite_sequence WHERE name = 'nodes'")
      .getSingleOrNull();
  final max = await db
      .customSelect('SELECT MAX(id) AS m FROM nodes')
      .getSingle();
  final a = (seq?.data['seq'] as int?) ?? 0;
  final b = (max.data['m'] as int?) ?? 0;
  return (a > b ? a : b) + 1;
}

class _Sink<T> implements Sink<T> {
  final events = <T>[];
  @override
  void add(T event) => events.add(event);
  @override
  void close() {}
}
