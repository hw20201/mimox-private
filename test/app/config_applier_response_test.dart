import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/config_applier.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/profile_repo.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';

class _Repo implements ProfileRepo {
  Map<String, MemberRef> choices = {};
  final requestedProfiles = <int>[];

  @override
  Future<Map<String, MemberRef>> selections(int profileId) async {
    requestedProfiles.add(profileId);
    return choices;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api implements MihomoApi {
  Future<String> Function() onVersion = () async =>
      throw StateError('controller unavailable');
  int versionCalls = 0;
  int groupsCalls = 0;
  List<ProxyGroup> availableGroups = [];
  final selected = <(String, String)>[];

  @override
  Future<String> version() {
    versionCalls++;
    return onVersion();
  }

  @override
  Future<List<ProxyGroup>> groups() async {
    groupsCalls++;
    return availableGroups;
  }

  @override
  Future<void> select(String group, String member) async {
    selected.add((group, member));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Core implements CoreController {
  Future<Map<String, Object?>> Function() onHello = () async => {
    'error': 'handshake unavailable',
  };
  final requests = <({String method, Map<String, Object?> params})>[];

  @override
  Future<Map<String, Object?>> rpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) {
    requests.add((method: method, params: params));
    return onHello();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Repo repo;
  late _Core core;
  late _Api api;
  late ConfigApplier applier;

  setUp(() {
    repo = _Repo();
    core = _Core();
    api = _Api();
    applier = ConfigApplier(repo, core, Directory('.'));
  });

  test(
    'restoreSelections with no saved choices makes no API requests',
    () async {
      expect(await applier.restoreSelections(api, 42, GenResult()), isEmpty);
      expect(repo.requestedProfiles, [42]);
      expect(api.groupsCalls, 0);
      expect(api.versionCalls, 0);
      expect(api.selected, isEmpty);
      expect(core.requests, isEmpty);
    },
  );

  test(
    'restoreSelections still restores saved choices by node identity',
    () async {
      repo.choices = {'Select': const NodeRef(7)};
      api.availableGroups = [
        const ProxyGroup('Select', 'Selector', 'DIRECT', ['DIRECT', 'Test']),
      ];
      final gen = GenResult()..nameByNodeId[7] = 'Test';

      expect(await applier.restoreSelections(api, 42, gen), isEmpty);
      expect(api.groupsCalls, 1);
      expect(api.selected, [('Select', 'Test')]);
    },
  );

  testWidgets('a failed controller and RPC handshake never report healthy', (
    tester,
  ) async {
    bool? result;
    final pending = applier
        .checkHealth(api, now: tester.binding.clock.now)
        .then((value) => result = value);
    await tester.pump();
    expect(result, isNull);
    expect(core.requests.single.method, 'core.hello');

    await tester.pump(const Duration(milliseconds: 4999));
    expect(result, isNull);
    await tester.pump(const Duration(milliseconds: 1));
    expect(await pending, isFalse);
    expect(result, isFalse);
    expect(api.versionCalls, greaterThan(1));
  });

  testWidgets('a responsive controller needs no RPC fallback', (tester) async {
    api.onVersion = () async => 'test';
    final pending = applier.checkHealth(api, now: tester.binding.clock.now);
    await tester.pump();

    expect(await pending, isTrue);
    expect(api.versionCalls, 1);
    expect(core.requests, isEmpty);
  });

  testWidgets('a successful Concord handshake can confirm health', (
    tester,
  ) async {
    core.onHello = () async => {'protocol': 1};
    final pending = applier.checkHealth(api, now: tester.binding.clock.now);
    await tester.pump();

    expect(await pending, isTrue);
    expect(core.requests.single.method, 'core.hello');
    expect(core.requests.single.params, {
      'protocol': {'min': 1, 'max': 1},
      'client': {'name': 'mimox', 'version': '1'},
    });
  });

  testWidgets(
    'RPC fallback gets only the remainder of the five-second budget',
    (tester) async {
      api.onVersion = () async {
        await Future<void>.delayed(const Duration(seconds: 4));
        throw StateError('late controller failure');
      };
      final hello = Completer<Map<String, Object?>>();
      core.onHello = () => hello.future;
      bool? result;
      final pending = applier
          .checkHealth(api, now: tester.binding.clock.now)
          .then((value) => result = value);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(core.requests, hasLength(1));
      expect(result, isNull);

      await tester.pump(const Duration(milliseconds: 999));
      expect(result, isNull);
      await tester.pump(const Duration(milliseconds: 1));
      expect(result, isFalse);
      expect(await pending, isFalse);
      expect(api.versionCalls, 1);

      hello.complete({'protocol': 1});
      await tester.pump();
      expect(
        result,
        isFalse,
        reason: 'a late handshake cannot reverse timeout',
      );
    },
  );

  testWidgets(
    'an unresponsive REST controller exhausts the budget without RPC',
    (tester) async {
      final version = Completer<String>();
      api.onVersion = () => version.future;
      bool? result;
      final pending = applier
          .checkHealth(api, now: tester.binding.clock.now)
          .then((value) => result = value);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 4999));
      expect(result, isNull);

      await tester.pump(const Duration(milliseconds: 1));
      expect(result, isFalse);
      expect(await pending, isFalse);
      expect(core.requests, isEmpty);
      expect(api.versionCalls, 1);
      version.complete('late version');
      await tester.pump();
      expect(result, isFalse);
    },
  );

  testWidgets('retry delay is clipped to the remaining health budget', (
    tester,
  ) async {
    api.onVersion = () async {
      await Future<void>.delayed(const Duration(milliseconds: 4900));
      throw StateError('controller failure near deadline');
    };
    bool? result;
    final pending = applier
        .checkHealth(api, now: tester.binding.clock.now)
        .then((value) => result = value);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 4900));
    expect(core.requests, hasLength(1));
    await tester.pump(const Duration(milliseconds: 99));
    expect(result, isNull);

    await tester.pump(const Duration(milliseconds: 1));
    expect(result, isFalse);
    expect(await pending, isFalse);
    expect(api.versionCalls, 1);
  });
}
