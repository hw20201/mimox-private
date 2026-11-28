import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/domain/borrow.dart';
import 'package:mimox/domain/generator.dart';
import 'package:mimox/domain/member_ref.dart';

/// A lender like the user's subscription: every group lists all airport
/// nodes, and the domestic ones put DIRECT first on purpose.
void main() {
  GenGroup g(String name, List<MemberRef> m) => GenGroup(name: name, spec: const {'type': 'select'}, members: m);
  const air = [NodeRef(1), NodeRef(2)];
  final lender = LenderSkeleton(
    groups: [
      g('手动切换', [const BuiltinRef('DIRECT'), ...air]),
      g('国内网站', [const BuiltinRef('DIRECT'), const GroupRef('手动切换'), ...air]),
      g('聊天软件', [const GroupRef('手动切换'), const BuiltinRef('DIRECT'), ...air]),
      g('漏网之鱼', [const GroupRef('手动切换'), const BuiltinRef('DIRECT'), ...air]),
    ],
    rules: const ['GEOIP,CN,国内网站', 'MATCH,漏网之鱼'],
  );

  test('a lender default of DIRECT stays the default when following the main group', () {
    final out = borrow(lender, const [], const {});
    final by = {for (final x in out.groups) x.name: x.members};
    expect(mainGroupOf(lender), '漏网之鱼');
    expect(out.effective['国内网站'], BorrowMode.followMain);
    // Domestic traffic (WeChat and the like) stays direct; the main group
    // is the next choice.
    expect(by['国内网站']!.first, const BuiltinRef('DIRECT'));
    expect(by['国内网站']![1], const GroupRef('漏网之鱼'));
    // A group whose default was a proxy follows the main group first.
    expect(by['聊天软件']!.first, const GroupRef('漏网之鱼'));
    expect(by['聊天软件'], contains(const BuiltinRef('DIRECT')));
  });
}
