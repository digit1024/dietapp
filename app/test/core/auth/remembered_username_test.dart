import 'package:dietapp/config.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/auth_storage.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/data/repositories/auth_repository.dart';
import 'package:dietapp/features/login/login_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';

/// Remembered-username behaviour (docs/REGISTRATION_FLOWS.md §2.2):
/// per-server, survives sign-out and a restart, cleared by `clearAll`, and only
/// written after the server confirmed the credentials.
void main() {
  const serverA = 'http://a.test:8000';
  const serverB = 'http://b.test:8000';

  group('MemoryAuthStorage', () {
    test('stores the username per server URL', () async {
      final storage = MemoryAuthStorage(baseUrl: serverA);

      await storage.saveRememberedUsername(serverA, 'alice');
      await storage.saveRememberedUsername(serverB, 'bob');

      expect(storage.getRememberedUsername(serverA), 'alice');
      expect(storage.getRememberedUsername(serverB), 'bob');
      expect(storage.getRememberedUsername('http://c.test:8000'), isNull);
    });

    test('normalizes a trailing slash to the same key', () async {
      final storage = MemoryAuthStorage();

      await storage.saveRememberedUsername('$serverA/', 'alice');

      expect(storage.getRememberedUsername(serverA), 'alice');
      expect(storage.getRememberedUsername('$serverA//'), 'alice');
    });

    test('an empty username is ignored, not stored', () async {
      final storage = MemoryAuthStorage();
      await storage.saveRememberedUsername(serverA, 'alice');

      await storage.saveRememberedUsername(serverA, '   ');

      expect(storage.getRememberedUsername(serverA), isNull);
    });

    test('clearAll forgets the username', () async {
      final storage = MemoryAuthStorage();
      await storage.saveRememberedUsername(serverA, 'alice');

      await storage.clearAll();

      expect(storage.getRememberedUsername(serverA), isNull);
    });
  });

  group('AuthStorage (shared_preferences)', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('stores the username per server URL', () async {
      final storage = await AuthStorage.create();

      await storage.saveRememberedUsername(serverA, 'alice');
      await storage.saveRememberedUsername(serverB, 'bob');

      expect(storage.getRememberedUsername(serverA), 'alice');
      expect(storage.getRememberedUsername(serverB), 'bob');
      expect(storage.getRememberedUsername('http://c.test:8000'), isNull);
    });

    test('survives storage recreation (an app restart)', () async {
      final first = await AuthStorage.create();
      await first.saveRememberedUsername(serverA, 'alice');

      // A restart builds a new AuthStorage over the same preferences.
      final second = await AuthStorage.create();

      expect(second.getRememberedUsername(serverA), 'alice');
    });

    test('a username survives sign-out of the token store', () async {
      final storage = await AuthStorage.create();
      await storage.saveRememberedUsername(serverA, 'alice');
      await storage.saveToken('jwt');

      await storage.clearToken();

      expect(await storage.getToken(), isNull);
      expect(storage.getRememberedUsername(serverA), 'alice');
    });

    test('clearAll clears the username, token and server', () async {
      final storage = await AuthStorage.create();
      await storage.saveRememberedUsername(serverA, 'alice');
      await storage.saveToken('jwt');
      await storage.saveBaseUrl(serverA);

      await storage.clearAll();

      expect(storage.getRememberedUsername(serverA), isNull);
      expect(await storage.getToken(), isNull);
      expect(storage.getBaseUrl(), isNot(serverA));
    });

    test('a corrupt stored value degrades to nothing remembered', () async {
      SharedPreferences.setMockInitialValues({
        AppConfig.kUsernames: 'not-json{',
      });
      final storage = await AuthStorage.create();

      expect(storage.getRememberedUsername(serverA), isNull);

      // ... and the store still works afterwards.
      await storage.saveRememberedUsername(serverA, 'alice');
      expect(storage.getRememberedUsername(serverA), 'alice');
    });

    test('the trailing slash does not create a second entry', () async {
      final storage = await AuthStorage.create();

      await storage.saveRememberedUsername('$serverA/', 'alice');

      expect(storage.getRememberedUsername(serverA), 'alice');
    });
  });

  group('AuthNotifier', () {
    ProviderContainer buildContainer({
      required MemoryAuthStorage storage,
      AuthState? initial,
      MockAuthRepository? repository,
    }) {
      final container = ProviderContainer(
        overrides: [
          authStorageProvider.overrideWithValue(storage),
          authStateProvider.overrideWith(
            () => AuthNotifier(initial ?? const AuthState(baseUrl: serverA)),
          ),
          if (repository != null)
            authRepositoryProvider.overrideWithValue(repository),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('sign-out keeps the remembered username', () async {
      final storage = MemoryAuthStorage(baseUrl: serverA, token: 'jwt');
      await storage.saveRememberedUsername(serverA, 'alice');
      final container = buildContainer(
        storage: storage,
        initial: const AuthState(
          baseUrl: serverA,
          token: 'jwt',
          username: 'alice',
          role: 'admin',
          rememberedUsername: 'alice',
        ),
      );

      await container.read(authStateProvider.notifier).signOut();

      final state = container.read(authStateProvider);
      expect(state.token, isNull);
      expect(state.username, isEmpty);
      expect(state.isAuthenticated, isFalse);
      // The pre-fill is not session state.
      expect(state.rememberedUsername, 'alice');
      expect(storage.getRememberedUsername(serverA), 'alice');
    });

    test('setBaseUrl resolves the prefill for the new server', () async {
      final storage = MemoryAuthStorage(baseUrl: serverA);
      await storage.saveRememberedUsername(serverA, 'alice');
      await storage.saveRememberedUsername(serverB, 'bob');
      final container = buildContainer(
        storage: storage,
        initial: const AuthState(baseUrl: serverA, rememberedUsername: 'alice'),
      );

      await container.read(authStateProvider.notifier).setBaseUrl(serverB);
      expect(container.read(authStateProvider).rememberedUsername, 'bob');

      await container.read(authStateProvider.notifier).setBaseUrl(serverA);
      expect(container.read(authStateProvider).rememberedUsername, 'alice');
    });

    test('another server with no history clears the prefill', () async {
      final storage = MemoryAuthStorage(baseUrl: serverA);
      await storage.saveRememberedUsername(serverA, 'alice');
      final container = buildContainer(
        storage: storage,
        initial: const AuthState(baseUrl: serverA, rememberedUsername: 'alice'),
      );

      await container.read(authStateProvider.notifier).setBaseUrl(serverB);

      expect(container.read(authStateProvider).rememberedUsername, isEmpty);
    });

    test('rememberUsername trims, persists and ignores empty names', () async {
      final storage = MemoryAuthStorage(baseUrl: serverA);
      final container = buildContainer(storage: storage);

      await container
          .read(authStateProvider.notifier)
          .rememberUsername(' bob ');
      expect(container.read(authStateProvider).rememberedUsername, 'bob');
      expect(storage.getRememberedUsername(serverA), 'bob');

      await container.read(authStateProvider.notifier).rememberUsername('  ');
      expect(storage.getRememberedUsername(serverA), 'bob');
    });
  });

  group('login only remembers server-confirmed usernames', () {
    late MemoryAuthStorage storage;
    late MockAuthRepository auth;
    late ProviderContainer container;

    setUp(() {
      storage = MemoryAuthStorage(baseUrl: serverA);
      auth = MockAuthRepository();
      container = ProviderContainer(
        overrides: [
          authStorageProvider.overrideWithValue(storage),
          authStateProvider.overrideWith(
            () => AuthNotifier(const AuthState(baseUrl: serverA)),
          ),
          authRepositoryProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container.dispose);
    });

    void stubLoginFailure(ApiException error) {
      when(
        () => auth.login(
          baseUrl: any(named: 'baseUrl'),
          username: any(named: 'username'),
          password: any(named: 'password'),
        ),
      ).thenThrow(error);
    }

    test('a successful login remembers the username', () async {
      when(
        () => auth.login(
          baseUrl: any(named: 'baseUrl'),
          username: any(named: 'username'),
          password: any(named: 'password'),
        ),
      ).thenAnswer(
        (_) async => (
          accessToken: 'jwt',
          username: 'alice',
          role: 'user',
          expiresIn: 600,
        ),
      );

      final outcome = await container
          .read(loginControllerProvider.notifier)
          .signIn(username: ' alice ', password: 'password123');

      expect(outcome, LoginOutcome.signedIn);
      expect(storage.getRememberedUsername(serverA), 'alice');
      expect(await storage.getToken(), 'jwt');
    });

    test('a 401 does not remember the attempted username', () async {
      await storage.saveRememberedUsername(serverA, 'alice');
      stubLoginFailure(
        ApiException(
          'Invalid credentials',
          code: 'unauthorized',
          statusCode: 401,
        ),
      );

      final outcome = await container
          .read(loginControllerProvider.notifier)
          .signIn(username: 'typo', password: 'wrong');

      expect(outcome, LoginOutcome.failed);
      expect(storage.getRememberedUsername(serverA), 'alice');
      expect(container.read(authStateProvider).rememberedUsername, isEmpty);
    });

    test('a network failure does not remember', () async {
      stubLoginFailure(
        ApiException('Cannot reach the server (network or URL)'),
      );

      final outcome = await container
          .read(loginControllerProvider.notifier)
          .signIn(username: 'alice', password: 'password123');

      expect(outcome, LoginOutcome.failed);
      expect(storage.getRememberedUsername(serverA), isNull);
    });

    test('a validation failure sends nothing and remembers nothing', () async {
      final outcome = await container
          .read(loginControllerProvider.notifier)
          .signIn(username: '   ', password: 'password123');

      expect(outcome, LoginOutcome.failed);
      verifyNever(
        () => auth.login(
          baseUrl: any(named: 'baseUrl'),
          username: any(named: 'username'),
          password: any(named: 'password'),
        ),
      );
      expect(storage.getRememberedUsername(serverA), isNull);
    });

    test(
      'account_pending remembers because the password was verified',
      () async {
        stubLoginFailure(
          ApiException(
            'Account pending approval',
            code: 'account_pending',
            statusCode: 403,
          ),
        );

        final outcome = await container
            .read(loginControllerProvider.notifier)
            .signIn(username: 'carol', password: 'password123');

        expect(outcome, LoginOutcome.pending);
        expect(storage.getRememberedUsername(serverA), 'carol');
        // No token exists for a pending account.
        expect(await storage.getToken(), isNull);
      },
    );

    test('account_suspended does not remember', () async {
      stubLoginFailure(
        ApiException(
          'Account suspended',
          code: 'account_suspended',
          statusCode: 403,
        ),
      );

      final outcome = await container
          .read(loginControllerProvider.notifier)
          .signIn(username: 'dave', password: 'password123');

      expect(outcome, LoginOutcome.failed);
      expect(storage.getRememberedUsername(serverA), isNull);
    });
  });
}
