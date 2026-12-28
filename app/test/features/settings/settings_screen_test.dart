import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/settings_repository.dart';
import 'package:dietapp/domain/models/user_account.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/domain/models/user_settings.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

void main() {
  late MockAuthRepository auth;
  late MemoryAuthStorage storage;

  setUp(() {
    auth = MockAuthRepository();
    storage = MemoryAuthStorage(
      baseUrl: 'http://test.local',
      token: 'jwt-token',
    );
    registerFallbackValue(const UserPreferences());
  });

  Future<void> pumpSettings(
    WidgetTester tester, {
    Goals? goals,
    SettingsRepository? settings,
  }) => pumpScreen(
    tester,
    const SettingsScreen(),
    auth: auth,
    settings: settings,
    authState: const AuthState(
      baseUrl: 'http://test.local',
      token: 'jwt-token',
      username: 'admin',
      role: 'admin',
    ),
    authStorage: storage,
    goals: goals,
  );

  testWidgets('shows the account, the server and the goals', (tester) async {
    await pumpSettings(tester, goals: const Goals(calorieGoal: 2200));

    expect(find.byKey(TestKeys.settingsUsername), findsOneWidget);
    expect(find.text('admin'), findsOneWidget);
    expect(
      find.text(
        kIsWeb ? 'Same origin (served by the API)' : 'http://test.local',
      ),
      findsOneWidget,
    );
    expect(find.text('2200 kcal · P 150g · C 200g · F 65g'), findsOneWidget);
    expect(find.text('GET /healthz'), findsOneWidget);
  });

  testWidgets('surfaces the admin role from the session', (tester) async {
    await pumpSettings(tester);
    expect(find.byKey(TestKeys.settingsRole), findsOneWidget);
    expect(
      find.text('Administrator · Bearer token stored on this device'),
      findsOneWidget,
    );
  });

  testWidgets('refetches the role from /me when the session lacks it', (
    tester,
  ) async {
    // A session with a token but no username/role (post-restart): the account
    // is fetched from GET /api/v1/me.
    when(
      () => auth.me(),
    ).thenAnswer((_) async => const UserAccount(username: 'bob', role: 'user'));
    await pumpScreen(
      tester,
      const SettingsScreen(),
      auth: auth,
      authState: const AuthState(
        baseUrl: 'http://test.local',
        token: 'jwt-token',
      ),
      authStorage: storage,
    );
    await tester.pumpAndSettle();

    verify(() => auth.me()).called(1);
    expect(find.text('bob'), findsOneWidget);
    // A plain user sees no Administrator label.
    expect(find.text('Bearer token stored on this device'), findsOneWidget);
  });

  testWidgets('tests the connection and reports the version', (tester) async {
    when(() => auth.healthCheck(any())).thenAnswer((_) async => '1.0.0');
    await pumpSettings(tester);

    await tapFinder(tester, find.byKey(TestKeys.settingsTestConnection));

    verify(() => auth.healthCheck('http://test.local')).called(1);
    expect(find.text('Server reachable · v1.0.0'), findsOneWidget);
  });

  testWidgets('reports an unreachable server', (tester) async {
    when(() => auth.healthCheck(any()))
        .thenThrow(ApiException('Cannot reach the server (network or URL)'));
    await pumpSettings(tester);

    await tapFinder(tester, find.byKey(TestKeys.settingsTestConnection));

    expect(
      find.text('Cannot reach the server (network or URL)'),
      findsOneWidget,
    );
  });

  testWidgets(
    'saves a new server URL and keeps it',
    // On web the origin is fixed (the API serves the bundle), so the tile is
    // read-only and there is nothing to edit.
    skip: kIsWeb,
    (tester) async {
      await pumpSettings(tester);

      await tapFinder(tester, find.text('Server URL'));
      expect(find.byKey(TestKeys.settingsServerUrl), findsOneWidget);
      await tester.enterText(
        find.byKey(TestKeys.settingsServerUrl),
        'http://192.168.1.20:8000/',
      );
      await tapFinder(tester, find.byKey(TestKeys.settingsServerSave));

      await tapFinder(tester, find.byKey(TestKeys.settingsServerConfirm));

      expect(find.text('Server URL updated'), findsOneWidget);
      // Trailing slashes are stripped so request paths stay correct.
      expect(storage.getBaseUrl(), 'http://192.168.1.20:8000');
      // Another server means another account: the session ended.
      expectRoutedToLogin(tester);
    },
  );

  testWidgets(
    'cancelling the dialog leaves the URL alone',
    skip: kIsWeb, // ditto: the origin is not editable on web
    (tester) async {
      await pumpSettings(tester);

      await tapFinder(tester, find.text('Server URL'));
      await tester.enterText(
        find.byKey(TestKeys.settingsServerUrl),
        'http://other:8000',
      );
      await tapFinder(tester, find.text('Cancel'));

      expect(storage.getBaseUrl(), 'http://test.local');
    },
  );

  testWidgets('logging out clears the token and returns to the login screen', (
    tester,
  ) async {
    await pumpSettings(tester);

    await tapFinder(tester, find.byKey(TestKeys.settingsLogout));
    expect(find.text('Log out?'), findsOneWidget);
    // Two "Log out" labels are on screen: the tile and the dialog's action.
    await tapFinder(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Log out'),
      ),
    );

    expect(await storage.getToken(), isNull);
    expectRoutedToLogin(tester);
  });

  testWidgets('opening goals navigates to the goals route', (tester) async {
    await pumpSettings(tester);

    await tapFinder(tester, find.byKey(TestKeys.settingsGoals));

    expect(find.text('stub:/goals'), findsOneWidget);
  });

  testWidgets('changing the theme saves it as a server preference', (
    tester,
  ) async {
    final settings = MockSettingsRepository();
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenAnswer(
      (invocation) async => UserSettings(
        preferences: UserPreferences.fromJson(
          Map<String, dynamic>.from(
            invocation.namedArguments[#preferences] as Map? ?? const {},
          ),
        ),
      ),
    );
    await pumpSettings(tester, settings: settings);

    await tapFinder(
      tester,
      find.descendant(
        of: find.byKey(TestKeys.settingsTheme),
        matching: find.text('Dark'),
      ),
    );

    final captured = verify(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: captureAny(named: 'preferences'),
      ),
    ).captured;
    // Only the changed key is sent, so the server's per-key JSONB merge is
    // exercised and another device's language/units change survives.
    expect(captured.single, {'theme_mode': 'dark'});
    expect(find.text('Theme updated'), findsOneWidget);
  });

  testWidgets('a failed theme save surfaces an error toast', (tester) async {
    final settings = MockSettingsRepository();
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenThrow(ApiException('Cannot reach the server (network or URL)'));
    await pumpSettings(tester, settings: settings);

    await tapFinder(
      tester,
      find.descendant(
        of: find.byKey(TestKeys.settingsTheme),
        matching: find.text('Dark'),
      ),
    );

    expect(
      find.text('Cannot reach the server (network or URL)'),
      findsOneWidget,
    );
    expect(find.text('Theme updated'), findsNothing);
  });

  testWidgets('the search language picker sends only the language key', (
    tester,
  ) async {
    final settings = MockSettingsRepository();
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenAnswer(
      (invocation) async => UserSettings(
        preferences: UserPreferences.fromJson(
          Map<String, dynamic>.from(
            invocation.namedArguments[#preferences] as Map? ?? const {},
          ),
        ),
      ),
    );
    await pumpSettings(tester, settings: settings);

    expect(find.text('English names first'), findsOneWidget);
    await tapFinder(
      tester,
      find.descendant(
        of: find.byKey(TestKeys.settingsLanguage),
        matching: find.text('PL'),
      ),
    );

    final captured = verify(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: captureAny(named: 'preferences'),
      ),
    ).captured;
    // Partial patch again: a language change must not resend (and therefore
    // pin) the theme/units the server holds for this user.
    expect(captured.single, {'language': 'pl'});
    expect(find.text('Search language updated'), findsOneWidget);
    expect(find.text('Polish names first'), findsOneWidget);
  });

  testWidgets(
    'a failed language save surfaces an error toast and keeps the value',
    (tester) async {
      final settings = MockSettingsRepository();
      when(() => settings.fetch())
          .thenAnswer((_) async => const UserSettings());
      when(
        () => settings.save(
          goals: any(named: 'goals'),
          preferences: any(named: 'preferences'),
        ),
      ).thenThrow(ApiException('Cannot reach the server (network or URL)'));
      await pumpSettings(tester, settings: settings);

      await tapFinder(
        tester,
        find.descendant(
          of: find.byKey(TestKeys.settingsLanguage),
          matching: find.text('PL'),
        ),
      );

      expect(
        find.text('Cannot reach the server (network or URL)'),
        findsOneWidget,
      );
      expect(find.text('Search language updated'), findsNothing);
      expect(find.text('English names first'), findsOneWidget);
    },
  );

  testWidgets('an admin sees the Administration entry and opens the panel', (
    tester,
  ) async {
    await pumpSettings(tester);

    expect(find.byKey(TestKeys.settingsAdmin), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.settingsAdmin));
    expect(find.text('stub:/admin'), findsOneWidget);
  });

  testWidgets('a normal user does not see the Administration entry', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      const SettingsScreen(),
      auth: auth,
      authState: const AuthState(
        baseUrl: 'http://test.local',
        token: 'jwt-token',
        username: 'bob',
        role: 'user',
      ),
      authStorage: storage,
    );

    expect(find.byKey(TestKeys.settingsAdmin), findsNothing);
    expect(find.text('Admin panel'), findsNothing);
  });

  testWidgets('an admin sees their own API tokens tile and opens it', (
    tester,
  ) async {
    await pumpSettings(tester);

    expect(find.byKey(TestKeys.settingsTokens), findsOneWidget);
    expect(find.text('API tokens'), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.settingsTokens));
    expect(find.text('stub:/tokens'), findsOneWidget);
  });

  testWidgets('a normal user also sees the API tokens tile', (tester) async {
    await pumpScreen(
      tester,
      const SettingsScreen(),
      auth: auth,
      authState: const AuthState(
        baseUrl: 'http://test.local',
        token: 'jwt-token',
        username: 'bob',
        role: 'user',
      ),
      authStorage: storage,
    );

    // The token surface is the user's OWN credentials, so it is never
    // admin-only.
    expect(find.byKey(TestKeys.settingsTokens), findsOneWidget);
    expect(find.text('API tokens'), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.settingsTokens));
    expect(find.text('stub:/tokens'), findsOneWidget);
  });
}
