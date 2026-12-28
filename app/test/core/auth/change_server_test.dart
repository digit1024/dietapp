import 'dart:io';

import 'package:dietapp/config.dart';
import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/features/login/login_screen.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';

const _token = 'jwt-token';

/// Records what was persisted when the URL was written.
class _OrderedStorage extends MemoryAuthStorage {
  _OrderedStorage({super.baseUrl, super.token});

  final tokenWhenUrlSaved = <String?>[];

  @override
  Future<void> saveBaseUrl(String url) async {
    tokenWhenUrlSaved.add(await getToken());
    await super.saveBaseUrl(url);
  }
}

void main() {
  test('isSameServer compares scheme, host, port and base path', () {
    for (final (a, b) in [
      ('https://a.test', 'https://a.test/'),
      ('https://a.test', 'HTTPS://A.test:443'),
      ('http://a.test:80', 'http://a.test'),
      ('', ''),
    ]) {
      expect(isSameServer(a, b), isTrue, reason: '$a = $b');
    }
    for (final (a, b) in [
      ('https://a.test', 'http://a.test'),
      ('https://a.test', 'https://b.test'),
      ('https://a.test', 'https://a.test:8443'),
      ('https://a.test', 'https://a.test.evil.test'),
      ('https://a.test/x', 'https://a.test/y'),
      ('https://a.test', 'a.test'),
      ('', 'https://a.test'),
    ]) {
      expect(isSameServer(a, b), isFalse, reason: '$a != $b');
    }
  });

  test(
    'no Authorization header ever reaches the new server',
    skip: kIsWeb,
    () async {
      final stub = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = stub);
      Future<(String, List<String?>)> serve() async {
        final seen = <String?>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) {
          seen.add(request.headers.value('authorization'));
          request.response
            ..headers.contentType = ContentType.json
            ..write('{}')
            ..close();
        });
        return ('http://127.0.0.1:${server.port}', seen);
      }

      final (oldUrl, oldSeen) = await serve();
      final (newUrl, newSeen) = await serve();
      final storage = _OrderedStorage(baseUrl: oldUrl, token: _token);
      final container = ProviderContainer(
        overrides: [
          authStorageProvider.overrideWithValue(storage),
          authStateProvider.overrideWith(
            () => AuthNotifier(
              AuthState(baseUrl: oldUrl, token: _token, username: 'alice'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Send with EVERY client any rebuild produces, as eager providers do.
      final pending = <Future<void>>[];
      final states = <(String, String?)>[];
      container.listen(
        authStateProvider,
        (_, s) => states.add((s.baseUrl, s.token)),
      );
      container.listen(
        apiClientProvider,
        (_, client) => pending.add(client.getMap('/api/v1/me')),
        fireImmediately: true,
      );
      await Future.wait(pending);
      expect(oldSeen, ['Bearer $_token']);

      await container.read(authStateProvider.notifier).setBaseUrl(newUrl);
      await container.read(apiClientProvider).getMap('/api/v1/me');
      await Future.wait(pending);

      expect(newSeen, isNotEmpty);
      expect(newSeen, everyElement(isNull));
      expect(states, isNot(contains((newUrl, _token))));
      expect(storage.tokenWhenUrlSaved, [null]);
      expect(await storage.getToken(), isNull);
    },
  );

  test('the same server in another spelling keeps the session', () async {
    final storage = MemoryAuthStorage(baseUrl: 'https://a.test', token: _token);
    final container = ProviderContainer(
      overrides: [
        authStorageProvider.overrideWithValue(storage),
        authStateProvider.overrideWith(
          () => AuthNotifier(
            const AuthState(baseUrl: 'https://a.test', token: _token),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container
        .read(authStateProvider.notifier)
        .setBaseUrl('https://A.test:443/');
    expect(container.read(authStateProvider).token, _token);
    expect(await storage.getToken(), _token);
  });

  const cached = <String, Object>{
    AppConfig.kGoals: '{"calorie_goal": 1800}',
    AppConfig.kPreferences: '{"language": "pl"}',
    AppConfig.kOnboarding: '{"token": "jwt-token", "status": "done"}',
    '${AppConfig.kOnboardingDraft}.jwt-token': '{}',
    '${AppConfig.kComposerDraft}.alice.2026-12-28.lunch': '{}',
    '${AppConfig.kPersonalizeDismissed}.alice': true,
    '${AppConfig.kOffBatch}.bob': 'off-1',
  };

  Future<void> enterServer(WidgetTester tester, String url) async {
    await tester.enterText(find.byKey(TestKeys.settingsServerUrl), url);
    await tapFinder(tester, find.byKey(TestKeys.settingsServerSave));
  }

  group('Settings', skip: kIsWeb, () {
    late MemoryAuthStorage storage;

    Future<void> openDialog(WidgetTester tester) async {
      storage = MemoryAuthStorage(baseUrl: 'http://old.test', token: _token);
      await pumpScreen(
        tester,
        const SettingsScreen(),
        authStorage: storage,
        authState: const AuthState(
          baseUrl: 'http://old.test',
          token: _token,
          username: 'alice',
          role: 'user',
        ),
        prefs: cached,
      );
      await tapFinder(tester, find.text('Server URL'));
    }

    testWidgets('warns, then signs out, clears caches and goes to login', (
      tester,
    ) async {
      await openDialog(tester);
      await enterServer(tester, 'http://new.test');
      expect(
        find.textContaining('You will be signed out of http://old.test'),
        findsOneWidget,
      );
      expect(storage.getBaseUrl(), 'http://old.test');

      await tapFinder(tester, find.byKey(TestKeys.settingsServerConfirm));
      expectRoutedToLogin(tester);
      expect(storage.getBaseUrl(), 'http://new.test');
      expect(await storage.getToken(), isNull);
      // The look belongs to the device, not to the account.
      expect(
        (await SharedPreferences.getInstance()).getKeys().difference({
          AppConfig.kAppearance,
        }),
        isEmpty,
      );
    });

    testWidgets('cancelling the warning changes nothing', (tester) async {
      await openDialog(tester);
      await enterServer(tester, 'http://new.test');
      await tapFinder(tester, find.text('Cancel'));
      expect(storage.getBaseUrl(), 'http://old.test');
      expect(await storage.getToken(), _token);
      expect(find.byKey(TestKeys.settingsScreen), findsOneWidget);
    });

    testWidgets('the same server needs no warning and stays signed in', (
      tester,
    ) async {
      await openDialog(tester);
      await enterServer(tester, 'http://OLD.test/');
      expect(find.byKey(TestKeys.settingsServerConfirm), findsNothing);
      expect(await storage.getToken(), _token);
      expect(find.byKey(TestKeys.settingsScreen), findsOneWidget);
    });
  });

  testWidgets(
    'the login screen drops what an earlier session cached',
    skip: kIsWeb,
    (tester) async {
      final storage = MemoryAuthStorage(baseUrl: 'http://old.test');
      await pumpScreen(
        tester,
        const LoginScreen(),
        authStorage: storage,
        authState: const AuthState(baseUrl: 'http://old.test'),
        prefs: cached,
      );
      await tapFinder(tester, find.byKey(TestKeys.loginServer));
      await enterServer(tester, 'http://new.test');
      expect(storage.getBaseUrl(), 'http://new.test');
      // The look belongs to the device, not to the account.
      expect(
        (await SharedPreferences.getInstance()).getKeys().difference({
          AppConfig.kAppearance,
        }),
        isEmpty,
      );
    },
  );
}
