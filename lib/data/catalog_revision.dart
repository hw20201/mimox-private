import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'db.dart';

/// M2-CAT-01: the catalog revision as a digest of the business data.
///
/// It reads several tables, so the caller runs it inside the transaction
/// that holds the snapshot it compares against (the refresh's snapshot
/// read, the write transaction); it opens none itself.
///
/// Until a persisted revision counter exists (M5, conditional writes), the
/// content stands in for it: any business write that changes the catalog
/// changes the digest. Telemetry and display-only columns are left out, so
/// a speed test or a card's last-updated time never forces a revalidation.
/// The node id allocator is included: an insert elsewhere moves the ids a
/// refresh would give its new nodes.
///
/// Every table the node matching of a refresh reads is here: `nodes`, and
/// what marks a node as referenced (`selections`, `group_additions`,
/// `library_picks`, and `dialer-proxy` inside `nodes`).
const _tables = [
  'profiles',
  'nodes',
  'groups',
  'group_additions',
  'selections',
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
  final text = StringBuffer();
  void add(Object? v) => text.writeln(jsonEncode(v));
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
  return sha256.convert(utf8.encode(text.toString())).toString();
}

/// The id the next inserted node gets (AUTOINCREMENT: never reused).
Future<int> nextNodeId(AppDb db) async {
  final seq = await db
      .customSelect("SELECT seq FROM sqlite_sequence WHERE name = 'nodes'")
      .getSingleOrNull();
  // No row yet: nothing was ever inserted.
  return ((seq?.data['seq'] as int?) ?? 0) + 1;
}
