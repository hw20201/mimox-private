import 'package:flutter_test/flutter_test.dart';
import 'package:acra/domain/deep_link.dart';
import 'package:acra/domain/import_analyzer.dart';

void main() {
  group('parseDeepLink (SPEC F-IMP-7)', () {
    test('parses percent-encoded clash://install-config with name', () {
      final raw =
          'clash://install-config?url=${Uri.encodeQueryComponent('https://sub.example.com/api?token=abc&flag=clash')}&name=${Uri.encodeQueryComponent('我的机场')}';
      final parsed = parseDeepLink(raw);
      expect(parsed, isNotNull);
      expect(parsed!.text, 'https://sub.example.com/api?token=abc&flag=clash');
      expect(parsed.name, '我的机场');
    });

    test('preserves unencoded query params inside clash://install-config url', () {
      const raw =
          'clash://install-config?url=https://sub.example.com/api?token=abc&flag=clash&name=Airport';
      final parsed = parseDeepLink(raw);
      expect(parsed, isNotNull);
      expect(parsed!.text, 'https://sub.example.com/api?token=abc&flag=clash');
      expect(parsed.name, 'Airport');
    });

    test('parses mimox:// import links with url or text payload', () {
      final sub = parseDeepLink(
        'mimox://install-config?url=${Uri.encodeQueryComponent('https://example.com/sub.yaml')}&name=Demo',
      );
      expect(sub, isNotNull);
      expect(sub!.text, 'https://example.com/sub.yaml');
      expect(sub.name, 'Demo');

      const link = 'trojan://pw@a.example.com:443#HK';
      final node = parseDeepLink(
        'mimox://import?text=${Uri.encodeQueryComponent(link)}',
      );
      expect(node, isNotNull);
      expect(node!.text, link);
      expect(node.name, isNull);
    });

    test(
      'parses Acra scheme links and keeps the legacy MimoX scheme working',
      () {
        const payload = 'trojan://pw@a.example.com:443#HK';
        final fresh = parseDeepLink(
          'acra://import?text=${Uri.encodeQueryComponent(payload)}',
        );
        expect(fresh, isNotNull);
        expect(fresh!.text, payload);
        expect(isDeepLinkUrl('acra://import?text=x'), isTrue);
        expect(isDeepLinkUrl('mimox://import?text=x'), isTrue);
      },
    );

    test(
      'returns null for bare activation links and rejects unsafe schemes',
      () {
        expect(parseDeepLink('mimox://'), isNull);
        expect(parseDeepLink('mimox://open'), isNull);
        expect(
          parseDeepLink('clash://unknown?url=https://example.com/a'),
          isNull,
        );
        expect(
          parseDeepLink('clash://install-config?url=file:///C:/secret.txt'),
          isNull,
        );
        expect(parseDeepLink('mimox://import?url=javascript:alert(1)'), isNull);
        expect(parseDeepLink('mimox://import?text=file:///etc/passwd'), isNull);
      },
    );

    test('analyzeImport unwraps pasted deep links cleanly', () {
      final raw =
          'clash://install-config?url=${Uri.encodeQueryComponent('https://sub.example.com/api?token=SECRET123')}';
      final items = analyzeImport(raw);
      expect(items, hasLength(1));
      expect(items.single.kind, ImportKind.subscriptionUrl);
      expect(
        items.single.source,
        'https://sub.example.com/api?token=SECRET123',
      );
      expect(items.single.raw, isNot(contains('SECRET123')));
    });
  });
}
