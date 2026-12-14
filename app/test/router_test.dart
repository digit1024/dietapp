import 'package:dietapp/router.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('sanitizeFrom', () {
    test('preserves a valid local deep link and its query', () {
      expect(sanitizeFrom('/week?date=2026-12-09'), '/week?date=2026-12-09');
      expect(sanitizeFrom('/settings'), '/settings');
    });

    test('rejects external and protocol-relative URLs', () {
      expect(sanitizeFrom('https://evil.example/path'), '/today');
      expect(sanitizeFrom('//evil.example/path'), '/today');
      expect(sanitizeFrom('week'), '/today');
    });

    test('never bounces back into auth/gate surfaces', () {
      expect(sanitizeFrom('/login'), '/today');
      expect(sanitizeFrom('/login?next=/week'), '/today');
      expect(sanitizeFrom('/gate?from=/week'), '/today');
      expect(sanitizeFrom('/onboarding?edit=1'), '/today');
      expect(sanitizeFrom('/onboarding/nested'), '/today');
    });

    test('uses the caller fallback for null/empty input', () {
      expect(sanitizeFrom(null), '/today');
      expect(sanitizeFrom(''), '/today');
      expect(sanitizeFrom(null, fallback: '/settings'), '/settings');
    });
  });
}
