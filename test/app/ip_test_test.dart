import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/ip_test.dart';

Stream<List<int>> _body(String value) => Stream.value(utf8.encode(value));

class _PendingClient implements HttpClient {
  final _request = Completer<HttpClientRequest>();
  final closeModes = <bool>[];
  Uri? destination;
  String? route;

  @override
  set connectionTimeout(Duration? value) {}

  @override
  set findProxy(String Function(Uri)? select) {
    route = select?.call(Uri.https('ipwho.is', '/'));
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    destination = url;
    return _request.future;
  }

  @override
  void close({bool force = false}) {
    closeModes.add(force);
    _request.completeError(const HttpException('Client closed'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('uses only the local proxy and force-closes on timeout', (
    tester,
  ) async {
    final client = _PendingClient();
    final request = IpTestRequest(client: client);
    final timedOut = expectLater(
      request.run(proxyPort: 7890, english: true),
      throwsA(isA<TimeoutException>()),
    );
    expect(client.route, 'PROXY 127.0.0.1:7890');
    expect(client.destination?.scheme, 'https');
    expect(client.destination?.host, 'ipwho.is');
    await tester.pump(const Duration(seconds: 10));
    await timedOut;
    request.cancel();
    expect(client.closeModes, [true]);
  });

  test('decodes current IP and optional location and provider', () async {
    final value = await IpTestResult.decode(
      _body(
        '{"success":true,"ip":"203.0.113.8","country":"日本","region":"東京","city":"千代田区","connection":{"isp":"Example ISP"}}',
      ),
    );
    expect(value.ip, '203.0.113.8');
    expect(value.region, '日本 · 東京 · 千代田区');
    expect(value.isp, 'Example ISP');
  });

  test('accepts IPv6 and tolerates missing optional metadata', () async {
    final value = await IpTestResult.decode(
      _body('{"success":true,"ip":"2001:db8::8"}'),
    );
    expect(value.ip, '2001:db8::8');
    expect(value.region, isNull);
    expect(value.isp, isNull);
  });

  for (final address in [
    'not-an-ip',
    '127.0.0.1',
    '169.254.2.3',
    '0.0.0.0',
    '224.0.0.1',
  ]) {
    test('rejects unusable IP $address', () async {
      await expectLater(
        IpTestResult.decode(_body('{"success":true,"ip":"$address"}')),
        throwsFormatException,
      );
    });
  }

  test(
    'rejects failed service response and metadata control characters',
    () async {
      await expectLater(
        IpTestResult.decode(_body('{"success":false,"ip":"203.0.113.8"}')),
        throwsFormatException,
      );
      final value = await IpTestResult.decode(
        _body('{"success":true,"ip":"203.0.113.8","city":"x\\nInjected"}'),
      );
      expect(value.region, isNull);
    },
  );

  test('rejects oversized response before JSON parsing', () async {
    final body = Stream<List<int>>.value(utf8.encode(' ' * 17000));
    await expectLater(IpTestResult.decode(body), throwsFormatException);
  });
}
