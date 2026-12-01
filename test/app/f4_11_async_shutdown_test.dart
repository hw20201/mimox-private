import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/app/session_coordinator.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubCore extends CoreController {
  final _ctrl = StreamController<CoreStatus>.broadcast();
  bool running = false;

  void emit(CoreStatus s) {
    running = s.state == CoreState.running && !s.revoked;
    _ctrl.add(s);
  }

  @override
  Stream<CoreStatus> get status => _ctrl.stream;
  @override
  bool get isRunning => running;
  @override
  Future<bool> start(StartRequest req) async {
    running = true;
    return true;
  }
  @override
  Future<void> stop() async => running = false;
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  void dispose() => _ctrl.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F4-11 async shutdown and journal write lifecycle', () {
    test('F4-11-A: shutdown waits for paused revoke journal write before returning (no PathNotFoundException)', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f4-11-a-');
      final sess = SessionCoordinator(dataDir: dir);
      await sess.open();

      final persistEntered = Completer<void>();
      final releasePersist = Completer<void>();
      var persistCount = 0;
      sess.onBeforePersistJournal = () async {
        persistCount++;
        if (persistCount == 1) {
          persistEntered.complete();
          await releasePersist.future;
        }
      };

      final revokeFuture = sess.revoke(
        clientId: 'platform',
        requestId: 'rev-1',
        cleanup: (_) async => SessionExecResult(
          state: ReceiptState.succeeded,
          snapshot: RuntimeFactsSnapshot.initial(),
        ),
      );

      await persistEntered.future;

      var shutdownCompleted = false;
      final shutdownFuture = sess.shutdown().then((_) => shutdownCompleted = true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(shutdownCompleted, isFalse, reason: 'shutdown must wait for in-flight journal write');

      releasePersist.complete();
      await shutdownFuture;
      final reply = await revokeFuture;
      expect(reply.accepted, isTrue);
      expect(shutdownCompleted, isTrue);

      // Deleting directory immediately after shutdown must succeed with zero background writes!
      await dir.delete(recursive: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(await dir.exists(), isFalse);
    });

    test('F4-11-B: closing while a command is executing rejects new commands cleanly and awaits active command', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f4-11-b-');
      final sess = SessionCoordinator(dataDir: dir);
      await sess.open();

      final cmdEntered = Completer<void>();
      final releaseCmd = Completer<void>();
      final activeCmd = sess.submit(
        const CommandEnvelope(clientId: 'ui', requestId: 'cmd-1', catalogEpoch: 'epoch-1', command: 'connect'),
        (ctx) async {
          cmdEntered.complete();
          await releaseCmd.future;
          return SessionExecResult(
            state: ReceiptState.succeeded,
            deploymentId: 'dep-1',
            snapshot: RuntimeFactsSnapshot.initial().copyWith(outcome: SessionOutcome.active),
          );
        },
      );

      await cmdEntered.future;
      final shutdownFuture = sess.shutdown();

      // Any new command submitted after shutdown starts must be cleanly rejected!
      final rejected = await sess.submit(
        const CommandEnvelope(clientId: 'ui', requestId: 'cmd-2', catalogEpoch: 'epoch-1', command: 'connect'),
        (_) async => throw StateError('must not execute after shutdown'),
      );
      expect(rejected.status, SubmitStatus.rejected);

      releaseCmd.complete();
      await shutdownFuture;
      final firstReply = await activeCmd;
      expect(firstReply.accepted, isTrue);

      await dir.delete(recursive: true);
    });

    test('F4-11-C: AppState.shutdown drains revoke cleanup & journal writes before dir deletion', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f4-11-c-');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final core = _StubCore();
      final state = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: core,
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );

      final persistEntered = Completer<void>();
      final releasePersist = Completer<void>();
      state.session.onBeforePersistJournal = () async {
        if (!persistEntered.isCompleted) {
          persistEntered.complete();
          await releasePersist.future;
        }
      };

      // Trigger async revoke from platform status callback
      core.emit(const CoreStatus(CoreState.idle, revoked: true, error: 'revoked', instanceId: 'i1', generation: 5));
      await persistEntered.future;

      var done = false;
      final shutdownFuture = state.close().then((_) => done = true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(done, isFalse, reason: 'AppState.close must wait for in-flight revoke cleanup & journal write');

      releasePersist.complete();
      await shutdownFuture;
      state.dispose();
      expect(done, isTrue);

      // Immediate deletion must succeed cleanly with zero trailing PathNotFoundException!
      await dir.delete(recursive: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(await dir.exists(), isFalse);
    });

    test('F4-11-D: repeated shutdown/close calls on SessionCoordinator and AppState are idempotent', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-f4-11-d-');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final state = await AppState.openForTest(
        db: AppDb(NativeDatabase.memory()),
        core: _StubCore(),
        prefs: prefs,
        dataDir: dir,
        tunSupportedOverride: false,
      );

      await Future.wait([state.close(), state.close()]);
      await state.close();
      await state.session.shutdown();
      state.dispose();
      state.dispose();

      await dir.delete(recursive: true);
    });
  });
}
