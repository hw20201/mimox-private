import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/ip_family.dart';

void main() {
  test('IPv4 / IPv6 labels (M3.2 R5)', () {
    expect(ipFamilyOf({'server': '1.2.3.4'}), IpFamily.v4);
    expect(ipFamilyOf({'server': '2001:db8::1'}), IpFamily.v6);
    expect(ipFamilyOf({'server': '[2001:db8::1]'}), IpFamily.v6);
    expect(ipFamilyOf({'server': 'hk.example.com'}), IpFamily.domain);
    expect(ipFamilyOf({'server': 'hk.example.com', 'ip-version': 'ipv6'}), IpFamily.v6);
    expect(ipFamilyOf({'server': '1.2.3.4', 'ip-version': 'dual'}), IpFamily.dual);
    expect(ipFamilyOf({}), isNull);
  });
}
