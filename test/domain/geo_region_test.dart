import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/geo_region.dart';
import 'package:mimox/ui/earth/world_land.dart';

void main() {
  String? code(String name) => regionOf(name)?.code;

  test('flags, Chinese and English names, codes', () {
    expect(code('🇭🇰 香港 01'), 'HK');
    expect(code('🇬🇧 London'), 'GB');
    expect(code('美国洛杉矶 | 0.5x'), 'US');
    expect(code('日本 IPLC 02'), 'JP');
    expect(code('台湾 HiNet'), 'TW');
    expect(code('印尼雅加达'), 'ID');
    expect(code('印度孟买'), 'IN');
    expect(code('澳门 01'), 'MO');
    expect(code('Japan Tokyo 3'), 'JP');
    expect(code('Singapore-01'), 'SG');
    expect(code('HK-IPLC-02'), 'HK');
    expect(code('[JP]东京'), 'JP');
    expect(code('SG3'), 'SG');
    expect(code('US_LA'), 'US');
    expect(code('Premium UK 05'), 'GB');
    expect(code('港 02'), 'HK');
    expect(code('usv6'), 'US');
    expect(code('hk01'), 'HK');
    expect(code('jp-2 iplc'), 'JP');
    expect(code('sgv4'), 'SG');
    expect(code('us'), 'US');
    expect(code(' hk '), 'HK');
    expect(code('uk'), 'GB');
    expect(code('de'), 'DE');
  });

  test('no false hits', () {
    expect(code('NO.1 节点'), isNull);
    expect(code('no'), isNull);
    expect(code('for us'), isNull);
    expect(code('MyVPS'), isNull);
    expect(code('Houston'), isNull); // "us" inside a word
    expect(code('剩余流量：100G'), isNull);
    expect(code('Indiana'), isNull);
    expect(code('bonus2'), isNull);
    expect(code('in2'), isNull);
  });

  test('GeoIP fallback for IP-literal servers', () {
    String? geo(String ip) => ip.startsWith('2605:') ? 'US' : null;
    expect(regionFor('usv6x', server: '[2605:52c0:1:10bc::1]', geoip: geo)?.code, 'US');
    expect(regionFor('MyVPS', server: 'vps.example.com', geoip: geo), isNull);
  });

  test('home guess', () {
    expect(homeGuess('CN', Duration.zero).lon, closeTo(121.47, 0.01));
    expect(homeGuess(null, const Duration(hours: 8)).lon, 120);
  });

  test('land sample looks like a planet', () {
    final pts = landPoints();
    final n = pts.length ~/ 3;
    // Roughly 3 in 10 points of an even sphere grid are land.
    expect(n, greaterThan(1500));
    expect(n, lessThan(6000));
  });
}
