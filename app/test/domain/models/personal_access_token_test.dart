import 'package:dietapp/domain/models/personal_access_token.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PersonalAccessToken.fromJson', () {
    test('parses the full snake_case wire shape', () {
      final pat = PersonalAccessToken.fromJson({
        'id': 7,
        'name': 'deploy',
        'token_prefix': 'pat_9f3a1b2c',
        'scopes': ['*'],
        'created_at': '2026-12-10T09:00:00',
        'last_used_at': '2026-12-10T10:15:00',
        'expires_at': null,
        'revoked_at': null,
        'active': true,
      });

      expect(pat.id, 7);
      expect(pat.name, 'deploy');
      expect(pat.tokenPrefix, 'pat_9f3a1b2c');
      expect(pat.scopes, ['*']);
      expect(pat.createdAt, '2026-12-10T09:00:00');
      expect(pat.lastUsedAt, '2026-12-10T10:15:00');
      expect(pat.expiresAt, isNull);
      expect(pat.revokedAt, isNull);
      expect(pat.active, isTrue);
    });

    test('keeps genuinely optional timestamps nullable', () {
      final pat = PersonalAccessToken.fromJson({
        'id': 1,
        'name': 'never used',
        'token_prefix': 'pat_abc',
        'scopes': <dynamic>[],
        'created_at': '2026-12-10T09:00:00',
        'last_used_at': null,
        'expires_at': null,
        'revoked_at': null,
        'active': true,
      });

      expect(pat.lastUsedAt, isNull);
      expect(pat.expiresAt, isNull);
      expect(pat.revokedAt, isNull);
    });

    test('a revoked row is inactive and keeps its revoked_at', () {
      final pat = PersonalAccessToken.fromJson({
        'id': 2,
        'name': 'old',
        'token_prefix': 'pat_old',
        'scopes': ['*'],
        'created_at': '2026-12-01T09:00:00',
        'last_used_at': null,
        'expires_at': null,
        'revoked_at': '2026-12-02T09:00:00',
        'active': false,
      });

      expect(pat.active, isFalse);
      expect(pat.revokedAt, '2026-12-02T09:00:00');
    });

    test('missing keys degrade to safe defaults', () {
      final pat = PersonalAccessToken.fromJson(const {});

      expect(pat.id, 0);
      expect(pat.name, '');
      expect(pat.tokenPrefix, '');
      expect(pat.scopes, isEmpty);
      expect(pat.createdAt, isNull);
      expect(pat.lastUsedAt, isNull);
      expect(pat.expiresAt, isNull);
      expect(pat.revokedAt, isNull);
      // Revoked/inactive is the safe default for an unknown row.
      expect(pat.active, isFalse);
    });

    test('nulls degrade to safe defaults', () {
      final pat = PersonalAccessToken.fromJson({
        'id': null,
        'name': null,
        'token_prefix': null,
        'scopes': null,
        'created_at': null,
        'last_used_at': null,
        'expires_at': null,
        'revoked_at': null,
        'active': null,
      });

      expect(pat.id, 0);
      expect(pat.name, '');
      expect(pat.tokenPrefix, '');
      expect(pat.scopes, isEmpty);
      expect(pat.active, isFalse);
    });

    test('wrong types degrade instead of throwing', () {
      final pat = PersonalAccessToken.fromJson({
        'id': 'not-an-int',
        'name': 42,
        'token_prefix': 99,
        'scopes': 'not-a-list',
        'created_at': 1700000000,
        'last_used_at': false,
        'expires_at': <String>[],
        'revoked_at': {'nested': true},
        'active': 'yes',
      });

      // Numeric fields fall back; scalar fields stringify; a non-list scopes
      // value becomes an empty list; only a literal `true` is active.
      expect(pat.id, 0);
      expect(pat.name, '42');
      expect(pat.tokenPrefix, '99');
      expect(pat.scopes, isEmpty);
      expect(pat.createdAt, '1700000000');
      expect(pat.lastUsedAt, 'false');
      expect(pat.expiresAt, '[]');
      expect(pat.revokedAt, '{nested: true}');
      expect(pat.active, isFalse);
    });

    test('scopes is a string list even when items are not strings', () {
      final pat = PersonalAccessToken.fromJson({
        'id': 1,
        'name': 'scoped',
        'token_prefix': 'pat_x',
        'scopes': ['*', 7, null],
        'active': true,
      });

      expect(pat.scopes, ['*', '7', 'null']);
    });
  });

  group('TokenPagination.fromJson', () {
    test('maps total_pages/has_next/has_prev', () {
      final page = TokenPagination.fromJson({
        'page': 2,
        'limit': 25,
        'total': 60,
        'total_pages': 3,
        'has_next': true,
        'has_prev': true,
      });

      expect(page.page, 2);
      expect(page.limit, 25);
      expect(page.total, 60);
      expect(page.totalPages, 3);
      expect(page.hasNext, isTrue);
      expect(page.hasPrev, isTrue);
    });

    test('missing and wrong-typed fields degrade to safe defaults', () {
      final page = TokenPagination.fromJson({
        'page': 'two',
        'limit': null,
        'total': [],
        'total_pages': 'three',
        'has_next': 'yes',
        'has_prev': 1,
      });

      expect(page.page, 1);
      expect(page.limit, 50);
      expect(page.total, 0);
      expect(page.totalPages, 0);
      expect(page.hasNext, isFalse);
      expect(page.hasPrev, isFalse);
    });
  });

  group('PersonalAccessTokenPage.fromJson', () {
    test('maps total, items and pagination', () {
      final page = PersonalAccessTokenPage.fromJson({
        'total': 2,
        'items': [
          {
            'id': 1,
            'name': 'a',
            'token_prefix': 'pat_a',
            'scopes': ['*'],
            'active': true,
          },
          {
            'id': 2,
            'name': 'b',
            'token_prefix': 'pat_b',
            'scopes': ['*'],
            'revoked_at': '2026-12-02T09:00:00',
            'active': false,
          },
        ],
        'pagination': {
          'page': 1,
          'limit': 50,
          'total': 2,
          'total_pages': 1,
          'has_next': false,
          'has_prev': false,
        },
      });

      expect(page.total, 2);
      expect(page.items, hasLength(2));
      expect(page.items.first.name, 'a');
      expect(page.items.last.active, isFalse);
      expect(page.pagination.totalPages, 1);
      expect(page.pagination.hasNext, isFalse);
    });

    test('missing/mis-typed items and pagination degrade safely', () {
      final page = PersonalAccessTokenPage.fromJson({
        'items': 'not-a-list',
        'pagination': 'not-a-map',
      });

      expect(page.items, isEmpty);
      expect(page.total, 0);
      expect(page.pagination.page, 1);
      expect(page.pagination.limit, 50);
    });

    test(
      'non-map item entries are skipped and total defaults to item count',
      () {
        final page = PersonalAccessTokenPage.fromJson({
          'items': [
            {'id': 1, 'name': 'a', 'token_prefix': 'pat_a', 'active': true},
            'garbage',
            null,
          ],
        });

        expect(page.items, hasLength(1));
        expect(page.total, 1);
      },
    );
  });

  group('PersonalAccessTokenCreated.fromJson', () {
    test('keeps the one-time plaintext token alongside the metadata', () {
      final created = PersonalAccessTokenCreated.fromJson({
        'id': 5,
        'name': 'ci',
        'token_prefix': 'pat_1234',
        'scopes': ['*'],
        'created_at': '2026-12-10T09:00:00',
        'last_used_at': null,
        'expires_at': null,
        'revoked_at': null,
        'active': true,
        'token': 'pat_1234fullsecret',
      });

      expect(created.token, 'pat_1234fullsecret');
      expect(created.pat.id, 5);
      expect(created.pat.tokenPrefix, 'pat_1234');
      expect(created.pat.active, isTrue);
    });

    test('a missing token degrades to an empty string', () {
      final created = PersonalAccessTokenCreated.fromJson({
        'id': 5,
        'name': 'ci',
        'token_prefix': 'pat_1234',
        'active': true,
      });

      expect(created.token, '');
    });
  });
}
