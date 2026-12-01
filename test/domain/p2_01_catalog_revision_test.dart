import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/custom_repo.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/data/subscription_fetcher.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';
import 'package:mimox/domain/overrides.dart';

const _subYaml = '''
proxies:
  - {name: Alpha, type: socks5, server: 10.0.0.1, port: 1080}
  - {name: Beta, type: socks5, server: 10.0.0.2, port: 1080}
proxy-groups:
  - {name: PROXY, type: select, proxies: [Alpha, Beta, DIRECT]}
rules:
  - MATCH,PROXY
''';

class _NoopCore extends CoreController {
  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => false;
  @override
  Future<bool> start(StartRequest req) async => false;
  @override
  Future<void> stop() async {}
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
}

void main() {
  test('P2-01: every compile-affecting mutation bumps catalogRevision; UI/runtime mutations do not', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p201-');
    addTearDown(() => dir.delete(recursive: true));
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProfileRepo(db, dir);

    final libId = await repo.libraryId();
    final subId = await repo.createSubscription(url: 'https://sub.example/a', name: 'SubA');
    await repo.applySubscriptionContent(subId, const FetchResult(body: _subYaml));
    final nodes = await repo.nodesOf(subId);
    final alpha = nodes.first;
    final beta = nodes.last;

    Future<int> rev() async => (await repo.catalogMeta()).catalogRevision;

    // 1. Overrides
    var r = await rev();
    final ovId = await repo.saveOverride(
      name: 'Ov1',
      kind: OverrideKind.merge,
      content: 'log-level: debug\n',
      profileId: subId,
    );
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.setOverrideEnabled(ovId, false);
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.reorderOverrides([ovId]);
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.deleteOverride(ovId);
    expect(await rev(), greaterThan(r));

    // 2. User rules
    r = await rev();
    final ruleId = await repo.addUserRule(subId, 'DOMAIN,example.com,DIRECT');
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.updateUserRule(ruleId, raw: 'DOMAIN,example.org,DIRECT');
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.reorderUserRules([ruleId]);
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.deleteUserRule(ruleId);
    expect(await rev(), greaterThan(r));

    // 3. Node edits, remark, reorder, engine, clearPatch
    r = await rev();
    await repo.setRemark(alpha.id, 'AlphaRenamed');
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.reorderNodes([beta.id, alpha.id]);
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.setEngine(alpha.id, 'mihomo');
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.saveNodeSpec(alpha.id, {...repo.effectiveSpec(alpha), 'port': 2080});
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.clearPatch(alpha.id);
    expect(await rev(), greaterThan(r));

    // 4. Library picks, soloNode, group additions, ruleSource
    r = await rev();
    await repo.addLibraryPick(alpha.id);
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.setSolo(libId, alpha.id);
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.removeLibraryPick(alpha.id);
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.addToGroup(subId, 'PROXY', beta.id);
    expect(await rev(), greaterThan(r));

    final adds = await repo.additionsOf(subId);
    r = await rev();
    await repo.moveAddition(adds.first.$1.id, 'PROXY');
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.removeAddition(adds.first.$1.id);
    expect(await rev(), greaterThan(r));

    r = await rev();
    await repo.setRuleSource(libId, 'template:global');
    expect(await rev(), greaterThan(r));

    // Profile name affects script overrides -> bumps revision
    r = await rev();
    await repo.updateProfileSettings(subId, name: 'SubRenamed');
    expect(await rev(), greaterThan(r));

    // 5. Runtime / UI-only mutations MUST NOT bump catalogRevision!
    final stableRev = await rev();
    await repo.setFavorite(alpha.id, true);
    await repo.setHidden(alpha.id, true);
    await repo.setActive(subId);
    await repo.saveSelection(subId, 'PROXY', NodeRef(alpha.id));
    await repo.updateProfileSettings(
      subId,
      autoUpdate: false,
      intervalMin: 120,
      useProxy: true,
      userAgent: 'CustomUA/1.0',
    );
    expect(await rev(), stableRev, reason: 'UI/runtime/fetch metadata must NOT change catalogRevision');
  });

  test('P2-01: deterministic inputRevision detects every compile input and invalidates plan cache', () async {
    final dir = await Directory.systemTemp.createTemp('mimox-p201-cache-');
    addTearDown(() => dir.delete(recursive: true));
    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProfileRepo(db, dir);
    final applier = ConfigApplier(repo, _NoopCore(), dir);

    final subId = await repo.createSubscription(url: 'https://sub.example/c', name: 'SubC');
    await repo.applySubscriptionContent(subId, const FetchResult(body: _subYaml));
    final meta0 = await repo.catalogMeta();

    // Same inputs with different volatile mixedPort/lan credentials -> IDENTICAL inputRevision & planId!
    final p1 = await applier.compilePlan(
      subId,
      managed: const ManagedSettings(mixedPort: 7890, lanUser: 'u1', lanPassword: 'p1'),
      catalogEpoch: meta0.catalogEpoch,
      catalogRevision: meta0.catalogRevision,
    );
    final p2 = await applier.compilePlan(
      subId,
      managed: const ManagedSettings(mixedPort: 9999, lanUser: 'u2', lanPassword: 'p2'),
      catalogEpoch: meta0.catalogEpoch,
      catalogRevision: meta0.catalogRevision,
    );
    expect(p1.inputRevision, p2.inputRevision);
    expect(p1.planId, p2.planId);
    expect(identical(p1, p2), isTrue, reason: 'identical compile inputs should hit plan cache');

    // Changing compile-affecting ManagedSettings.advanced MUST change inputRevision & bypass cache!
    final pAdv = await applier.compilePlan(
      subId,
      managed: const ManagedSettings(mixedPort: 7890, advanced: {'find-process-mode': 'off'}),
      catalogEpoch: meta0.catalogEpoch,
      catalogRevision: meta0.catalogRevision,
    );
    expect(pAdv.inputRevision, isNot(p1.inputRevision));
    expect(pAdv.planId, isNot(p1.planId));

    // Adding a user rule MUST bump catalogRevision, change inputRevision, and NEVER return stale cached plan!
    await repo.addUserRule(subId, 'DOMAIN,fresh.example,DIRECT', position: 'prepend');
    final meta1 = await repo.catalogMeta();
    expect(meta1.catalogRevision, greaterThan(meta0.catalogRevision));

    final pAfterRule = await applier.compilePlan(
      subId,
      managed: const ManagedSettings(mixedPort: 7890),
      catalogEpoch: meta1.catalogEpoch,
      catalogRevision: meta1.catalogRevision,
    );
    expect(pAfterRule.inputRevision, isNot(p1.inputRevision));
    expect(pAfterRule.planId, isNot(p1.planId));
    expect((pAfterRule.canonicalConfig['rules'] as List).first, 'DOMAIN,fresh.example,DIRECT');
  });
}
