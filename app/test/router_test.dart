import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/router.dart';
import 'package:dietapp/domain/models/registration_flag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'helpers/app_harness.dart';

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

    test('treats the registration surfaces as auth surfaces', () {
      // Both are public, so a `from` pointing at them would loop the redirect.
      expect(sanitizeFrom('/register'), '/today');
      expect(sanitizeFrom('/register?ref=login'), '/today');
      expect(sanitizeFrom('/registration'), '/today');
      expect(sanitizeFrom('/registration/pending'), '/today');
      expect(sanitizeFrom('/registration/pending?source=login'), '/today');
    });

    test('uses the caller fallback for null/empty input', () {
      expect(sanitizeFrom(null), '/today');
      expect(sanitizeFrom(''), '/today');
      expect(sanitizeFrom(null, fallback: '/settings'), '/settings');
    });
  });

  group('public registration routes', () {
    late MockAuthRepository auth;
    late MockMealRepository meals;

    setUp(() {
      auth = MockAuthRepository();
      meals = MockMealRepository();
      when(
        () => meals.getDailySummary(any()),
      ).thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-09'}));
    });

    Future<void> pumpRoute(
      WidgetTester tester,
      String location, {
      bool signedIn = false,
    }) => pumpApp(
      tester,
      meals: meals,
      auth: auth,
      authState: signedIn
          ? const AuthState(
              baseUrl: 'http://test.local',
              token: harnessToken,
              username: 'admin',
              role: 'admin',
            )
          : const AuthState(baseUrl: 'http://test.local'),
      initialLocation: location,
    );

    testWidgets('/register is reachable without a session', (tester) async {
      when(() => auth.registrationStatus(any()))
          .thenAnswer((_) async => const RegistrationFlag(enabled: true));

      await pumpRoute(tester, '/register');

      expect(find.byKey(TestKeys.registerScreen), findsOneWidget);
      expect(find.byKey(TestKeys.loginScreen), findsNothing);
      expect(find.byKey(TestKeys.registerUsername), findsOneWidget);
    });

    testWidgets('/registration/pending is reachable without a session', (
      tester,
    ) async {
      await pumpRoute(tester, '/registration/pending?source=login');

      expect(find.byKey(TestKeys.pendingScreen), findsOneWidget);
      expect(find.byKey(TestKeys.loginScreen), findsNothing);
      expect(find.text('Approval pending'), findsOneWidget);
      // The source query parameter selects the login copy.
      expect(
        find.textContaining('username and password are correct'),
        findsOneWidget,
      );
    });

    testWidgets('/registration/pending without a source stays generic', (
      tester,
    ) async {
      await pumpRoute(tester, '/registration/pending');

      expect(find.byKey(TestKeys.pendingScreen), findsOneWidget);
      expect(
        find.textContaining('waiting for an administrator'),
        findsOneWidget,
      );
    });

    testWidgets('a signed-in user on /register is sent to Today', (
      tester,
    ) async {
      await pumpRoute(tester, '/register', signedIn: true);

      expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
      expect(find.byKey(TestKeys.registerScreen), findsNothing);
    });

    testWidgets('a signed-in user on /registration/pending is sent to Today', (
      tester,
    ) async {
      await pumpRoute(
        tester,
        '/registration/pending?source=register',
        signedIn: true,
      );

      expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
      expect(find.byKey(TestKeys.pendingScreen), findsNothing);
    });
  });
}
