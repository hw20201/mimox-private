// M4-AND-01: the `:core` service's session facts as the UI projects them.
// The pushes are the maps MainActivity.kt forwards; no device is involved.
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/android_session.dart';

Map<String, Object?> _push(String? instance, int? generation, {String? auth = 'granted', int? coreRun}) => {
  'state': 'RUNNING',
  'link': 'bound',
  'instance': instance,
  'generation': generation,
  'auth': auth,
  'coreRun': coreRun,
};

AndroidSessionFacts _f(String? instance, int? generation, {String? auth = 'granted', int? coreRun}) =>
    AndroidSessionFacts.fromPush(_push(instance, generation, auth: auth, coreRun: coreRun));

void main() {
  group('a push as facts', () {
    test('a full push', () {
      final f = _f('a', 4, coreRun: 4);
      expect(f.instance, 'a');
      expect(f.generation, 4);
      expect(f.authorization, VpnAuthorization.granted);
      expect(f.coreRunsNow, isTrue);
    });

    test('the core of an earlier generation, or none', () {
      expect(_f('a', 5, coreRun: 4).coreRunsNow, isFalse);
      expect(_f('a', 5, coreRun: -1).coreRunsNow, isFalse);
    });

    test('a push of an older service (no session keys): everything unknown, no defaults', () {
      final f = AndroidSessionFacts.fromPush({'state': 'RUNNING', 'error': null, 'secret': 's'});
      expect(f.instance, isNull);
      expect(f.generation, isNull);
      expect(f.authorization, VpnAuthorization.unknown);
      expect(f.coreRun, isNull);
      expect(f.coreRunsNow, isNull);
    });

    test('authorization values', () {
      expect(_f('a', 1, auth: 'not_granted').authorization, VpnAuthorization.notGranted);
      expect(_f('a', 1, auth: 'revoked').authorization, VpnAuthorization.revoked);
      expect(_f('a', 1, auth: null).authorization, VpnAuthorization.unknown);
      expect(_f('a', 1, auth: 'something new').authorization, VpnAuthorization.unknown);
    });

    test('malformed values are unknown', () {
      final f = AndroidSessionFacts.fromPush({'instance': '', 'generation': -3, 'coreRun': 'x'});
      expect(f.instance, isNull);
      expect(f.generation, isNull);
      expect(f.coreRun, isNull);
    });
  });

  group('the view', () {
    test('newer generations of the same service replace older ones; an older one is dropped', () {
      final v = AndroidSessionView();
      expect(v.accept(_f('a', 2, coreRun: 2)), isTrue);
      expect(v.accept(_f('a', 3, coreRun: -1)), isTrue);
      expect(v.accept(_f('a', 2, coreRun: 2)), isFalse);
      expect(v.facts.generation, 3);
      expect(v.facts.coreRunsNow, isFalse);
    });

    test('the same generation again (a state change within it) is taken', () {
      final v = AndroidSessionView();
      v.accept(_f('a', 3, coreRun: 3));
      expect(v.accept(_f('a', 3, auth: 'revoked', coreRun: 3)), isTrue);
      expect(v.facts.authorization, VpnAuthorization.revoked);
    });

    test('a new service object replaces the old one, whose late pushes are dropped', () {
      final v = AndroidSessionView();
      v.accept(_f('a', 9, coreRun: 9));
      expect(v.accept(_f('b', 1)), isTrue, reason: 'a new object starts its generations again');
      expect(v.accept(_f('a', 10, coreRun: 10)), isFalse);
      expect(v.facts.instance, 'b');
    });

    test('the service process exited: unknown, and the gone object\'s late pushes are dropped', () {
      final v = AndroidSessionView();
      v.accept(_f('a', 4, coreRun: 4));
      // MainActivity.onServiceDisconnected.
      expect(
        v.accept(
          AndroidSessionFacts.fromPush({'state': 'IDLE', 'error': 'core process exited', 'link': 'disconnected'}),
        ),
        isTrue,
      );
      expect(v.facts.link, AndroidLink.disconnected);
      expect(v.facts.instance, isNull);
      expect(v.facts.authorization, VpnAuthorization.unknown);
      expect(v.accept(_f('a', 5, coreRun: 5)), isFalse);
      expect(v.accept(_f('c', 1)), isTrue);
    });

    test('a bound frame without the facts is not a disconnection: unknown, and the object is not forgotten', () {
      final v = AndroidSessionView();
      v.accept(_f('a', 4, coreRun: 4));
      expect(v.accept(AndroidSessionFacts.fromPush({'state': 'RUNNING', 'link': 'bound'})), isTrue);
      expect(v.facts.link, AndroidLink.bound);
      expect(v.facts.instance, isNull);
      expect(v.facts.coreRunsNow, isNull);
      expect(v.accept(_f('a', 3)), isFalse, reason: 'an older generation of the same object');
      expect(v.accept(_f('a', 4, coreRun: 4)), isTrue, reason: 'the same object goes on');
      expect(v.facts.instance, 'a');
    });

    test('the frame before anything was pushed (unbound) forgets nothing either', () {
      final v = AndroidSessionView();
      v.accept(_f('a', 2));
      expect(v.accept(AndroidSessionFacts.fromPush({'state': 'IDLE', 'link': 'unbound'})), isTrue);
      expect(v.facts.link, AndroidLink.unbound);
      expect(v.accept(_f('a', 2)), isTrue);
    });

    test('a push without a generation from the current object does not overwrite a known one', () {
      final v = AndroidSessionView();
      v.accept(_f('a', 4));
      expect(v.accept(_f('a', null)), isFalse);
      expect(v.facts.generation, 4);
    });

    test('A(10) → B without a generation → B(1): the new object does not inherit A\'s generation', () {
      final v = AndroidSessionView();
      v.accept(_f('a', 10, coreRun: 10));
      expect(v.accept(_f('b', null)), isTrue);
      expect(v.facts.instance, 'b');
      expect(v.facts.generation, isNull);
      expect(v.accept(_f('b', 1, coreRun: 1)), isTrue, reason: 'B counts from its own start, not from A\'s 10');
      expect(v.facts.generation, 1);
      expect(v.facts.coreRunsNow, isTrue);
      expect(v.accept(_f('a', 11)), isFalse);
    });
  });
}
