import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'updater.dart';
import 'version.dart';

int _cacheInt(Object? value) => value is num ? value.toInt() : 0;

/// On-demand size and safe-to-delete counts for the Android update cache.
class AndroidUpdateCacheInfo {
  const AndroidUpdateCacheInfo({
    required this.totalBytes,
    required this.totalFiles,
    required this.removableBytes,
    required this.removableFiles,
    required this.newerFiles,
    required this.unknownFiles,
  });

  factory AndroidUpdateCacheInfo.fromMap(Map<String, Object?> map) =>
      AndroidUpdateCacheInfo(
        totalBytes: _cacheInt(map['totalBytes']),
        totalFiles: _cacheInt(map['totalFiles']),
        removableBytes: _cacheInt(map['removableBytes']),
        removableFiles: _cacheInt(map['removableFiles']),
        newerFiles: _cacheInt(map['newerFiles']),
        unknownFiles: _cacheInt(map['unknownFiles']),
      );

  final int totalBytes, totalFiles, removableBytes, removableFiles;
  final int newerFiles, unknownFiles;
}

class AndroidUpdateCacheClearResult {
  const AndroidUpdateCacheClearResult({
    required this.deletedFiles,
    required this.deletedBytes,
    required this.failedFiles,
    required this.remainingBytes,
  });

  factory AndroidUpdateCacheClearResult.fromMap(Map<String, Object?> map) =>
      AndroidUpdateCacheClearResult(
        deletedFiles: _cacheInt(map['deletedFiles']),
        deletedBytes: _cacheInt(map['deletedBytes']),
        failedFiles: _cacheInt(map['failedFiles']),
        remainingBytes: _cacheInt(map['remainingBytes']),
      );

  final int deletedFiles, deletedBytes, failedFiles, remainingBytes;
}

/// State of the in-app update (both platforms): checks GitHub on connect (at
/// most every few hours, unless switched off) and from Settings, asks the
/// user, downloads, then hands over to the installer (Android) or replaces
/// the app folder and restarts (Windows).
class UpdateController extends ChangeNotifier {
  UpdateController(this._p);
  final SharedPreferences _p;

  static const _channel = MethodChannel('mimox/core');

  static const bool releaseChecksAvailable = false;

  static bool get supported => Platform.isAndroid || Platform.isWindows;

  bool get checkOnConnect => _p.getBool('update.onConnect') ?? true;
  set checkOnConnect(bool v) {
    _p.setBool('update.onConnect', v);
    notifyListeners();
  }

  /// A version the user chose to skip (no prompt on connect for it).
  String? get skipped => _p.getString('update.skip');

  DateTime? get lastChecked {
    final ms = _p.getInt('update.lastCheck');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Release? latest;
  bool checking = false;
  String? error;

  /// 0..1 while downloading.
  double? progress;

  bool get hasUpdate =>
      latest != null && compareVersions(latest!.version, appVersion) > 0;

  /// Prompts for the UI ("a newer version is out").
  final _prompts = StreamController<Release>.broadcast();
  Stream<Release> get prompts => _prompts.stream;

  /// Checks now. Returns the newer release, or null when up to date.
  Future<Release?> check({int? proxyPort}) async {
    if (!releaseChecksAvailable) {
      error = 'Acra updates are delivered from GitHub Actions artifacts; no public Release feed is configured';
      notifyListeners();
      return null;
    }
    if (checking) return null;
    checking = true;
    error = null;
    notifyListeners();
    try {
      latest = await fetchLatest(proxyPort: proxyPort);
      await _p.setInt(
        'update.lastCheck',
        DateTime.now().millisecondsSinceEpoch,
      );
      return hasUpdate ? latest : null;
    } catch (e) {
      error = '$e';
      return null;
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  /// After connecting: at most every 6 hours, through the core's local port;
  /// prompts unless the user skipped that version.
  Future<void> checkAfterConnect(int proxyPort) async {
    if (!releaseChecksAvailable || !supported || !checkOnConnect) return;
    final last = lastChecked;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(hours: 6)) {
      if (hasUpdate && latest!.version != skipped) _prompts.add(latest!);
      return;
    }
    final r = await check(proxyPort: proxyPort);
    if (r != null && r.version != skipped) _prompts.add(r);
  }

  Future<void> skip(String version) async {
    await _p.setString('update.skip', version);
    notifyListeners();
  }

  /// Reads Android update-cache information without scanning outside the app cache.
  Future<AndroidUpdateCacheInfo> readAndroidUpdateCache() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Android update cache only');
    }
    final map = await _channel.invokeMapMethod<String, Object?>(
      'updateCacheInfo',
    );
    if (map == null) throw StateError('Android returned no update-cache info');
    return AndroidUpdateCacheInfo.fromMap(map);
  }

  /// Removes only recognized Acra APKs at or below the installed version.
  Future<AndroidUpdateCacheClearResult> clearAndroidUpdateCache() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Android update cache only');
    }
    final map = await _channel.invokeMapMethod<String, Object?>(
      'cleanUpdateCache',
    );
    if (map == null) {
      throw StateError('Android returned no update-cache result');
    }
    return AndroidUpdateCacheClearResult.fromMap(map);
  }

  /// Downloads and installs [r]. Returns an error to show, or null. On
  /// Windows the caller quits the app afterwards ([quitForUpdate]).
  Future<String?> install(
    Release r, {
    int? proxyPort,
    Future<void> Function()? quitForUpdate,
  }) async {
    String? abi;
    if (Platform.isAndroid) {
      abi = await _channel.invokeMethod<String>('abi');
      abi ??= switch (Abi.current()) {
        Abi.androidArm64 => 'arm64-v8a',
        Abi.androidArm => 'armeabi-v7a',
        Abi.androidX64 => 'x86_64',
        _ => null,
      };
    }
    final asset = assetFor(r, android: Platform.isAndroid, abi: abi);
    if (asset == null) return 'no package for this device in ${r.tag}';
    progress = 0;
    notifyListeners();
    try {
      final dir = Directory(
        '${(await getTemporaryDirectory()).path}${Platform.pathSeparator}updates',
      );
      final f = await download(
        asset,
        dir,
        proxyPort: proxyPort,
        onProgress: (got, total) {
          progress = total > 0 ? got / total : null;
          notifyListeners();
        },
      );
      if (Platform.isAndroid) {
        final res = await _channel.invokeMethod<String>('installApk', {
          'path': f.path,
        });
        return res == 'permission' ? 'permission' : res;
      }
      final err = await startWindowsUpdate(f);
      if (err != null) return err;
      await quitForUpdate?.call();
      return null;
    } catch (e) {
      return '$e';
    } finally {
      progress = null;
      notifyListeners();
    }
  }
}
