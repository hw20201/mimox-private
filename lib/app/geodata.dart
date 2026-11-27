import 'dart:io';

import 'package:flutter/services.dart';

/// GEOSITE / GEOIP rules make mihomo download these on first parse; a failed
/// download is a fatal config error (common on networks that block GitHub).
/// Bundled copies from MetaCubeX/meta-rules-dat are installed once (SPEC §3.8).
const bundledGeodata = ['GeoSite.dat', 'geoip.metadb'];

Future<void> ensureGeodata(Directory home) async {
  await home.create(recursive: true);
  for (final name in bundledGeodata) {
    final f = File('${home.path}${Platform.pathSeparator}$name');
    if (await f.exists() && await f.length() > 0) continue;
    try {
      final data = await rootBundle.load('assets/geo/$name');
      final tmp = File('${f.path}.part');
      await tmp.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      await tmp.rename(f.path);
    } catch (_) {
      // mihomo still tries to download it itself
    }
  }
}
