import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeCore extends CoreController {
  _FakeCore({this.restoreGate, this.restoreFailure}) {
    events.onListen = () => statusListenCount++;
  }

  final StreamController<CoreStatus> events =
      StreamController<CoreStatus>.broadcast(sync: true);
  final Completer<void>? restoreGate;
  final Object? restoreFailure;
  int statusListenCount = 0;

  @override
  Stream<CoreStatus> get status => events.stream;

  @override
  bool get isRunning => false;

  @override
  Future<void> restoreStaleSystemProxy() async {
    final gate = restoreGate;
    if (gate != null) await gate.future;
    final error = restoreFailure;
    if (error != null) throw error;
  }

  @override
  Future<bool> start(StartRequest req) async => false;

  @override
  Future<void> stop({String? traceId}) async {}

  @override
  Future<String?> validate(String configYaml) async => null;

  @override
  Future<String?> reload(String configYaml) async => null;

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async =>
      const {};

  @override
  Future<ControllerEndpoint?> endpoint() async => null;

  @override
  void dispose() => unawaited(events.close());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'open overlaps library lookup but withholds UI-ready state until restore',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'mimox-startup-parallel-',
      );
      addTearDown(() => dir.delete(recursive: true));
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDb(NativeDatabase.memory());
      final restoreGate = Completer<void>();
      final core = _FakeCore(restoreGate: restoreGate);
      AppState? state;
      final opening = AppState.openForTest(
        db: db,
        core: core,
        prefs: prefs,
        dataDir: dir,
      );
      opening.then((value) => state = value);
      addTearDown(() async {
        if (!restoreGate.isCompleted) restoreGate.complete();
        final value = state ?? await opening;
        value.dispose();
      });

      final libraryRows = await db
          .select(db.profiles)
          .watch()
          .firstWhere((rows) => rows.any((row) => row.kind == 'library'));

      expect(libraryRows.where((row) => row.kind == 'library'), hasLength(1));
      expect(
        state,
        isNull,
        reason: 'open must remain blocked by stale proxy recovery',
      );
      expect(
        core.statusListenCount,
        0,
        reason: 'UI/core status subscription is installed only after init',
      );

      restoreGate.complete();
      final opened = await opening;
      expect(opened.active?.kind, 'library');
      expect(opened.active?.id, opened.libraryId);
      expect(core.statusListenCount, 1);
    },
  );

  test('restore failure is recorded while startup still returns the library profile', () async {
    final dir = await Directory.systemTemp.createTemp(
      'mimox-startup-restore-error-',
    );
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDb(NativeDatabase.memory());
    final core = _FakeCore(
      restoreFailure: StateError('injected restore failure'),
    );

    final opened = await AppState.openForTest(
      db: db,
      core: core,
      prefs: prefs,
      dataDir: dir,
    );
    addTearDown(opened.dispose);

    expect(opened.active?.kind, 'library');
    expect(opened.active?.id, opened.libraryId);
    expect(opened.lastError, contains('injected restore failure'));
    expect(core.statusListenCount, 1);
  });
}
