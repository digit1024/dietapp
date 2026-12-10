import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/data/repositories/tokens_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockApiClient extends Mock implements ApiClient {}

void main() {
  late MockApiClient client;
  late TokensRepository repository;

  Map<String, dynamic> tokenJson({
    int id = 1,
    String name = 'deploy',
    bool active = true,
  }) => {
    'id': id,
    'name': name,
    'token_prefix': 'pat_9f3a1b2c',
    'scopes': ['*'],
    'created_at': '2026-12-10T09:00:00',
    'last_used_at': null,
    'expires_at': null,
    'revoked_at': active ? null : '2026-12-10T10:00:00',
    'active': active,
  };

  setUpAll(() {
    registerFallbackValue(<String, dynamic>{});
    registerFallbackValue(0);
    registerFallbackValue('');
  });

  setUp(() {
    client = MockApiClient();
    repository = TokensRepository(client);
  });

  group('list', () {
    test('GETs /me/tokens with page and limit and maps the page', () async {
      when(
        () => client.getMap(
          '/api/v1/me/tokens',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => {
          'total': 2,
          'items': [
            tokenJson(id: 1, name: 'deploy'),
            tokenJson(id: 2, name: 'old', active: false),
          ],
          'pagination': {
            'page': 2,
            'limit': 25,
            'total': 60,
            'total_pages': 3,
            'has_next': true,
            'has_prev': true,
          },
        },
      );

      final page = await repository.list(page: 2, limit: 25);

      final params =
          verify(
                () => client.getMap(
                  '/api/v1/me/tokens',
                  queryParameters: captureAny(named: 'queryParameters'),
                ),
              ).captured.single
              as Map<String, dynamic>;
      expect(params, {'page': 2, 'limit': 25});

      expect(page.total, 2);
      expect(page.items, hasLength(2));
      expect(page.items.first.name, 'deploy');
      expect(page.items.last.active, isFalse);
      expect(page.pagination.totalPages, 3);
      expect(page.pagination.hasNext, isTrue);
    });

    test('defaults to page 1, limit 50', () async {
      when(
        () => client.getMap(
          '/api/v1/me/tokens',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => {'total': 0, 'items': <dynamic>[], 'pagination': {}},
      );

      await repository.list();

      final params =
          verify(
                () => client.getMap(
                  '/api/v1/me/tokens',
                  queryParameters: captureAny(named: 'queryParameters'),
                ),
              ).captured.single
              as Map<String, dynamic>;
      expect(params, {'page': 1, 'limit': 50});
    });
  });

  group('create', () {
    test(
      'POSTs name + current_password and keeps the one-time token',
      () async {
        when(
          () => client.postMap('/api/v1/me/tokens', body: any(named: 'body')),
        ).thenAnswer(
          (_) async => {...tokenJson(id: 9, name: 'ci'), 'token': 'pat_full'},
        );

        final created = await repository.create(
          name: 'ci',
          currentPassword: 'hunter2',
        );

        final body =
            verify(
                  () => client.postMap(
                    '/api/v1/me/tokens',
                    body: captureAny(named: 'body'),
                  ),
                ).captured.single
                as Map<String, dynamic>;
        expect(body, {'name': 'ci', 'current_password': 'hunter2'});

        expect(created.token, 'pat_full');
        expect(created.pat.id, 9);
        expect(created.pat.name, 'ci');
      },
    );

    test('surfaces a 403 bad_current_password with status and code', () async {
      when(() => client.postMap('/api/v1/me/tokens', body: any(named: 'body')))
          .thenThrow(
            ApiException(
              'Current password is incorrect',
              code: 'bad_current_password',
              statusCode: 403,
            ),
          );

      await expectLater(
        repository.create(name: 'ci', currentPassword: 'wrong'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.code, 'code', 'bad_current_password'),
        ),
      );
    });

    test('surfaces a 409 token_limit_exceeded with details.limit', () async {
      when(() => client.postMap('/api/v1/me/tokens', body: any(named: 'body')))
          .thenThrow(
            ApiException(
              'Token limit reached',
              code: 'token_limit_exceeded',
              statusCode: 409,
              details: {'limit': 25},
            ),
          );

      await expectLater(
        repository.create(name: 'ci', currentPassword: 'hunter2'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.code, 'code', 'token_limit_exceeded')
              .having((e) => e.details['limit'], 'limit', 25),
        ),
      );
    });
  });

  test('revoke DELETEs the token id path', () async {
    when(() => client.deleteForEmpty('/api/v1/me/tokens/7'))
        .thenAnswer((_) async {});

    await repository.revoke(7);

    verify(() => client.deleteForEmpty('/api/v1/me/tokens/7')).called(1);
  });

  test('revokeAll POSTs the revoke-all path and returns the count', () async {
    when(() => client.postMap('/api/v1/me/tokens/revoke-all'))
        .thenAnswer((_) async => {'revoked': 3});

    final revoked = await repository.revokeAll();

    expect(revoked, 3);
    verify(() => client.postMap('/api/v1/me/tokens/revoke-all')).called(1);
  });

  test('revokeAll tolerates a missing/null count as zero', () async {
    when(() => client.postMap('/api/v1/me/tokens/revoke-all'))
        .thenAnswer((_) async => {'revoked': null});

    expect(await repository.revokeAll(), 0);
  });

  test('revokeAll tolerates a wrong-typed count as zero', () async {
    when(() => client.postMap('/api/v1/me/tokens/revoke-all'))
        .thenAnswer((_) async => {'revoked': 'many'});

    expect(await repository.revokeAll(), 0);
  });

  test('propagates ApiException from list unchanged', () async {
    when(
      () => client.getMap(
        '/api/v1/me/tokens',
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenThrow(
      ApiException('Server error', code: 'internal_error', statusCode: 500),
    );

    await expectLater(
      repository.list(),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 500)
            .having((e) => e.message, 'message', 'Server error'),
      ),
    );
  });
}
