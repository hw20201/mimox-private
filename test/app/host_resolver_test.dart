import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/host_resolver.dart';
import 'package:mimox/domain/geo_region.dart';
import 'package:mimox/domain/ip_family.dart';

void main() {
  setUp(() => HostResolver.instance.resetForTest());
  tearDown(() => HostResolver.instance.resetForTest());

  test('HostResolver classifies IPv4, IPv6, dual-stack, filters Fake-IP, and caches', () async {
    var calls = 0;
    HostResolver.instance.lookupOverride = (host) async {
      calls++;
      return switch (host) {
        'v4.example.com' => (v4: ['1.2.3.4'], v6: <String>[]),
        'v6.example.com' => (v4: <String>[], v6: ['2605:52c0:1::1']),
        'dual.example.com' => (v4: ['198.18.0.5', '8.8.4.4'], v6: ['fc00::1', '2606:4700::1']),
        'fake.example.com' => (v4: ['198.18.0.10', '127.0.0.1'], v6: ['fc00::2', '::1']),
        _ => null,
      };
    };

    var notifications = 0;
    void onChange() => notifications++;
    HostResolver.instance.addListener(onChange);
    addTearDown(() => HostResolver.instance.removeListener(onChange));

    // Local hosts and IP literals are never queried.
    expect(HostResolver.instance.resolve('localhost'), isNull);
    expect(HostResolver.instance.resolve('router.local'), isNull);
    expect(HostResolver.instance.resolve('1.2.3.4'), isNull);
    expect(calls, 0);

    // Trigger deduplicated async lookups.
    HostResolver.instance.resolve('v4.example.com');
    HostResolver.instance.resolve('V4.EXAMPLE.COM');
    HostResolver.instance.resolve('v6.example.com');
    HostResolver.instance.resolve('dual.example.com');
    HostResolver.instance.resolve('fake.example.com');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(calls, 4);
    expect(notifications, 3); // fake-only resolves to empty so it does not spam notifications

    expect(HostResolver.instance.peek('v4.example.com')?.family, IpFamily.v4);
    expect(HostResolver.instance.peek('v4.example.com')?.primaryIp, '1.2.3.4');
    expect(HostResolver.instance.peek('v6.example.com')?.family, IpFamily.v6);
    expect(HostResolver.instance.peek('v6.example.com')?.primaryIp, '2605:52c0:1::1');

    // Fake-IPs (198.18.x.x and fc00::/7) are stripped; real IPs remain.
    final dual = HostResolver.instance.peek('dual.example.com')!;
    expect(dual.family, IpFamily.dual);
    expect(dual.v4, ['8.8.4.4']);
    expect(dual.v6, ['2606:4700::1']);

    // Pure Fake-IP / loopback stays IpFamily.domain.
    final fake = HostResolver.instance.peek('fake.example.com')!;
    expect(fake.family, IpFamily.domain);
    expect(fake.primaryIp, isNull);

    // Cached lookup does not trigger another fetch.
    HostResolver.instance.resolve('dual.example.com');
    expect(calls, 4);

    // Resolved real IP enables local GeoIP lookup for unnamed domain nodes.
    String? geo(String ip) => ip == '2605:52c0:1::1' ? 'US' : null;
    final resolvedIp = HostResolver.instance.peek('v6.example.com')!.primaryIp;
    expect(regionFor('MyVPS', server: resolvedIp, geoip: geo)?.code, 'US');
  });
}
