import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mimox/app/geodata.dart';
import 'package:mimox/app/webdav.dart';

void main() {
  setUp(() {
    // Allow real loopback HttpServer calls in Flutter test environment.
    HttpOverrides.global = null;
  });

  group('GeoData updater', () {
    test('parseSha256Sum parses standard sha256sum lines', () {
      const hex =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      expect(parseSha256Sum('$hex  geosite.dat\n'), hex);
      expect(parseSha256Sum('  ${hex.toUpperCase()} *geoip.metadb'), hex);
      expect(parseSha256Sum('not-a-hash'), isNull);
    });

    test('downloads, verifies SHA-256, and atomically replaces GeoSite.dat and geoip.metadb', () async {
      final home = await Directory.systemTemp.createTemp('mimox-geodata-ok-');
      addTearDown(() => home.delete(recursive: true));

      final geositeBytes = utf8.encode('FAKE-GEOSITE-PAYLOAD-V2');
      final geoipBytes = utf8.encode('FAKE-GEOIP-METADB-V2');
      final geositeSha = sha256.convert(geositeBytes).toString();
      final geoipSha = sha256.convert(geoipBytes).toString();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        switch (req.uri.path) {
          case '/geosite.dat':
            req.response.add(geositeBytes);
          case '/geosite.dat.sha256sum':
            req.response.write('$geositeSha  geosite.dat\n');
          case '/geoip.metadb':
            req.response.add(geoipBytes);
          case '/geoip.metadb.sha256sum':
            req.response.write('$geoipSha  geoip.metadb\n');
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final progressEvents = <String>[];
      final status = await updateGeodata(
        home,
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}/'),
        onProgress: (name, received, total) => progressEvents.add(name),
      );

      expect(status.length, 2);
      expect(status[0].name, 'GeoSite.dat');
      expect(status[0].exists, isTrue);
      expect(status[0].size, geositeBytes.length);
      expect(status[1].name, 'geoip.metadb');
      expect(status[1].exists, isTrue);
      expect(status[1].size, geoipBytes.length);
      expect(progressEvents, containsAll(['GeoSite.dat', 'geoip.metadb']));

      expect(
        await File('${home.path}${Platform.pathSeparator}GeoSite.dat')
            .readAsBytes(),
        geositeBytes,
      );
      expect(
        await File('${home.path}${Platform.pathSeparator}geoip.metadb')
            .readAsBytes(),
        geoipBytes,
      );
    });

    test('rejects SHA-256 mismatch and preserves existing GeoSite.dat', () async {
      final home = await Directory.systemTemp.createTemp('mimox-geodata-bad-');
      addTearDown(() => home.delete(recursive: true));

      final existingFile =
          File('${home.path}${Platform.pathSeparator}GeoSite.dat');
      final original = utf8.encode('ORIGINAL-GOOD-GEOSITE');
      await existingFile.writeAsBytes(original, flush: true);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        switch (req.uri.path) {
          case '/geosite.dat':
            req.response.add(utf8.encode('CORRUPTED-GEOSITE'));
          case '/geosite.dat.sha256sum':
            req.response.write('${'a' * 64}  geosite.dat\n');
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });

      await expectLater(
        updateGeodata(
          home,
          baseUrl: Uri.parse('http://127.0.0.1:${server.port}/'),
        ),
        throwsA(isA<GeodataUpdateException>()),
      );

      expect(await existingFile.readAsBytes(), original);
      expect(await File('${existingFile.path}.part').exists(), isFalse);
    });
  });

  group('WebDavClient', () {
    test('resolves base URL, parent dirs, and target path safely', () {
      const cfg = WebDavConfig(
        url: 'https://dav.jianguoyun.com/dav',
        path: '/MimoX/sub/backup.mimoxbak',
      );
      expect(
        resolveWebDavFileUri(cfg).toString(),
        'https://dav.jianguoyun.com/dav/MimoX/sub/backup.mimoxbak',
      );
      expect(
        resolveWebDavParentDirs(cfg).map((u) => u.toString()).toList(),
        [
          'https://dav.jianguoyun.com/dav/MimoX/',
          'https://dav.jianguoyun.com/dav/MimoX/sub/',
        ],
      );
      expect(
        () => resolveWebDavFileUri(
          const WebDavConfig(url: 'ftp://example.com/dav'),
        ),
        throwsA(isA<WebDavException>()),
      );
      expect(
        () => resolveWebDavFileUri(
          const WebDavConfig(
            url: 'https://example.com/dav',
            path: '../secret.mimoxbak',
          ),
        ),
        throwsA(isA<WebDavException>()),
      );
    });

    test('supports PROPFIND test, Basic Auth, MKCOL + PUT upload, GET download, and 401/404 errors', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final expectedAuth = 'Basic ${base64Encode(utf8.encode('alice:app-pass'))}';
      final createdDirs = <String>{};
      final files = <String, Uint8List>{};

      server.listen((req) async {
        if (req.headers.value(HttpHeaders.authorizationHeader) != expectedAuth) {
          req.response.statusCode = 401;
          await req.response.close();
          return;
        }
        final path = req.uri.path;
        switch (req.method) {
          case 'PROPFIND':
            req.response.statusCode = 207;
          case 'MKCOL':
            if (createdDirs.contains(path)) {
              req.response.statusCode = 405;
            } else {
              createdDirs.add(path);
              req.response.statusCode = 201;
            }
          case 'PUT':
            final builder = BytesBuilder(copy: false);
            await for (final chunk in req) {
              builder.add(chunk);
            }
            files[path] = builder.takeBytes();
            req.response.statusCode = 201;
          case 'GET':
            final data = files[path];
            if (data == null) {
              req.response.statusCode = 404;
            } else {
              req.response.statusCode = 200;
              req.response.add(data);
            }
          default:
            req.response.statusCode = 405;
        }
        await req.response.close();
      });

      final base = 'http://127.0.0.1:${server.port}/dav';
      final cfg = WebDavConfig(
        url: base,
        username: 'alice',
        password: 'app-pass',
        path: 'MimoX/backup.mimoxbak',
      );

      // 1. Test connection with valid credentials
      await WebDavClient.testConnection(cfg);

      // 2. Test connection with wrong password -> 401 error
      await expectLater(
        WebDavClient.testConnection(
          WebDavConfig(url: base, username: 'alice', password: 'wrong'),
        ),
        throwsA(isA<WebDavException>()),
      );

      // 3. Download before upload -> 404 error
      await expectLater(
        WebDavClient.download(cfg),
        throwsA(isA<WebDavException>()),
      );

      // 4. Upload creates parent directory via MKCOL and writes payload via PUT
      final payload = Uint8List.fromList(utf8.encode('MIMOXBK1-encrypted-blob'));
      await WebDavClient.upload(cfg, payload);
      expect(createdDirs, contains('/dav/MimoX/'));

      // 5. Re-uploading when directory already exists (405) still succeeds
      await WebDavClient.upload(cfg, payload);

      // 6. Download returns exact bytes
      final got = await WebDavClient.download(cfg);
      expect(got, payload);
    });
  });
}
