import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core_bridge/core_controller.dart';
import '../l10n/l10n.dart';
import 'providers.dart';

/// One observation, scoped to the open panel. Routing can differ by destination.
class IpTestResult {
  const IpTestResult({required this.ip, this.region, this.isp});
  final String ip;
  final String? region;
  final String? isp;

  static Future<IpTestResult> decode(Stream<List<int>> body) async {
    final bytes = <int>[];
    await for (final chunk in body) {
      if (bytes.length + chunk.length > 16384) {
        throw const FormatException('IP response too large');
      }
      bytes.addAll(chunk);
    }
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, dynamic> || json['success'] != true) {
      throw const FormatException('IP service unavailable');
    }
    final raw = json['ip'];
    final address = raw is String && !raw.contains('%')
        ? InternetAddress.tryParse(raw)
        : null;
    if (address == null ||
        address.isLoopback ||
        address.isLinkLocal ||
        address.isMulticast ||
        address.rawAddress.every((v) => v == 0)) {
      throw const FormatException('Invalid IP address');
    }
    String? field(Object? value) {
      if (value is! String ||
          value.length > 128 ||
          RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
              .hasMatch(value)) {
        return null;
      }
      final text = value.trim();
      return text.isEmpty ? null : text;
    }

    final location = <String>{
      for (final key in ['country', 'region', 'city']) ?field(json[key]),
    };
    final connection = json['connection'];
    return IpTestResult(
      ip: address.address,
      region: location.isEmpty ? null : location.join(' · '),
      isp: connection is Map
          ? field(connection['isp']) ?? field(connection['org'])
          : null,
    );
  }
}

/// The service infers the address from this HTTPS request. No node metadata,
/// subscription or address is sent as a query parameter.
abstract interface class IpTestSource {
  Future<IpTestResult> run({required int? proxyPort, required bool english});
  void cancel();
}

class IpTestRequest implements IpTestSource {
  IpTestRequest({HttpClient? client}) : _client = client ?? HttpClient();
  final HttpClient _client;
  bool _closed = false;

  @override
  void cancel() {
    if (_closed) return;
    _closed = true;
    _client.close(force: true);
  }

  @override
  Future<IpTestResult> run({
    required int? proxyPort,
    required bool english,
  }) async {
    try {
      if (proxyPort != null && (proxyPort < 1 || proxyPort > 65535)) {
        throw const FormatException('Invalid mixed port');
      }
      _client.connectionTimeout = const Duration(seconds: 5);
      _client.findProxy = (_) =>
          proxyPort == null ? 'DIRECT' : 'PROXY 127.0.0.1:$proxyPort';
      return await _fetch(english).timeout(const Duration(seconds: 10));
    } finally {
      cancel();
    }
  }

  Future<IpTestResult> _fetch(bool english) async {
    final uri = Uri.https('ipwho.is', '/', {
      'fields': 'success,ip,country,region,city,connection',
      'lang': english ? 'en' : 'zh-CN',
    });
    final request = await _client.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('IP lookup failed (${response.statusCode})');
    }
    return IpTestResult.decode(response);
  }
}

/// A panel owns its request. Neither ordinary state changes nor traffic ticks
/// trigger a new lookup. Retry takes a fresh snapshot of the current path.
final ipTestRequestProvider = Provider<IpTestSource Function()>(
  (ref) => IpTestRequest.new,
);

class IpTestBusy implements Exception {
  const IpTestBusy();
}

final ipTestProvider =
    FutureProvider.autoDispose<
      ({IpTestResult result, bool viaCore, DateTime measuredAt})
    >((ref) async {
      final state = ref.read(appStateProvider);
      if (state.busy ||
          (state.status.state != CoreState.idle && !state.running)) {
        throw const IpTestBusy();
      }
      final port = state.running ? state.settings.mixedPort : null;
      final request = ref.read(ipTestRequestProvider)();
      ref.onDispose(request.cancel);
      final result = await request.run(proxyPort: port, english: L10n.english);
      return (
        result: result,
        viaCore: port != null,
        measuredAt: DateTime.now(),
      );
    }, retry: (count, error) => null);
