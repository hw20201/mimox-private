import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart' show DeployPhase;
import 'package:mimox/data/db.dart';

import 'support/m1_fakes.dart';

void main() {
  group('M2 /proxies history cross-deployment attribution', () {
    test('in-flight refreshGroups spanning deployment row 1 -> row 2 must not stamp row 1 history onto row 2', () async {
      final f = await openM1();
      final s = f.state;

      await s.setActive(f.ids['A']!);
      await s.connect();
      final row1 = s.applier.serving!.rowId;
      final t1 = DateTime.now().toUtc().add(const Duration(seconds: 1));

      // Controller has a /proxies history sample measured on deployment row 1.
      f.mihomo.proxyHistory['A-node'] = [
        {'time': t1.toIso8601String(), 'delay': 80},
      ];

      // Start refreshGroups() while row 1 is serving, and hold GET /proxies
      // before it responds.
      final inFlight = Completer<void>();
      final release = Completer<void>();
      var intercepted = false;
      f.mihomo.onBeforeProxies = () async {
        if (intercepted) return;
        intercepted = true;
        inFlight.complete();
        await release.future;
      };

      final staleRefresh = s.refreshGroups();
      await inFlight.future;

      // While staleRefresh is in flight on row 1's api instance, a new
      // deployment (row 2) commits in applier before _attach replaces api.
      final out = await s.applier.apply(f.ids['A']!, managed: s.settings.managed);
      expect(out.ok, isTrue);
      expect(s.applier.serving!.rowId, isNot(row1));

      release.complete();
      await staleRefresh;

      expect(
        s.delays['A-node'],
        isNull,
        reason: 'in-flight refreshGroups started on row 1 must not stamp row 1 history (80ms) onto row 2',
      );
    });

    test('refreshGroups after failed switch + failed rollback (serving == null) must not resurrect stale /proxies history', () async {
      final f = await openM1();
      final s = f.state;

      await s.setActive(f.ids['A']!);
      await s.connect();
      f.mihomo.proxyHistory['A-node'] = [
        {'time': DateTime.now().toUtc().add(const Duration(seconds: 1)).toIso8601String(), 'delay': 64},
      ];
      await s.refreshGroups();
      expect(s.delays['A-node'], 64);

      // Switch to B fails AND rollback to A also fails -> serving becomes null.
      f.core.reloadErrors['B'] = 'B failed';
      f.core.reloadErrors['A'] = 'A rollback failed';
      await s.setActive(f.ids['B']!);
      expect(s.applier.serving, isNull);
      expect(s.applier.attemptSeq, greaterThan(0));

      await s.reloadNodeIndex();
      expect(s.delays['A-node'], isNull, reason: 'unproven deployment discards stale delays');

      // A subsequent refreshGroups (e.g. foreground resume) must NOT bring
      // back the unproven /proxies history sample.
      await s.refreshGroups();
      expect(
        s.delays['A-node'],
        isNull,
        reason: 'when serving == null after an attempt, /proxies history is unproven and must not populate delays',
      );
    });

    test('pre-deployment or timestamp-less /proxies history is rejected on tracked deployment; post-load history is accepted', () async {
      final f = await openM1();
      final s = f.state;

      final beforeStart = DateTime.now().toUtc().subtract(const Duration(seconds: 5));
      await s.setActive(f.ids['A']!);
      await s.connect();

      // 1) History timestamp predating deployment load -> rejected.
      f.mihomo.proxyHistory['A-node'] = [
        {'time': beforeStart.toIso8601String(), 'delay': 91},
      ];
      await s.refreshGroups();
      expect(
        s.delays['A-node'],
        isNull,
        reason: '/proxies history stamped before deployment load belongs to an earlier run and must be rejected',
      );

      // 2) History without a timestamp -> unproven provenance -> rejected.
      f.mihomo.proxyHistory['A-node'] = [
        {'delay': 92},
      ];
      await s.refreshGroups();
      expect(
        s.delays['A-node'],
        isNull,
        reason: '/proxies history without a timestamp cannot be proven to belong to the active deployment',
      );

      // 3) History stamped after deployment load -> accepted.
      final afterStart = DateTime.now().toUtc().add(const Duration(seconds: 1));
      f.mihomo.proxyHistory['A-node'] = [
        {'time': afterStart.toIso8601String(), 'delay': 45},
      ];
      await s.refreshGroups();
      expect(s.delays['A-node'], 45);
    });

    test('refreshGroups rejects /proxies history for a node edited or deleted in DB before re-apply', () async {
      final f = await openM1();
      final s = f.state;

      await s.setActive(f.ids['A']!);
      await s.connect();
      final nodeId = s.applier.serving!.nodeIdOf('A-node')!;
      final freshTime = DateTime.now().toUtc().add(const Duration(seconds: 1));
      f.mihomo.proxyHistory['A-node'] = [
        {'time': freshTime.toIso8601String(), 'delay': 55},
      ];

      // Edit A-node in DB without calling reloadNodeIndex or re-applying:
      // nodeByName still caches the old Node, but live DB has changed.
      final editedSpec = jsonEncode({
        'name': 'A-node',
        'type': 'socks5',
        'server': '198.51.100.99',
        'port': 1080,
      });
      await (s.db.update(s.db.nodes)..where((n) => n.id.equals(nodeId))).write(
        NodesCompanion(mihomoSpec: Value(editedSpec)),
      );
      await s.refreshGroups();
      expect(
        s.delays['A-node'],
        isNull,
        reason: 'refreshGroups must check live DB node identity, not stale nodeByName cache',
      );

      // Delete A-node from DB and refresh node index (nodeByName['A-node'] == null):
      // refreshGroups must still reject /proxies history for the deleted node.
      await (s.db.delete(s.db.nodes)..where((n) => n.id.equals(nodeId))).go();
      await s.reloadNodeIndex();
      expect(s.nodeByName['A-node'], isNull);
      await s.refreshGroups();
      expect(
        s.delays['A-node'],
        isNull,
        reason: 'refreshGroups must not accept /proxies history when the deployed node no longer exists in DB',
      );
    });

    test('rollback to A rejects pre-restore /proxies history while preserving A in-memory sample and accepting post-restore history', () async {
      final f = await openM1();
      final s = f.state;

      await s.setActive(f.ids['A']!);
      await s.connect();
      f.mihomo.delayMs['A-node'] = 70;
      await s.testOne('A-node');
      expect(s.delays['A-node'], 70);

      final preRestoreTime = DateTime.now().toUtc().subtract(const Duration(seconds: 2));
      // B fails during reload; A is restored via core.reload(A.yaml).
      f.core.reloadErrors['B'] = 'B failed';
      await s.setActive(f.ids['B']!);
      expect(s.applier.serving, isNotNull);

      // In-memory sample from A (same rowId, same backend) survives rollback.
      await s.reloadNodeIndex();
      expect(s.delays['A-node'], 70);

      // A stale /proxies history entry from before the restore reload (e.g.
      // leaked 999ms) must NOT overwrite A's valid sample.
      f.mihomo.proxyHistory['A-node'] = [
        {'time': preRestoreTime.toIso8601String(), 'delay': 999},
      ];
      await s.refreshGroups();
      expect(s.delays['A-node'], 70, reason: 'pre-restore /proxies history must not overwrite live sample');

      // A fresh post-restore /proxies history entry IS accepted.
      final postRestoreTime = DateTime.now().toUtc().add(const Duration(seconds: 1));
      f.mihomo.proxyHistory['A-node'] = [
        {'time': postRestoreTime.toIso8601String(), 'delay': 38},
      ];
      await s.refreshGroups();
      expect(s.delays['A-node'], 38);
    });

    test('B loaded -> refreshGroups -> B fails and rolls back to A: pauses /proxies history while candidate unsettled and keeps A 70ms throughout', () async {
      final f = await openM1();
      final s = f.state;

      await s.setActive(f.ids['A']!);
      await s.connect();
      final rowA = s.applier.serving!.rowId;

      f.mihomo.delayMs['A-node'] = 70;
      await s.testOne('A-node');
      expect(s.delays['A-node'], 70);

      // Pause B right after core.reload(B) succeeds (DeployPhase.loaded) and
      // before health check fails and rolls back to A.
      final bLoaded = Completer<void>();
      final releaseB = Completer<void>();
      f.core.unhealthy.add('B');
      f.core.beforeEndpoint = (tag) async {
        if (tag == 'B' && !bLoaded.isCompleted) {
          bLoaded.complete();
          await releaseB.future;
        }
      };

      final switching = s.setActive(f.ids['B']!);
      await bLoaded.future;

      // Candidate B is loaded in core, not yet confirmed; serving is still A.
      expect(s.applier.lastAttempt?.phase, DeployPhase.loaded);
      expect(s.applier.serving?.rowId, rowA);
      expect(s.delays['A-node'], 70);

      // Even if GET /proxies now returns a fresh-looking history sample (999ms)
      // while candidate B is loaded, refreshGroups must pause adopting it and
      // keep A's trusted 70ms.
      f.mihomo.proxyHistory['A-node'] = [
        {'time': DateTime.now().toUtc().add(const Duration(seconds: 1)).toIso8601String(), 'delay': 999},
      ];
      await s.refreshGroups();
      expect(
        s.delays['A-node'],
        70,
        reason: 'while candidate B is loaded but unconfirmed, /proxies history must be paused and A 70ms preserved',
      );

      // Let B fail health check and roll back to A.
      releaseB.complete();
      await switching;

      expect(s.applier.lastAttempt?.phase, DeployPhase.rolledBack);
      expect(s.applier.serving?.rowId, rowA);
      expect(s.delays['A-node'], 70, reason: 'A 70ms remains intact after rollback');

      await s.reloadNodeIndex();
      expect(s.delays['A-node'], 70, reason: 'A 70ms survives post-rollback node index prune');
    });
  });
}
