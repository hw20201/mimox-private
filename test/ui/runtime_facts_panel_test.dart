// Fifth M1 audit, P2-01: every system proxy state that needs the user's
// decision (conflict, unknown owner, unresolved) shows what restoring may
// overwrite, and "restore original" asks again before the core repairs.
// The core is a fake: nothing reads or writes the real system proxy.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/runtime_facts.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/ui/runtime_facts_panel.dart';
import 'package:mimox/ui/theme.dart';

import '../app/support/m1_fakes.dart';

const _other = '10.1.1.1:3128';

final _states = <String, SysProxyRelease>{
  'conflict': const SysProxyRelease('conflict', ours: ['ProxyEnable'], external: ['ProxyServer']),
  'unknown_owner': const SysProxyRelease('unknown_owner', unknown: ['ProxyEnable', 'ProxyServer']),
  'unresolved': const SysProxyRelease('unresolved',
      unknown: ['ProxyEnable', 'ProxyServer'], reason: 'another program changed the system proxy while MimoX was setting it'),
};

const _risk = {
  'conflict': '恢复原来的设置可能覆盖其他程序修改过的系统代理配置（ProxyServer）',
  'unknown_owner': '旧版备份无法确认现在的系统代理是谁设置的，恢复备份里的设置可能覆盖其他程序的设置',
  'unresolved': '上次设置系统代理没有完成，恢复原来的设置可能覆盖这期间其他程序做的修改',
};

/// The panel for a state left at startup (core not started: the panel
/// shows the system proxy alone); another program's proxy is in the OS.
Future<M1Fixture> _pump(WidgetTester t, SysProxyRelease stale) async {
  final f = (await t.runAsync(() async {
    final f = await openM1(
      makeCore: (m) => ScriptedCore(m)
        ..proxySupported = true
        ..receipt = true
        ..osServer = _other
        ..stale = stale,
    );
    await f.state.setActive(f.ids['A']!);
    return f;
  }))!;
  t.view.physicalSize = const Size(1000, 1400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: buildMimoTheme(Brightness.light),
    home: Scaffold(
      body: SingleChildScrollView(
        child: ListenableBuilder(listenable: f.state, builder: (context, child) => RuntimeFactsPanel(s: f.state)),
      ),
    ),
  ));
  return f;
}

/// Lets AppState finish what a tap started (the fake core is async).
Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await t.pumpAndSettle();
}

String _restoreLabel(String state) => state == 'unknown_owner' ? '恢复备份里的设置' : '恢复原来的设置';

void main() {
  for (final MapEntry(key: name, value: state) in _states.entries) {
    group(name, () {
      testWidgets('shows what restoring may overwrite', (t) async {
        final f = await _pump(t, state);
        expect(f.state.sysProxyConflict?.outcome, name);
        expect(find.text(_risk[name]!), findsOneWidget);
        expect(find.text(_restoreLabel(name)), findsOneWidget);
        expect(find.text('保留现在的设置'), findsOneWidget);
      });

      testWidgets('restore asks first; cancelling never reaches the core', (t) async {
        final f = await _pump(t, state);
        await t.tap(find.text(_restoreLabel(name)));
        await t.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.textContaining('其他程序现在的系统代理设置会被替换'), findsOneWidget);
        expect(f.core.repairs, isEmpty, reason: 'nothing before the user confirms');

        await t.tap(find.text('取消'));
        await _settle(t);
        expect(find.byType(AlertDialog), findsNothing);
        expect(f.core.repairs, isEmpty);
        expect(f.core.osServer, _other, reason: 'no OS write');
        expect(f.state.sysProxyConflict?.outcome, name, reason: 'still waiting for the decision');
        expect(find.text(_risk[name]!), findsOneWidget);
      });

      testWidgets('confirming restores through the core repair', (t) async {
        final f = await _pump(t, state);
        await t.tap(find.text(_restoreLabel(name)));
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, '恢复'));
        await _settle(t);

        expect(f.core.repairs, [true]);
        expect(f.state.sysProxyConflict, isNull);
        expect(find.text(_risk[name]!), findsNothing);
      });

      testWidgets('keep current asks nothing and leaves the OS as it is', (t) async {
        final f = await _pump(t, state);
        await t.tap(find.text('保留现在的设置'));
        await _settle(t);

        expect(find.byType(AlertDialog), findsNothing);
        expect(f.core.repairs, [false]);
        expect(f.core.osServer, _other);
        expect(f.state.sysProxyConflict, isNull);
      });

      testWidgets('a failed restore keeps the state and the warning', (t) async {
        final f = await _pump(t, state);
        f.core.repairError = const FileSystemException('injected: registry write failed');
        await t.tap(find.text(_restoreLabel(name)));
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, '恢复'));
        await _settle(t);

        expect(f.core.repairs, [true]);
        expect(f.state.sysProxyConflict?.outcome, name, reason: 'never shown as restored');
        expect(f.state.lastError, contains('injected: registry write failed'));
        expect(f.state.runtimeFacts.systemProxy.observed, isNot(ResourceState.off));
        expect(find.text(_risk[name]!), findsOneWidget);
        expect(find.text(_restoreLabel(name)), findsOneWidget);
      });
    });
  }

  testWidgets('a repair that meets a new change again stays unresolved', (t) async {
    final f = await _pump(t, _states['unresolved']!);
    f.core.repairResult = const SysProxyRelease('unresolved', unknown: ['ProxyServer'], reason: 'changed while repairing');
    await t.tap(find.text('恢复原来的设置'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, '恢复'));
    await _settle(t);

    expect(f.core.repairs, [true]);
    expect(f.state.sysProxyConflict?.unresolved, isTrue);
    expect(find.text(_risk['unresolved']!), findsOneWidget);
  });
}
