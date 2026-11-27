import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/mmdb.dart';

void main() {
  test('geoip.metadb: IP → country (M3.3)', () {
    final db = MmdbReader(File('assets/geo/geoip.metadb').readAsBytesSync());
    expect(db.country('8.8.8.8'), 'US');
    expect(db.country('2605:52c0:1:10bc:9454:e8ff:fe04:606a'), 'US');
    expect(db.country('223.5.5.5'), 'CN');
    expect(db.country('1.0.16.1'), 'JP');
    expect(db.country('not an ip'), isNull);
  });
}
