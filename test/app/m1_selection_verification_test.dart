// Second M1 audit, P2-01: every captured selection is verified after a
// rollback. A group that vanished, changed type, lost the member, or a pin
// that did not come back is an issue (never skipped), so the recovery is
// not complete. Stored history that does not fit the config is not.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/domain/member_ref.dart';

import 'support/m1_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// A serving with Proxy = A-2, Media = Auto, Final = REJECT and the
  /// url-test group Auto pinned to A-2.
  Future<(M1Fixture, String)> serveA() async {
    final f = await openM1(profiles: {'A': richProfile, 'B': richProfile});
    final s = f.state;
    await s.setActive(f.ids['A']!);
    await s.connect();
    final a2 = s.gen!.nameByNodeId.values.firstWhere((n) => n.contains('A-2'));
    await s.select('Proxy', a2);
    await s.select('Media', 'Auto');
    await s.select('Final', 'REJECT');
    await s.select('Auto', a2);
    f.core.reloadErrors['B'] = 'B is broken';
    return (f, a2);
  }

  /// Switches to B (which fails) with [change] applied to what the
  /// restored core reports; returns the recovery.
  Future<RecoveryResult> rollBackWith(M1Fixture f, void Function(FakeMihomo m) change) async {
    f.mihomo.afterLoad = change;
    await f.state.setActive(f.ids['B']!);
    final r = f.state.lastRecovery!;
    expect(r.restored, isTrue);
    expect(f.state.active?.id, f.ids['A']);
    return r;
  }

  void expectIncomplete(M1Fixture f, RecoveryResult r) {
    expect(r.complete, isFalse);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.degraded);
  }

  test('a captured group that is gone after the restore is an issue', () async {
    final (f, _) = await serveA();
    final r = await rollBackWith(f, (m) => m.removeGroup('Media'));
    expect(r.selectionIssues, contains('Media：策略组不存在'));
    expectIncomplete(f, r);
  });

  test('a captured select group that changed type is an issue', () async {
    final (f, _) = await serveA();
    final r = await rollBackWith(f, (m) => m.retype('Proxy', 'URLTest'));
    expect(r.selectionIssues, contains('Proxy：策略组类型已变为 URLTest'));
    expectIncomplete(f, r);
  });

  test('a captured member that is gone is an issue', () async {
    final (f, a2) = await serveA();
    final r = await rollBackWith(f, (m) => m.removeMember('Proxy', a2));
    expect(r.selectionIssues, contains('Proxy：成员 $a2 不存在'));
    expectIncomplete(f, r);
  });

  test('a pin that cannot be put back is an issue', () async {
    final (f, a2) = await serveA();
    f.mihomo.rejectSelect.add('Auto');
    final r = await rollBackWith(f, (_) {});
    expect(r.selectionIssues,
        contains(allOf(startsWith('Auto：固定节点没有恢复'), contains(a2), contains('not a member'))));
    expect(f.mihomo.state['Auto']!.$2, isNull, reason: 'the pin really is not there');
    expectIncomplete(f, r);
  });

  test('stored history that does not fit the restored config is not an issue', () async {
    final (f, _) = await serveA();
    // An old choice for a group the profile no longer has.
    await f.state.repo.saveSelection(f.ids['A']!, 'Removed long ago', const BuiltinRef('DIRECT'));

    final r = await rollBackWith(f, (_) {});

    expect(r.selectionIssues, isEmpty);
    expect(r.complete, isTrue);
    expect(f.state.runtimeFacts.outcome, SessionOutcome.active);
  });
}
