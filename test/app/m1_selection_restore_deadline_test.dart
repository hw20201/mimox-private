// M1/M2 final audit, item 3: the selection restore after a rollback has one
// deadline for all its requests. A controller that answers /version but
// never /proxies cannot hold the restore (and with it the app's guard):
// past the deadline the requests are closed, the result says the
// selections are unverified, and a later disconnect goes ahead.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/runtime_facts.dart';

import 'support/m1_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    '/version answers, /proxies hangs: the restore ends unverified at its deadline and disconnect goes ahead',
    () async {
      final f = await openM1();
      final s = f.state;
      s.applier.selectionRestoreDeadline = const Duration(milliseconds: 500);
      await s.setActive(f.ids['A']!);
      await s.connect();
      final a = s.applier.serving!;

      // B fails to load; A comes back, and from then on /proxies hangs.
      f.core.reloadErrors['B'] = 'B broke';
      f.mihomo.afterLoad = (m) => m.hangGroups = true;
      await s.setActive(f.ids['B']!);

      expect(f.core.targets, ['start:A', 'reload:B', 'reload:A']);
      final r = s.lastRecovery!;
      expect(r.restored, isTrue, reason: 'A is back and healthy on /version and its port');
      expect(identical(s.applier.serving, a), isTrue);
      expect(r.complete, isFalse, reason: 'its selections are not verified');
      expect(r.selectionIssues.join(), contains('秒内没有完成'));
      expect(s.runtimeFacts.outcome, SessionOutcome.degraded);

      await s.disconnect();
      expect(f.core.isRunning, isFalse);
      expect(s.runtimeFacts.core, ResourceState.off);
      expect(s.runtimeFacts.serving, isNull);
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );
}
