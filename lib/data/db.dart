import 'package:drift/drift.dart';

part 'db.g.dart';

/// SPEC §3.2. Column names follow the spec; JSON columns hold mihomo maps.

/// kind: 'subscription' | 'local_yaml' | 'library'
class Profiles extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get kind => text()();
  TextColumn get name => text()();
  TextColumn get url => text().nullable()();
  TextColumn get userAgent => text().nullable()();
  IntColumn get updateIntervalMin => integer().nullable()();
  BoolColumn get autoUpdate => boolean().withDefault(const Constant(true))();
  BoolColumn get useProxyUpdate => boolean().withDefault(const Constant(false))();
  IntColumn get lastUpdatedAt => integer().nullable()();
  TextColumn get lastError => text().nullable()();
  TextColumn get sourceFormat => text().nullable()();
  TextColumn get rawRelPath => text().nullable()();
  TextColumn get baseExtraJson => text().withDefault(const Constant('{}'))();
  IntColumn get infoUpload => integer().nullable()();
  IntColumn get infoDownload => integer().nullable()();
  IntColumn get infoTotal => integer().nullable()();
  IntColumn get infoExpire => integer().nullable()();
  TextColumn get webPageUrl => text().nullable()();

  /// Pure-node sources only: 'template:bypass_cn' | 'template:global' | 'borrow:ID'
  TextColumn get ruleSource => text().nullable()();
  TextColumn get primaryGroup => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get isActive => boolean().withDefault(const Constant(false))();

  /// Library only (docs/M3.3.md R6): run just this own node instead of the
  /// whole library. Not a foreign key: a deleted node simply stops matching.
  IntColumn get soloNode => integer().nullable()();

  /// M5 (DATA-01): monotonically incremented per subscription refresh attempt
  /// so an older in-flight refresh can never commit over a newer one.
  IntColumn get refreshSeq => integer().withDefault(const Constant(0))();
}

/// M5 (DATA-01 / DATA-07): singleton catalog metadata row (`id = 1`) holding
/// the durable restore epoch (`catalog_epoch`) and edit revision (`catalog_revision`).
@DataClassName('CatalogMetaRow')
class CatalogMeta extends Table {
  IntColumn get id => integer()();
  TextColumn get catalogEpoch => text().withDefault(const Constant('epoch-1'))();
  IntColumn get catalogRevision => integer().withDefault(const Constant(1))();

  @override
  Set<Column> get primaryKey => {id};
}

/// source: 'subscription' | 'user'; engine: 'auto' | 'auto:xray' | 'mihomo' | 'xray'
class Nodes extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get ownerProfile => integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get source => text()();
  TextColumn get type => text()();
  TextColumn get upstreamName => text()();
  TextColumn get upstreamId => text().nullable()();
  TextColumn get fpFull => text()();
  TextColumn get fpCore => text()();
  TextColumn get mihomoSpec => text().nullable()();
  TextColumn get xrayOutbound => text().nullable()();
  TextColumn get sourceRaw => text().nullable()();
  IntColumn get caps => integer().withDefault(const Constant(0))();
  TextColumn get engine => text().withDefault(const Constant('mihomo'))();
  TextColumn get userPatch => text().nullable()();
  TextColumn get remark => text().nullable()();
  BoolColumn get favorite => boolean().withDefault(const Constant(false))();
  BoolColumn get hidden => boolean().withDefault(const Constant(false))();
  BoolColumn get stale => boolean().withDefault(const Constant(false))();
  BoolColumn get needsReview => boolean().withDefault(const Constant(false))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  IntColumn get lastDelayMs => integer().nullable()();
  IntColumn get lastTestedAt => integer().nullable()();
}

/// source: 'subscription' | 'template' | 'user'
@DataClassName('GroupRow')
class Groups extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId => integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get source => text()();
  TextColumn get name => text()();
  TextColumn get specJson => text()();
  TextColumn get membersJson => text()();
  BoolColumn get hidden => boolean().withDefault(const Constant(false))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
}

/// SPEC §3.4: anchored by group name because subscription groups are replaced on update.
class GroupAdditions extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId => integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get groupName => text()();
  TextColumn get member => text()();
  TextColumn get position => text().withDefault(const Constant('tail'))();
  BoolColumn get orphaned => boolean().withDefault(const Constant(false))();
}

/// SPEC §3.6: the app's own record of each group's current choice.
class Selections extends Table {
  IntColumn get profileId => integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get groupName => text()();
  TextColumn get member => text()();
  BoolColumn get fixed => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {profileId, groupName};
}

/// position: 'prepend' | 'base' | 'append'
class Rules extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId => integer().nullable().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get source => text()();
  TextColumn get position => text()();
  IntColumn get sortOrder => integer()();
  TextColumn get raw => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
}

/// kind: 'rule' | 'proxy'
class Providers extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId => integer().nullable().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get kind => text()();
  TextColumn get name => text()();
  TextColumn get specJson => text()();
  TextColumn get source => text()();
  TextColumn get cacheRelPath => text().nullable()();
}

/// kind: 'visual' | 'yaml_merge' | 'script' (used from M3)
class Overrides extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get scope => text()();
  IntColumn get profileId => integer().nullable().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get kind => text()();
  TextColumn get content => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get priority => integer().withDefault(const Constant(0))();
}

/// SPEC §3.8.2 (used from M2)
class BorrowGroupMap extends Table {
  @ReferenceName('borrowerMaps')
  IntColumn get profileId => integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  @ReferenceName('lenderMaps')
  IntColumn get sourceProfileId => integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get groupName => text()();
  TextColumn get mode => text()();
  TextColumn get memberIdsJson => text().nullable()();
  BoolColumn get userSet => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {profileId, groupName};
}

/// docs/M3.2.md R7: subscription nodes the user picked into the node library.
/// A reference, not a copy: the node keeps following its subscription.
class LibraryPicks extends Table {
  IntColumn get nodeId => integer().references(Nodes, #id, onDelete: KeyAction.cascade)();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {nodeId};
}

/// SPEC §3.9: every apply attempt; one row per profile is 'last_good'.
class AppliedConfigs extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId => integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  IntColumn get createdAt => integer()();
  TextColumn get contentHash => text()();
  TextColumn get relPath => text()();
  TextColumn get status => text()();
  TextColumn get error => text().nullable()();
}

/// SPEC §6.5.5 / §6.5.7: per-program rules. In M5 they run in the TUN
/// (mimox-svc, PROCESS-* rules); M6 reuses them without TUN.
/// match_kind: 'exe_name' | 'exe_path' | 'name_glob' | 'path_glob';
/// action: 'follow_rules' | 'force_group' | 'direct' | 'reject'.
class ProxifierRules extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withDefault(const Constant(''))();
  TextColumn get matchKind => text()();
  TextColumn get pattern => text()();
  BoolColumn get children => boolean().withDefault(const Constant(false))();
  TextColumn get protocols => text().withDefault(const Constant('tcp,udp'))();
  TextColumn get action => text()();
  // The forced group belongs to one profile (same-named groups elsewhere
  // are not used without asking, SPEC §6.5.5).
  IntColumn get targetProfileId => integer().nullable().references(Profiles, #id, onDelete: KeyAction.setNull)();
  TextColumn get targetGroup => text().nullable()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
}

@DriftDatabase(tables: [
  Profiles, Nodes, Groups, GroupAdditions, Selections, Rules, Providers, Overrides, BorrowGroupMap, AppliedConfigs, LibraryPicks,
  ProxifierRules, CatalogMeta,
])
class AppDb extends _$AppDb {
  AppDb(super.e);

  @override
  int get schemaVersion => 7;

  /// Schema 4 (M3.4): the library runs exactly its picks. Data from before
  /// (an upgrade or an older backup) had every own node in it implicitly.
  Future<void> ownNodesIntoLibrary() async {
    await customStatement('UPDATE library_picks SET sort_order = sort_order + 1000000');
    await customStatement('INSERT OR IGNORE INTO library_picks (node_id, sort_order) '
        'SELECT n.id, n.sort_order FROM nodes n JOIN profiles p ON p.id = n.owner_profile '
        "WHERE p.kind = 'library' AND n.mihomo_spec IS NOT NULL");
  }

  /// Ensures the singleton `catalog_meta` row (`id = 1`) exists and returns it.
  Future<CatalogMetaRow> ensureCatalogMeta() async {
    final existing = await (select(catalogMeta)..where((m) => m.id.equals(1))).getSingleOrNull();
    if (existing != null) return existing;
    await into(catalogMeta).insert(
      const CatalogMetaCompanion(
        id: Value(1),
        catalogEpoch: Value('epoch-1'),
        catalogRevision: Value(1),
      ),
      mode: InsertMode.insertOrIgnore,
    );
    return (select(catalogMeta)..where((m) => m.id.equals(1))).getSingle();
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await into(catalogMeta).insert(
            const CatalogMetaCompanion(
              id: Value(1),
              catalogEpoch: Value('epoch-1'),
              catalogRevision: Value(1),
            ),
            mode: InsertMode.insertOrIgnore,
          );
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) await m.createTable(libraryPicks);
          if (from < 3) await m.addColumn(profiles, profiles.soloNode);
          // M3.4: the library is exactly its picks; own nodes that were
          // implicitly in it become picks, ahead of the subscription picks.
          if (from < 4) await ownNodesIntoLibrary();
          // F-PRX-12: nodes nobody pinned to mihomo get the auto engine.
          if (from < 5) await customStatement("UPDATE nodes SET engine = 'auto' WHERE engine = 'mihomo'");
          if (from < 6) await m.createTable(proxifierRules);
          if (from < 7) {
            await m.createTable(catalogMeta);
            await m.addColumn(profiles, profiles.refreshSeq);
            await into(catalogMeta).insert(
              const CatalogMetaCompanion(
                id: Value(1),
                catalogEpoch: Value('epoch-1'),
                catalogRevision: Value(1),
              ),
              mode: InsertMode.insertOrIgnore,
            );
          }
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );
}
