import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/ip_test.dart';
import 'package:mimox/app/providers.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/ui/earth/ip_test_button.dart';
import 'package:mimox/ui/prism_bridge.dart';
import 'package:mimox/ui/prism_l10n.dart';
import 'package:mimox/ui/theme.dart';

class _State extends ChangeNotifier implements AppState {
  @override
  bool busy = false;
  @override
  bool running = false;
  @override
  CoreStatus get status => CoreStatus.idle;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements IpTestSource {
  _Request(this.result);
  final Future<IpTestResult> Function(int? port) result;
  int calls = 0;
  int cancels = 0;
  int? lastPort;

  @override
  Future<IpTestResult> run({required int? proxyPort, required bool english}) {
    calls++;
    lastPort = proxyPort;
    return result(proxyPort);
  }

  @override
  void cancel() => cancels++;
}

Future<void> _pump(WidgetTester tester, _Request request) async {
  final state = _State();
  tester.view.physicalSize = const Size(360, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appStateProvider.overrideWith((ref) => state),
        ipTestRequestProvider.overrideWith(
          (ref) =>
              () => request,
        ),
      ],
      child: MaterialApp(
        theme: buildMimoTheme(Brightness.dark, space: true),
        localizationsDelegates: const [MimoUiLocalizationsDelegate()],
        builder: (context, child) => PrismBridge(child: child!),
        home: const Scaffold(
          body: Center(
            child: SizedBox(width: 170, height: 56, child: IpTestButton()),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('query begins only after opening and shows the returned IP', (
    tester,
  ) async {
    final request = _Request(
      (_) async => const IpTestResult(
        ip: '203.0.113.8',
        region: '日本 · 東京',
        isp: 'Example ISP',
      ),
    );
    await _pump(tester, request);
    expect(request.calls, 0);
    await tester.tap(find.text('IP 测试').first);
    await tester.pumpAndSettle();
    expect(request.calls, 1);
    expect(request.lastPort, isNull);
    expect(find.text('203.0.113.8'), findsOneWidget);
    expect(find.text('日本 · 東京'), findsOneWidget);
    expect(find.text('Example ISP'), findsOneWidget);
    expect(find.text('来源：ipwho.is · 仅代表本次请求'), findsOneWidget);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.text('复制 IP'));
    await tester.pumpAndSettle();
    expect(copied, '203.0.113.8');
    expect(find.text('已复制 IP'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pending query survives rebuilds and is cancelled when closed', (
    tester,
  ) async {
    final pending = Completer<IpTestResult>();
    final request = _Request((_) => pending.future);
    await _pump(tester, request);
    await tester.tap(find.text('IP 测试').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(request.calls, 1);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('203.0.113.8'), findsNothing);
    expect(request.cancels, greaterThanOrEqualTo(1));
  });

  testWidgets('failure offers retry and the retry updates the panel', (
    tester,
  ) async {
    var calls = 0;
    final request = _Request((_) async {
      calls++;
      if (calls == 1) throw const FormatException('offline');
      return const IpTestResult(ip: '203.0.113.9');
    });
    await _pump(tester, request);
    await tester.tap(find.text('IP 测试').first);
    await tester.pumpAndSettle();
    expect(find.text('无法获取公网 IP，请检查网络后重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('203.0.113.9'), findsOneWidget);
  });
}
