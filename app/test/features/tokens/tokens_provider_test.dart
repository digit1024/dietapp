import 'dart:convert';
import 'dart:typed_data';

import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/data/repositories/tokens_repository.dart';
import 'package:dietapp/domain/models/personal_access_token.dart';
import 'package:dietapp/features/tokens/tokens_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/tokens_fakes.dart';

/// A Dio adapter that answers one canned response without touching the network.
class _CannedAdapter implements HttpClientAdapter {
  _CannedAdapter(this.statusCode, this.body);

  final int statusCode;
  final Object? body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );

  @override
  void close({bool force = false}) {}
}

PersonalAccessTokenCreated created({String token = 'pat_full'}) =>
    PersonalAccessTokenCreated(
      token: token,
      pat: tokenFixture(id: 9, name: 'ci'),
    );

void main() {
  ProviderContainer buildContainer(FakeTokensRepository repository) {
    final container = ProviderContainer(
      overrides: [tokensRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(container.dispose);
    return container;
  }

  group('TokensPage', () {
    test('ignores out-of-range and same-page values', () {
      final container = buildContainer(FakeTokensRepository());
      final page = container.read(tokensPageProvider.notifier);

      page.setPage(0);
      expect(container.read(tokensPageProvider), 1);
      page.setPage(1);
      expect(container.read(tokensPageProvider), 1);
      page.setPage(3);
      expect(container.read(tokensPageProvider), 3);
      page.reset();
      expect(container.read(tokensPageProvider), 1);
    });

    test(
      'is autoDispose, so a stale page cannot survive a user switch',
      () async {
        final container = buildContainer(FakeTokensRepository());
        final sub = container.listen(tokensPageProvider, (_, _) {});
        container.read(tokensPageProvider.notifier).setPage(3);
        expect(container.read(tokensPageProvider), 3);

        // Closing the screen drops the last listener; the next open (e.g. after
        // logout → login as another user) must rebuild from page 1.
        sub.close();
        await pumpEventQueue();

        final reopened = container.listen(tokensPageProvider, (_, _) {});
        addTearDown(reopened.close);
        expect(container.read(tokensPageProvider), 1);
      },
    );
  });

  group('TokensActions.create', () {
    test('returns the created token and invalidates the list', () async {
      final repository = FakeTokensRepository(
        tokens: [tokenFixture()],
        createResult: created(),
      );
      final container = buildContainer(repository);
      final sub = container.listen(tokensListProvider(1), (_, _) {});
      addTearDown(sub.close);
      await container.read(tokensListProvider(1).future);
      final before = repository.listCalls;

      final result = await container
          .read(tokensActionsProvider.notifier)
          .create(name: 'ci', currentPassword: 'hunter2');
      await pumpEventQueue();

      expect(result, isNotNull);
      expect(result!.token, 'pat_full');
      expect(repository.createCalls.single.name, 'ci');
      expect(repository.createCalls.single.password, 'hunter2');
      // The list was invalidated, so the watched page refetched.
      expect(repository.listCalls, greaterThan(before));
      expect(container.read(tokensActionsProvider).error, isNull);
      // The plaintext is handed to the caller; the action state never keeps it.
      expect(container.read(tokensActionsProvider).errorCode, isNull);
    });

    test('resets to page 1 after a successful create', () async {
      final repository = FakeTokensRepository(createResult: created());
      final container = buildContainer(repository);
      container.read(tokensPageProvider.notifier).setPage(4);

      await container
          .read(tokensActionsProvider.notifier)
          .create(name: 'ci', currentPassword: 'hunter2');

      expect(container.read(tokensPageProvider), 1);
    });

    test(
      '403 bad_current_password is an inline error, not a sign-out',
      () async {
        final repository = FakeTokensRepository()
          ..createError = ApiException(
            'Current password is incorrect',
            code: 'bad_current_password',
            statusCode: 403,
          );
        final container = buildContainer(repository);

        final result = await container
            .read(tokensActionsProvider.notifier)
            .create(name: 'ci', currentPassword: 'wrong');

        expect(result, isNull);
        final state = container.read(tokensActionsProvider);
        expect(state.errorCode, 'bad_current_password');
        expect(state.error, 'Current password is incorrect');
      },
    );

    test('bare 403 maps to bad_current_password without a code', () async {
      final repository = FakeTokensRepository()
        ..createError = ApiException('Forbidden', statusCode: 403);
      final container = buildContainer(repository);

      await container
          .read(tokensActionsProvider.notifier)
          .create(name: 'ci', currentPassword: 'wrong');

      final state = container.read(tokensActionsProvider);
      expect(state.errorCode, 'bad_current_password');
      expect(state.error, 'Current password is incorrect');
    });

    test(
      '409 token_limit_exceeded is friendly and carries the limit',
      () async {
        final repository = FakeTokensRepository()
          ..createError = ApiException(
            'Limit',
            code: 'token_limit_exceeded',
            statusCode: 409,
            details: {'limit': 25},
          );
        final container = buildContainer(repository);

        await container
            .read(tokensActionsProvider.notifier)
            .create(name: 'ci', currentPassword: 'hunter2');

        final state = container.read(tokensActionsProvider);
        expect(state.errorCode, 'token_limit_exceeded');
        expect(state.limit, 25);
        expect(
          state.error,
          'Token limit reached (25). Revoke one to make room.',
        );
      },
    );

    test('409 without a limit still explains the cap', () async {
      final repository = FakeTokensRepository()
        ..createError = ApiException(
          'Limit',
          code: 'token_limit_exceeded',
          statusCode: 409,
        );
      final container = buildContainer(repository);

      await container
          .read(tokensActionsProvider.notifier)
          .create(name: 'ci', currentPassword: 'hunter2');

      expect(
        container.read(tokensActionsProvider).error,
        'Token limit reached — revoke one to make room.',
      );
    });

    test('429 rate_limited asks the user to retry', () async {
      final repository = FakeTokensRepository()
        ..createError = ApiException(
          'Too many',
          code: 'rate_limited',
          statusCode: 429,
        );
      final container = buildContainer(repository);

      await container
          .read(tokensActionsProvider.notifier)
          .create(name: 'ci', currentPassword: 'hunter2');

      expect(
        container.read(tokensActionsProvider).error,
        'Too many attempts — retry later.',
      );
    });

    test('422 validation keeps the server message', () async {
      final repository = FakeTokensRepository()
        ..createError = ApiException(
          'Name is required',
          code: 'validation_error',
          statusCode: 422,
        );
      final container = buildContainer(repository);

      await container
          .read(tokensActionsProvider.notifier)
          .create(name: '', currentPassword: 'hunter2');

      expect(container.read(tokensActionsProvider).error, 'Name is required');
    });
  });

  group('TokensActions.revoke', () {
    test('revokes, invalidates the list and returns true', () async {
      final repository = FakeTokensRepository(tokens: [tokenFixture()]);
      final container = buildContainer(repository);
      final sub = container.listen(tokensListProvider(1), (_, _) {});
      addTearDown(sub.close);
      await container.read(tokensListProvider(1).future);
      final before = repository.listCalls;

      final ok = await container.read(tokensActionsProvider.notifier).revoke(1);
      await pumpEventQueue();

      expect(ok, isTrue);
      expect(repository.revokeCalls, [1]);
      expect(repository.listCalls, greaterThan(before));
      expect(container.read(tokensActionsProvider).error, isNull);
    });

    test('a failure returns false and surfaces the message', () async {
      final repository = FakeTokensRepository()
        ..revokeError = ApiException(
          'Token not found',
          code: 'not_found',
          statusCode: 404,
        );
      final container = buildContainer(repository);

      final ok = await container.read(tokensActionsProvider.notifier).revoke(9);

      expect(ok, isFalse);
      expect(container.read(tokensActionsProvider).error, 'Token not found');
      expect(container.read(tokensActionsProvider).errorCode, 'not_found');
    });
  });

  group('TokensActions.revokeAll', () {
    test('returns the count, invalidates and returns to page 1', () async {
      final repository = FakeTokensRepository(tokens: [tokenFixture()])
        ..revokeAllResult = 2;
      final container = buildContainer(repository);
      final sub = container.listen(tokensListProvider(1), (_, _) {});
      addTearDown(sub.close);
      await container.read(tokensListProvider(1).future);
      final before = repository.listCalls;
      container.read(tokensPageProvider.notifier).setPage(3);

      final revoked = await container
          .read(tokensActionsProvider.notifier)
          .revokeAll();
      await pumpEventQueue();

      expect(revoked, 2);
      expect(repository.revokeAllCalls, 1);
      expect(repository.listCalls, greaterThan(before));
      expect(container.read(tokensPageProvider), 1);
    });

    test('a failure returns null and carries the message', () async {
      final repository = FakeTokensRepository()
        ..revokeAllError = ApiException(
          'Cannot reach the server (network or URL)',
        );
      final container = buildContainer(repository);

      final revoked = await container
          .read(tokensActionsProvider.notifier)
          .revokeAll();

      expect(revoked, isNull);
      expect(
        container.read(tokensActionsProvider).error,
        'Cannot reach the server (network or URL)',
      );
    });
  });

  test(
    'a 401 from a create follows the existing sign-out interceptor',
    () async {
      final storage = MemoryAuthStorage(
        baseUrl: 'http://test.local',
        token: 'stored-token',
      );
      const session = AuthState(
        baseUrl: 'http://test.local',
        token: 'stored-token',
        username: 'alice',
        role: 'user',
      );
      final container = ProviderContainer(
        overrides: [
          authStorageProvider.overrideWithValue(storage),
          authStateProvider.overrideWith(() => AuthNotifier(session)),
        ],
      );
      addTearDown(container.dispose);

      // Use the real, session-bound Dio and only swap the transport for a
      // canned 401 (the interceptor is what signs out, not the actions class).
      final dio = container.read(dioProvider);
      dio.httpClientAdapter = _CannedAdapter(401, {
        'error': {
          'code': 'unauthorized',
          'message': 'Session expired',
          'details': <String, dynamic>{},
        },
      });

      final result = await container
          .read(tokensActionsProvider.notifier)
          .create(name: 'ci', currentPassword: 'hunter2');
      await pumpEventQueue();

      expect(result, isNull);
      expect(container.read(authStateProvider).isAuthenticated, isFalse);
      expect(container.read(sessionNoticeProvider), 'Session expired');
      expect(await storage.getToken(), isNull);
    },
  );

  test(
    'a Dio-level 403 bad_current_password leaves the session intact',
    () async {
      final storage = MemoryAuthStorage(
        baseUrl: 'http://test.local',
        token: 'stored-token',
      );
      const session = AuthState(
        baseUrl: 'http://test.local',
        token: 'stored-token',
        username: 'alice',
        role: 'user',
      );
      final container = ProviderContainer(
        overrides: [
          authStorageProvider.overrideWithValue(storage),
          authStateProvider.overrideWith(() => AuthNotifier(session)),
        ],
      );
      addTearDown(container.dispose);

      // A real 403 from the server (wrong current password on mint) must not
      // trip the 401 sign-out path in the session-bound Dio interceptor.
      final dio = container.read(dioProvider);
      dio.httpClientAdapter = _CannedAdapter(403, {
        'error': {
          'code': 'bad_current_password',
          'message': 'Current password is incorrect',
          'details': <String, dynamic>{},
        },
      });

      final result = await container
          .read(tokensActionsProvider.notifier)
          .create(name: 'ci', currentPassword: 'wrong');
      await pumpEventQueue();

      expect(result, isNull);
      expect(
        container.read(tokensActionsProvider).errorCode,
        'bad_current_password',
      );
      expect(container.read(authStateProvider).isAuthenticated, isTrue);
      expect(container.read(sessionNoticeProvider), isNull);
      expect(await storage.getToken(), 'stored-token');
    },
  );
}
