import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mimox/app/app_state.dart';
import 'package:mimox/app/backup.dart';
import 'package:mimox/app/desktop_shell.dart';
import 'package:mimox/app/geodata.dart';
import 'package:mimox/app/settings.dart';
import 'package:mimox/app/webdav.dart';
import 'package:mimox/core_bridge/core_controller.dart';
import 'package:mimox/core_bridge/mihomo_api.dart';
import 'package:mimox/data/db.dart';

/// Minimal valid protobuf `GeoSiteList` containing one `GeoSite` entry
/// (`entry[0].country_code = "CN"`).
Uint8List _validGeoSiteBytes(String tag) {
  final tagBytes = utf8.encode(tag);
  final inner = <int>[0x0A, tagBytes.length, ...tagBytes];
  return Uint8List.fromList([0x0A, inner.length, ...inner]);
}

/// Real bundled MaxMind DB so `MmdbReader` validation runs on authentic data.
Uint8List _validGeoIpBytes() =>
    File('assets/geo/geoip.metadb').readAsBytesSync();

class _StubCore extends CoreController {
  @override
  Stream<CoreStatus> get status => const Stream.empty();
  @override
  bool get isRunning => false;
  @override
  Future<bool> start(StartRequest req) async => false;
  @override
  Future<void> stop() async {}
  @override
  Future<String?> validate(String configYaml) async => null;
  @override
  Future<String?> reload(String configYaml) async => null;
  @override
  Future<Map<String, Object?>> call(Map<String, Object?> request) async => const {};
  @override
  Future<ControllerEndpoint?> endpoint() async => null;
  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

    test('downloads, verifies SHA-256 & format, and atomically replaces both files', () async {
      final home = await Directory.systemTemp.createTemp('mimox-geodata-ok-');
      addTearDown(() => home.delete(recursive: true));

      final geositeBytes = _validGeoSiteBytes('CN');
      final geoipBytes = _validGeoIpBytes();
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
        await File('${home.path}${Platform.pathSeparator}GeoSite.dat').readAsBytes(),
        geositeBytes,
      );
      expect(
        await File('${home.path}${Platform.pathSeparator}geoip.metadb').readAsBytes(),
        geoipBytes,
      );
      // No leftover .part or .bak files after commit.
      expect(await File('${home.path}${Platform.pathSeparator}GeoSite.dat.part').exists(), isFalse);
      expect(await File('${home.path}${Platform.pathSeparator}GeoSite.dat.bak').exists(), isFalse);
    });

    test('rejects SHA-256 mismatch and preserves existing GeoSite.dat', () async {
      final home = await Directory.systemTemp.createTemp('mimox-geodata-bad-');
      addTearDown(() => home.delete(recursive: true));

      final existingFile = File('${home.path}${Platform.pathSeparator}GeoSite.dat');
      final original = _validGeoSiteBytes('OLD');
      await existingFile.writeAsBytes(original, flush: true);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        switch (req.uri.path) {
          case '/geosite.dat':
            req.response.add(_validGeoSiteBytes('CORRUPT'));
          case '/geosite.dat.sha256sum':
            req.response.write('${'a' * 64}  geosite.dat\n');
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });

      await expectLater(
        updateGeodata(home, baseUrl: Uri.parse('http://127.0.0.1:${server.port}/')),
        throwsA(isA<GeodataUpdateException>()),
      );

      expect(await existingFile.readAsBytes(), original);
      expect(await File('${existingFile.path}.part').exists(), isFalse);
    });

    test('refuses unverified downloads when .sha256sum returns HTTP 500 or 404', () async {
      final home = await Directory.systemTemp.createTemp('mimox-geodata-nosha-');
      addTearDown(() => home.delete(recursive: true));

      final originalSite = _validGeoSiteBytes('OLD');
      await File('${home.path}${Platform.pathSeparator}GeoSite.dat')
          .writeAsBytes(originalSite, flush: true);

      var shaStatus = 500;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        if (req.uri.path.endsWith('.sha256sum')) {
          req.response.statusCode = shaStatus;
        } else if (req.uri.path == '/geosite.dat') {
          req.response.add(_validGeoSiteBytes('NEW'));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      // HTTP 500 on checksum must fail even if requireChecksum is false.
      await expectLater(
        updateGeodata(
          home,
          baseUrl: Uri.parse('http://127.0.0.1:${server.port}/'),
          requireChecksum: false,
        ),
        throwsA(isA<GeodataUpdateException>()),
      );

      // HTTP 404 on checksum must fail when requireChecksum is true (default).
      shaStatus = 404;
      await expectLater(
        updateGeodata(
          home,
          baseUrl: Uri.parse('http://127.0.0.1:${server.port}/'),
        ),
        throwsA(isA<GeodataUpdateException>()),
      );

      expect(
        await File('${home.path}${Platform.pathSeparator}GeoSite.dat').readAsBytes(),
        originalSite,
      );
    });

    test('failure on second asset leaves BOTH original GeoSite.dat and geoip.metadb intact', () async {
      final home = await Directory.systemTemp.createTemp('mimox-geodata-atomic-');
      addTearDown(() => home.delete(recursive: true));

      final oldSite = _validGeoSiteBytes('OLD');
      final oldIp = _validGeoIpBytes();
      await File('${home.path}${Platform.pathSeparator}GeoSite.dat').writeAsBytes(oldSite, flush: true);
      await File('${home.path}${Platform.pathSeparator}geoip.metadb').writeAsBytes(oldIp, flush: true);

      final newSite = _validGeoSiteBytes('NEW');
      final newSiteSha = sha256.convert(newSite).toString();
      // Valid SHA-256, but NOT a valid MaxMind DB -> must fail format validation!
      final brokenIp = utf8.encode('<html>502 Bad Gateway</html>');
      final brokenIpSha = sha256.convert(brokenIp).toString();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        switch (req.uri.path) {
          case '/geosite.dat':
            req.response.add(newSite);
          case '/geosite.dat.sha256sum':
            req.response.write('$newSiteSha  geosite.dat\n');
          case '/geoip.metadb':
            req.response.add(brokenIp);
          case '/geoip.metadb.sha256sum':
            req.response.write('$brokenIpSha  geoip.metadb\n');
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });

      await expectLater(
        updateGeodata(home, baseUrl: Uri.parse('http://127.0.0.1:${server.port}/')),
        throwsA(isA<GeodataUpdateException>()),
      );

      // Neither file may be modified when the second file fails validation.
      expect(
        await File('${home.path}${Platform.pathSeparator}GeoSite.dat').readAsBytes(),
        oldSite,
      );
      expect(
        await File('${home.path}${Platform.pathSeparator}geoip.metadb').readAsBytes(),
        oldIp,
      );
    });
  });

  group('WebDavClient & backup security', () {
    test('enforces HTTPS for remote WebDAV by default and validates paths safely', () {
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
      // Remote plain HTTP rejected by default.
      expect(
        () => resolveWebDavFileUri(
          const WebDavConfig(url: 'http://dav.example.com/dav'),
        ),
        throwsA(isA<WebDavException>()),
      );
      // Remote plain HTTP allowed only with explicit opt-in.
      expect(
        resolveWebDavFileUri(
          const WebDavConfig(
            url: 'http://192.168.1.10:5244/dav',
            allowInsecureHttp: true,
          ),
        ).toString(),
        'http://192.168.1.10:5244/dav/MimoX/backup.mimoxbak',
      );
      // Non-http(s) scheme and path traversal rejected.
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

    test('settings.export excludes webdav.pass and import preserves local password', () async {
      SharedPreferences.setMockInitialValues({
        'webdav.url': 'https://dav.jianguoyun.com/dav/',
        'webdav.user': 'alice',
        'webdav.pass': 'super-secret-app-password',
        'run.mode': 'rule',
      });
      final settings = AppSettings(await SharedPreferences.getInstance());
      final exported = settings.export();
      expect(exported.containsKey('webdav.pass'), isFalse);
      expect(exported['webdav.url'], 'https://dav.jianguoyun.com/dav/');

      // Restoring a backup without webdav.pass keeps the local device password intact.
      await settings.import({'run.mode': 'global', 'webdav.pass': 'attacker-pass'});
      expect(settings.runMode, 'global');
      expect(settings.webdavPass, 'super-secret-app-password');
    });

    test('cloud restore (requireSealed: true) refuses plaintext ZIP backups', () async {
      final dir = await Directory.systemTemp.createTemp('mimox-sealed-');
      addTearDown(() => dir.delete(recursive: true));
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDb(NativeDatabase.memory());
      final state = await AppState.openForTest(
        db: db,
        core: _StubCore(),
        prefs: prefs,
        dataDir: dir,
      );
      // The host's last write and the session lock end before the folder goes.
      addTearDown(() {
        state.dispose();
        return state.closed;
      });

      final a = Archive()
        ..addFile(ArchiveFile.string('manifest.json', '{"app":"MimoX","format":1,"schema":6}'))
        ..addFile(ArchiveFile.string('db.json', '{"profiles":[],"nodes":[]}'))
        ..addFile(ArchiveFile.string('settings.json', '{}'));
      final plainZip = ZipEncoder().encode(a);

      // Local restore still reads plain ZIPs.
      final local = await state.readBackupBytes(plainZip);
      expect(local.manifest['app'], 'MimoX');

      // Cloud restore MUST refuse plain ZIPs.
      await expectLater(
        state.readBackupBytes(plainZip, requireSealed: true),
        throwsA(isA<BackupException>()),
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

      await WebDavClient.testConnection(cfg);

      await expectLater(
        WebDavClient.testConnection(
          WebDavConfig(url: base, username: 'alice', password: 'wrong'),
        ),
        throwsA(isA<WebDavException>()),
      );

      await expectLater(
        WebDavClient.download(cfg),
        throwsA(isA<WebDavException>()),
      );

      final payload = Uint8List.fromList(utf8.encode('MIMOXBK1-encrypted-blob'));
      await WebDavClient.upload(cfg, payload);
      expect(createdDirs, contains('/dav/MimoX/'));

      await WebDavClient.upload(cfg, payload);

      final got = await WebDavClient.download(cfg);
      expect(got, payload);
    });
  });

  group('Windows UrlSchemes.shouldRegister', () {
    const exe = r'C:\Program Files\MimoX\mimox.exe';

    test('preserves another Clash client registered in HKLM/HKCR', () {
      expect(
        UrlSchemes.shouldRegister(
          effectiveCommand: r'    (Default)    REG_SZ    "C:\Program Files\Clash Verge\clash-verge.exe" "%1"',
          exe: exe,
          overwriteOther: false,
        ),
        isFalse,
      );
    });

    test('claims clash:// when absent or updating a moved MimoX install', () {
      expect(
        UrlSchemes.shouldRegister(
          effectiveCommand: null,
          exe: exe,
          overwriteOther: false,
        ),
        isTrue,
      );
      expect(
        UrlSchemes.shouldRegister(
          effectiveCommand: r'    (Default)    REG_SZ    "D:\OldFolder\mimox.exe" "%1"',
          exe: exe,
          overwriteOther: false,
        ),
        isTrue,
      );
      expect(
        UrlSchemes.shouldRegister(
          effectiveCommand: r'    (Default)    REG_SZ    "C:\Program Files\MimoX\mimox.exe" "%1"',
          exe: exe,
          overwriteOther: false,
        ),
        isFalse,
      );
    });
  });
}
