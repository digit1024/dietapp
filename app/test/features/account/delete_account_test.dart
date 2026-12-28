import 'dart:async';

import 'package:dietapp/config.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/user_account.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';

const _server = 'http://test.local';
const _otherServer = 'http://other.local';

/// Everything the app may have cached for alice, plus one key that is hers to
/// keep: it belongs to another account.
const _prefs = <String, Object>{
  AppConfig.kGoals: '{"calorie_goal": 1800}',
  AppConfig.kPreferences: '{"language": "pl"}',
  AppConfig.kOnboarding: '{"token": "jwt-token", "status": "done"}',
  '${AppConfig.kOnboardingDraft}.jwt-token': '{}',
  '${AppConfig.kComposerDraft}.alice.2026-12-28.lunch': '{}',
  '${AppConfig.kPersonalizeDismissed}.alice': true,
  '${AppConfig.kOffBatch}.alice': 'off-1',
  '${AppConfig.kOffBatch}.bob': 'off-1',
};

void main() {
  late MockAuthRepository auth;
  late MemoryAuthStorage storage;

  setUp(() async {
    auth = MockAuthRepository();
    storage = MemoryAuthStorage(baseUrl: _server, token: 'jwt-token');
    await storage.saveRememberedUsername(_server, 'alice');
    await storage.saveRememberedUsername(_otherServer, 'alice-elsewhere');
  });

  Future<void> openDialog(
    WidgetTester tester, {
    String username = 'alice',
  }) async {
    await pumpScreen(
      tester,
      const SettingsScreen(),
      auth: auth,
      authStorage: storage,
      authState: AuthState(
        baseUrl: _server,
        token: 'jwt-token',
        username: username,
        role: username.isEmpty ? '' : 'user',
        rememberedUsername: 'alice',
      ),
      prefs: _prefs,
    );
    await tapFinder(tester, find.byKey(TestKeys.settingsDeleteAccount));
    expect(find.byKey(TestKeys.deleteAccountDialog), findsOneWidget);
  }

  Future<void> submit(WidgetTester tester, String password) async {
    await tester.enterText(
      find.byKey(TestKeys.deleteAccountPassword),
      password,
    );
    await tapFinder(tester, find.byKey(TestKeys.deleteAccountSubmit));
  }

  Future<void> expectNothingLost() async {
    expect(await storage.getToken(), 'jwt-token');
    expect(storage.getRememberedUsername(_server), 'alice');
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.containsKey('${AppConfig.kComposerDraft}.alice.2026-12-28.lunch'),
      isTrue,
    );
  }

  testWidgets('explains what is deleted and Cancel does nothing', (
    tester,
  ) async {
    await openDialog(tester);
    expect(find.textContaining('every logged meal'), findsOneWidget);
    expect(find.text('It cannot be undone.'), findsOneWidget);
    await tapFinder(tester, find.text('Cancel'));
    verifyNever(() => auth.deleteAccount(any()));
    await expectNothingLost();
  });

  testWidgets('an empty password never reaches the server', (tester) async {
    await openDialog(tester);
    await tapFinder(tester, find.byKey(TestKeys.deleteAccountSubmit));
    expect(find.text('Enter your current password'), findsOneWidget);
    verifyNever(() => auth.deleteAccount(any()));
  });

  testWidgets('success forgets the account on this device and goes to login', (
    tester,
  ) async {
    when(() => auth.deleteAccount('alice-pass')).thenAnswer((_) async {});
    await openDialog(tester);
    await submit(tester, 'alice-pass');

    expectRoutedToLogin(tester);
    expect(find.text('Your account was deleted'), findsOneWidget);
    expect(await storage.getToken(), isNull);
    expect(storage.getRememberedUsername(_server), isNull);
    // Only this account: another server's name and another user's flag stay.
    expect(storage.getRememberedUsername(_otherServer), 'alice-elsewhere');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().difference({AppConfig.kAppearance}), {
      '${AppConfig.kOffBatch}.bob',
    });
  });

  testWidgets('after a restart the name is looked up before deleting', (
    tester,
  ) async {
    when(() => auth.me()).thenAnswer(
      (_) async => const UserAccount(username: 'alice', role: 'user'),
    );
    when(() => auth.deleteAccount(any())).thenAnswer((_) async {});
    await openDialog(tester, username: '');
    await submit(tester, 'alice-pass');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().difference({AppConfig.kAppearance}), {
      '${AppConfig.kOffBatch}.bob',
    });
    expect(storage.getRememberedUsername(_server), isNull);
  });

  for (final (name, error, message) in [
    (
      'a wrong password',
      ApiException(
        'Current password is incorrect',
        code: 'bad_current_password',
        statusCode: 403,
      ),
      'Current password is incorrect',
    ),
    (
      'the last admin',
      ApiException('refusing', code: 'invalid_state', statusCode: 409),
      'You are the only administrator of this server. Make another account an '
          'administrator first, then try again.',
    ),
    (
      'throttling',
      ApiException('Too many requests', code: 'rate_limited', statusCode: 429),
      'Too many attempts. Try again in a few minutes.',
    ),
    (
      'an older server',
      ApiException('Not Found', code: '404', statusCode: 404),
      'This server cannot delete accounts from the app yet. Ask its '
          'administrator to delete your account.',
    ),
    (
      'no connection',
      ApiException('Cannot reach the server (network or URL)'),
      'Cannot reach the server (network or URL)',
    ),
  ]) {
    testWidgets('$name keeps the dialog, the session and local data', (
      tester,
    ) async {
      when(() => auth.deleteAccount(any())).thenThrow(error);
      await openDialog(tester);
      await submit(tester, 'guess');
      expect(find.byKey(TestKeys.deleteAccountDialog), findsOneWidget);
      expect(find.text(message), findsOneWidget);
      await expectNothingLost();
    });
  }

  testWidgets('while deleting, the dialog is locked and shows progress', (
    tester,
  ) async {
    final gate = Completer<void>();
    when(() => auth.deleteAccount(any())).thenAnswer((_) => gate.future);
    await openDialog(tester);
    await tester.enterText(find.byKey(TestKeys.deleteAccountPassword), 'x');
    await tester.tap(find.byKey(TestKeys.deleteAccountSubmit));
    await tester.pump();

    final button = find.byKey(TestKeys.deleteAccountSubmit);
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    expect(
      find.descendant(
        of: button,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(5, 5)); // the barrier
    await tester.pump();
    expect(find.byKey(TestKeys.deleteAccountDialog), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expectRoutedToLogin(tester);
  });

  testWidgets('with the real router the app lands on the login screen', (
    tester,
  ) async {
    when(() => auth.deleteAccount(any())).thenAnswer((_) async {});
    await pumpApp(
      tester,
      auth: auth,
      authStorage: storage,
      authState: const AuthState(
        baseUrl: _server,
        token: 'jwt-token',
        username: 'alice',
        role: 'user',
        rememberedUsername: 'alice',
      ),
      initialLocation: '/settings',
    );
    await tapFinder(tester, find.byKey(TestKeys.settingsDeleteAccount));
    await submit(tester, 'alice-pass');
    expect(find.byKey(TestKeys.loginScreen), findsOneWidget);
    expect(find.byKey(TestKeys.deleteAccountDialog), findsNothing);
    expect(fieldValue(tester, TestKeys.loginUsername), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
