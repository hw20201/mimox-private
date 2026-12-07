import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';

const _budget = Duration(milliseconds: 100);

class _Headers implements HttpHeaders {
  final values = <String, Object>{};

  @override
  ContentType? contentType;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response({this.statusCode = 200}) {
    body = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
        return Future<void>.value();
      },
    );
  }

  late final StreamController<List<int>> body;
  bool cancelled = false;
  bool listened = false;

  @override
  final int statusCode;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    listened = true;
    return body.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  final response = Completer<HttpClientResponse>();
  final written = StringBuffer();
  Object? abortError;
  int aborts = 0;
  int closes = 0;

  @override
  final _Headers headers = _Headers();

  @override
  void write(Object? object) => written.write(object);

  @override
  Future<HttpClientResponse> close() {
    closes++;
    return response.future;
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    aborts++;
    abortError = exception;
    // Leave close pending to model an adapter delivering a late response.
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements HttpClient {
  final opened = Completer<HttpClientRequest>();
  final calls = <(String, Uri)>[];
  int forceCloses = 0;

  @override
  Duration? connectionTimeout;

  @override
  String Function(Uri)? findProxy;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    calls.add((method, url));
    return opened.future;
  }

  @override
  void close({bool force = false}) {
    if (force) forceCloses++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MihomoApi _api(_Client client) => HttpOverrides.runZoned(
  () => MihomoApi(
    const TcpEndpoint('127.0.0.1', 12345, 'test-secret'),
    requestTimeout: _budget,
  ),
  createHttpClient: (_) => client,
);

void main() {
  late _Client client;
  late _Request request;
  late _Response response;
  late MihomoApi api;

  void initialize() {
    client = _Client();
    request = _Request();
    response = _Response();
    api = _api(client);
  }

  tearDown(() async {
    api.close();
    if (!response.listened) response.listen(null);
    if (!response.body.isClosed) {
      final alreadyCancelled = response.cancelled;
      final closing = response.body.close();
      if (!alreadyCancelled) await closing;
    }
  });

  testWidgets(
    'opening a request shares the deadline and aborts a late handle',
    (tester) async {
      initialize();
      final pending = api.version();
      final checked = expectLater(pending, throwsA(isA<TimeoutException>()));
      await tester.pump(const Duration(milliseconds: 99));
      expect(request.aborts, 0);
      await tester.pump(const Duration(milliseconds: 1));
      await checked;

      client.opened.complete(request);
      await tester.pump();
      expect(request.aborts, 1);
      expect(request.abortError, isA<TimeoutException>());
      expect(request.closes, 0);
    },
  );

  testWidgets('stalled headers time out and a late body is cancelled', (
    tester,
  ) async {
    initialize();
    client.opened.complete(request);
    final pending = api.version();
    final checked = expectLater(pending, throwsA(isA<TimeoutException>()));
    await tester.pump();
    expect(request.closes, 1);
    await tester.pump(_budget);
    await checked;
    expect(request.aborts, 1);
    expect(
      client.forceCloses,
      0,
      reason: 'a finite timeout must not close shared streams',
    );

    request.response.complete(response);
    await tester.pump();
    expect(response.cancelled, isTrue);
  });

  testWidgets('headers do not reset the total body deadline', (tester) async {
    initialize();
    final pending = api.version();
    final checked = expectLater(pending, throwsA(isA<TimeoutException>()));
    await tester.pump(const Duration(milliseconds: 40));
    client.opened.complete(request);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    request.response.complete(response);
    response.body.add(utf8.encode('{"version":"unfinished'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 19));
    expect(request.aborts, 0);
    expect(response.cancelled, isFalse);

    await tester.pump(const Duration(milliseconds: 1));
    await checked;
    expect(request.aborts, 1);
    expect(response.cancelled, isTrue);
  });

  testWidgets('finite JSON success preserves authentication and parsing', (
    tester,
  ) async {
    initialize();
    client.opened.complete(request);
    request.response.complete(response);
    final pending = api.version();
    response.body.add(utf8.encode('{"version":"test"}'));
    unawaited(response.body.close());
    await tester.pump();
    expect(await pending, 'test');
    expect(client.calls.single.$1, 'GET');
    expect(client.calls.single.$2.path, '/version');
    expect(
      request.headers.values[HttpHeaders.authorizationHeader],
      'Bearer test-secret',
    );

    await tester.pump(_budget * 2);
    expect(request.aborts, 0);
  });

  testWidgets('select keeps its PUT body and accepts an empty response', (
    tester,
  ) async {
    initialize();
    client.opened.complete(request);
    request.response.complete(response);
    final pending = api.select('Select', 'Test');
    unawaited(response.body.close());
    await tester.pump();
    await pending;
    expect(client.calls.single.$1, 'PUT');
    expect(client.calls.single.$2.path, '/proxies/Select');
    expect(jsonDecode(request.written.toString()), {'name': 'Test'});
    expect(request.headers.contentType, ContentType.json);
    expect(request.aborts, 0);
  });

  testWidgets('HTTP status and error body are preserved', (tester) async {
    initialize();
    final failed = _Response(statusCode: 503);
    client.opened.complete(request);
    request.response.complete(failed);
    final checked = expectLater(
      api.version(),
      throwsA(
        isA<MihomoApiException>()
            .having((error) => error.status, 'status', 503)
            .having(
              (error) => error.message,
              'message',
              'temporarily unavailable',
            ),
      ),
    );
    failed.body.add(utf8.encode('temporarily unavailable'));
    unawaited(failed.body.close());
    await tester.pump();
    await checked;
    expect(request.aborts, 0);
  });

  for (final group in [false, true]) {
    testWidgets(
      '${group ? 'group' : 'node'} delay honors its configured budget',
      (tester) async {
        initialize();
        client.opened.complete(request);
        request.response.complete(response);
        final Future<Object?> pending = group
            ? api.groupDelay(
                'Select',
                url: 'https://test.invalid',
                timeoutMs: 10000,
              )
            : api.delay('Test', url: 'https://test.invalid', timeoutMs: 10000);
        await tester.pump();
        await tester.pump(const Duration(seconds: 6));
        expect(request.aborts, 0);
        expect(client.calls.single.$2.queryParameters['timeout'], '10000');
        response.body.add(
          utf8.encode(group ? '{"Test":6000}' : '{"delay":6000}'),
        );
        unawaited(response.body.close());
        await tester.pump();
        expect(await pending, group ? <String, int>{'Test': 6000} : 6000);
        expect(request.aborts, 0);
      },
    );

    testWidgets(
      '${group ? 'group' : 'node'} delay reports failure after its full budget',
      (tester) async {
        initialize();
        client.opened.complete(request);
        final Future<Object?> pending = group
            ? api.groupDelay(
                'Select',
                url: 'https://test.invalid',
                timeoutMs: 10000,
              )
            : api.delay('Test', url: 'https://test.invalid', timeoutMs: 10000);
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect(
          request.aborts,
          0,
          reason: 'allow time for the controller reply',
        );
        await tester.pump(_budget);
        expect(await pending, group ? <String, int>{} : null);
        expect(request.aborts, 1);
      },
    );
  }

  for (final kind in ['traffic', 'memory', 'logs']) {
    testWidgets(
      '$kind streams remain live beyond the finite request deadline',
      (tester) async {
        initialize();
        client.opened.complete(request);
        request.response.complete(response);
        final Stream<Object?> stream = switch (kind) {
          'traffic' => api.traffic(),
          'memory' => api.memory(),
          _ => api.logs(),
        };
        final events = <Object?>[];
        final errors = <Object>[];
        final subscription = stream.listen(events.add, onError: errors.add);
        await tester.pump();
        final line = switch (kind) {
          'traffic' => '{"up":1,"down":2}\n',
          'memory' => '{"inuse":3}\n',
          _ => '{"type":"info","payload":"test"}\n',
        };
        response.body.add(utf8.encode(line));
        await tester.pump();
        expect(events, hasLength(1));

        await tester.pump(_budget * 2);
        response.body.add(utf8.encode(line));
        await tester.pump();
        expect(events, hasLength(2));
        expect(errors, isEmpty);
        expect(request.aborts, 0);
        expect(response.cancelled, isFalse);

        final cancellation = subscription.cancel();
        response.body.add(utf8.encode(line));
        await tester.pump();
        await cancellation;
        expect(events, hasLength(2));
        expect(errors, isEmpty);
        expect(response.cancelled, isTrue);
        unawaited(response.body.close());
        await tester.pump();
      },
    );
  }
}
