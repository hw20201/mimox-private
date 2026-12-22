import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:acra/app/updater.dart';
import 'package:acra/app/version.dart';

void main() {
  test('the version constant is the pubspec version', () {
    final m = RegExp(
      r'^version:\s*([0-9][^+\s]*)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync());
    expect(m!.group(1), appVersion);
  });

  test(
    'versions compare part by part; a pre-release is older than its release',
    () {
      expect(compareVersions('0.6.1', '0.6.0'), greaterThan(0));
      expect(compareVersions('v0.10.0', '0.9.9'), greaterThan(0));
      expect(compareVersions('0.6.0', 'v0.6.0'), 0);
      expect(compareVersions('0.6', '0.6.0'), 0);
      expect(compareVersions('1.0.0-beta.2', '1.0.0'), lessThan(0));
      expect(compareVersions('1.0.0-beta.2', '1.0.0-beta.1'), greaterThan(0));
      expect(compareVersions('0.6.0+61', '0.6.0+60'), 0);
    },
  );

  final release = Release.fromJson({
    'tag_name': 'v2.0.0',
    'name': 'Acra 2.0.0',
    'body': 'notes',
    'html_url': 'https://github.com/hw20201/mimox-private/releases/tag/v0.7.0',
    'assets': [
      {
        'name': 'Acra-2.0.0-android-arm64-v8a.apk',
        'browser_download_url': 'https://x/a64',
        'size': 10,
        'digest': 'sha256:ABCDEF',
      },
      {
        'name': 'Acra-2.0.0-android-armeabi-v7a.apk',
        'browser_download_url': 'https://x/a32',
        'size': 10,
      },
      {
        'name': 'Acra-2.0.0-android-universal.apk',
        'browser_download_url': 'https://x/u',
        'size': 10,
      },
      {
        'name': 'Acra-2.0.0-windows-x64.zip',
        'browser_download_url': 'https://x/w',
        'size': 10,
      },
    ],
  });

  test('release JSON and the asset for each device', () {
    expect(release.version, '2.0.0');
    expect(release.assets.first.sha256, 'abcdef');
    expect(
      assetFor(release, android: true, abi: 'arm64-v8a')!.url,
      'https://x/a64',
    );
    expect(
      assetFor(release, android: true, abi: 'armeabi-v7a')!.url,
      'https://x/a32',
    );
    expect(
      assetFor(release, android: true, abi: 'x86_64')!.url,
      'https://x/u',
      reason: 'falls back to the universal APK',
    );
    expect(assetFor(release, android: false)!.url, 'https://x/w');
  });

  test(
    'Acra never offers an upstream MimoX APK for a package-incompatible update',
    () {
      final upstreamOnly = Release.fromJson({
        'tag_name': 'v99.0.0',
        'assets': [
          {
            'name': 'MimoX-99.0.0-android-arm64-v8a.apk',
            'browser_download_url': 'https://x/mimox.apk',
            'size': 10,
          },
        ],
      });
      expect(assetFor(upstreamOnly, android: true, abi: 'arm64-v8a'), isNull);
      expect(updateRepo, 'hw20201/mimox-private');
    },
  );

  test('download checks the published SHA-256', () async {
    final body = utf8.encode('the update' * 1000);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) {
      r.response.contentLength = body.length;
      r.response.add(body);
      r.response.close();
    });
    final dir = await Directory.systemTemp.createTemp('mimox-upd-');
    try {
      final url = 'http://127.0.0.1:${server.port}/f';
      final good = ReleaseAsset(
        'ok.zip',
        url,
        body.length,
        sha256: sha256.convert(body).toString(),
      );
      var last = 0;
      final f = await download(
        good,
        dir,
        onProgress: (got, total) => last = got,
      );
      expect(await f.readAsBytes(), body);
      expect(last, body.length);

      final bad = ReleaseAsset('bad.zip', url, body.length, sha256: '00' * 32);
      await expectLater(download(bad, dir), throwsA(isA<StateError>()));
      expect(
        File('${dir.path}${Platform.pathSeparator}bad.zip').existsSync(),
        isFalse,
        reason: 'a bad download is removed',
      );
    } finally {
      await server.close(force: true);
      await dir.delete(recursive: true);
    }
  });
}
