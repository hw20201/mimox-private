// M4-AND-01: Inspect and Watch of the session facts through the UI's current
// binding (MainActivity's "inspect" method and its state EventChannel), and
// a UI that attaches again. The channels are mocked as MainActivity.kt
// answers them; no device is involved.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/android_core.dart';
import 'package:mimox/core_bridge/android_session.dart';

Map<String, Object?> _bound(String instance, int generation, {int coreRun = -1, String auth = 'granted'}) => {
  'state': coreRun == generation ? 'RUNNING' : 'IDLE',
  'error': null,
  'secret': 's',
  'link': 'bound',
  'instance': instance,
  'generation': generation,
  'auth': auth,
  'coreRun': coreRun,
};

const _disconnected = {'state': 'IDLE', 'error': 'core process exited', 'link': 'disconnected'};

/// MainActivity as seen through its channels: [last] is its last frame;
/// [push] sends a frame to the listening UI.
class _Activity {
  _Activity() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('mimox/core'), (call) async {
      if (call.method == 'inspect') return last;
      return null;
    });
    m.setMockStreamHandler(
      const EventChannel('mimox/core/state'),
      MockStreamHandler.inline(
        onListen: (args, sink) {
          _sink = sink;
          sink.success(last);
        },
        onCancel: (args) => _sink = null,
      ),
    );
    addTearDown(() {
      m.setMockMethodCallHandler(const MethodChannel('mimox/core'), null);
      m.setMockStreamHandler(const EventChannel('mimox/core/state'), null);
    });
  }

  Map<String, Object?> last = const {'state': 'IDLE', 'link': 'unbound'};
  MockStreamHandlerEventSink? _sink;

  Future<void> push(Map<String, Object?> frame) async {
    last = frame;
    _sink?.success(frame);
    await pumpEventQueue();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Inspect reads the current binding\'s last frame', () async {
    final a = _Activity()..last = _bound('a', 3, coreRun: 3);
    final f = await AndroidCore().inspectSession();
    expect(f.instance, 'a');
    expect(f.generation, 3);
    expect(f.coreRunsNow, isTrue);
    expect(f.authorization, VpnAuthorization.granted);
    expect(a.last['link'], 'bound');
  });

  test('Watch gives the facts after each frame that is not stale; the status stream is unchanged', () async {
    final a = _Activity()..last = _bound('a', 1);
    final core = AndroidCore();
    final seen = <AndroidSessionFacts>[];
    final states = [];
    final w = core.watchSession().listen(seen.add);
    final st = core.status.listen((s) => states.add(s.state.name));
    addTearDown(() => Future.wait([w.cancel(), st.cancel()]));
    await pumpEventQueue();
    await a.push(_bound('a', 2, coreRun: 2));
    await a.push(_bound('a', 1)); // late, older generation
    expect(seen.map((f) => f.generation), [1, 2]);
    expect(states, ['idle', 'running', 'idle'], reason: 'every frame still reaches the status stream');
    expect(core.session.facts.generation, 2);
  });

  test('the UI attaches again after it was killed: Inspect gives the running session; '
      'then the core process dies and a new service comes, and the dead one\'s late push is dropped', () async {
    final a = _Activity()..last = _bound('a', 5, coreRun: 5);
    // The first UI watched generation 5, then its process was killed.
    final first = AndroidCore();
    final w1 = first.watchSession().listen((_) {});
    await pumpEventQueue();
    await w1.cancel();

    // A new UI process: a new bridge, nothing known until it inspects.
    final again = AndroidCore();
    expect(again.session.facts.instance, isNull);
    final now = await again.inspectSession();
    expect(now.instance, 'a');
    expect(now.coreRunsNow, isTrue);

    final seen = <AndroidSessionFacts>[];
    final w2 = again.watchSession().listen(seen.add);
    addTearDown(w2.cancel);
    await pumpEventQueue();
    await a.push(_disconnected);
    expect(again.session.facts.link, AndroidLink.disconnected);
    expect(again.session.facts.instance, isNull);
    await a.push(_bound('b', 1));
    await a.push(_bound('a', 6, coreRun: 6)); // the dead object's late push
    expect(again.session.facts.instance, 'b');
    expect(seen.map((f) => (f.link, f.instance, f.generation)), [
      (AndroidLink.bound, 'a', 5),
      (AndroidLink.disconnected, null, null),
      (AndroidLink.bound, 'b', 1),
    ]);
  });

  test(
    'the UI attaches again to A at generation 10; A is destroyed and B created in the same :core '
    'process (no disconnection), B first pushes without a generation, then B(1): B is not held to A\'s count',
    () async {
      final a = _Activity()..last = _bound('a', 10, coreRun: 10);
      final core = AndroidCore();
      expect((await core.inspectSession()).generation, 10);
      final seen = <AndroidSessionFacts>[];
      final w = core.watchSession().listen(seen.add);
      addTearDown(w.cancel);
      await pumpEventQueue();
      await a.push({..._bound('b', 0), 'generation': null}); // B created, no generation yet
      await a.push(_bound('b', 1, coreRun: 1));
      expect(core.session.facts.instance, 'b');
      expect(core.session.facts.generation, 1);
      expect(core.session.facts.coreRunsNow, isTrue);
      expect((await core.inspectSession()).generation, 1, reason: 'Inspect agrees with Watch');
      expect(seen.map((f) => (f.instance, f.generation)), [('a', 10), ('b', null), ('b', 1)]);
    },
  );

  test('a service that sends no facts: bound but unknown, not a disconnection', () async {
    final a = _Activity()..last = _bound('a', 2, coreRun: 2);
    final core = AndroidCore();
    final w = core.watchSession().listen((_) {});
    addTearDown(w.cancel);
    await pumpEventQueue();
    await a.push(const {'state': 'RUNNING', 'error': null, 'secret': 's', 'link': 'bound'});
    expect(core.session.facts.link, AndroidLink.bound);
    expect(core.session.facts.coreRunsNow, isNull);
    await a.push(_bound('a', 2, coreRun: 2));
    expect(core.session.facts.instance, 'a', reason: 'the object was not forgotten');
  });
}
