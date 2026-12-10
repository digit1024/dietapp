import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/features/login/login_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

void main() {
  late MockAuthRepository auth;
  late MockMealRepository meals;

  setUp(() {
    auth = MockAuthRepository();
    meals = MockMealRepository();
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-09'}));
  });

  Future<void> pumpLogin(WidgetTester tester) => pumpScreen(
    tester,
    const LoginScreen(),
    auth: auth,
    meals: meals,
    authState: const AuthState(baseUrl: 'http://test.local'),
  );

  testWidgets('renders the sign-in form', (tester) async {
    await pumpLogin(tester);

    expect(find.byKey(TestKeys.loginUsername), findsOneWidget);
    expect(find.byKey(TestKeys.loginPassword), findsOneWidget);
    expect(find.byKey(TestKeys.loginSubmit), findsOneWidget);
    // The server health probe stays a secondary action, never the primary one.
    expect(find.byKey(TestKeys.loginTestConnection), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    // The username is prefilled with the documented single-admin default.
    expect(find.text('admin'), findsWidgets);
  });

  testWidgets('signs in and routes to Today', (tester) async {
    when(
      () => auth.login(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
      ),
    ).thenAnswer(
      (_) async => (
        accessToken: 'jwt-abc',
        username: 'admin',
        role: 'admin',
        expiresIn: 604800,
      ),
    );
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginPassword, 'correct horse');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    verify(
      () => auth.login(
        baseUrl: 'http://test.local',
        username: 'admin',
        password: 'correct horse',
      ),
    ).called(1);
    expectRoutedToToday(tester);
  });

  testWidgets('shows a specific message on 401 and stays put', (tester) async {
    when(
      () => auth.login(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
      ),
    ).thenThrow(
      ApiException(
        'Invalid credentials',
        code: 'unauthorized',
        statusCode: 401,
      ),
    );
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginPassword, 'wrong');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    expect(find.byKey(TestKeys.loginError), findsOneWidget);
    expect(find.text('Invalid username or password'), findsOneWidget);
    expect(find.text('stub:/today'), findsNothing);
  });

  testWidgets('surfaces a server error message from the envelope', (
    tester,
  ) async {
    when(
      () => auth.login(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
      ),
    ).thenThrow(ApiException('Cannot reach the server (network or URL)'));
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginPassword, 'anything');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    expect(
      find.text('Cannot reach the server (network or URL)'),
      findsOneWidget,
    );
  });

  testWidgets('refuses to submit an empty form', (tester) async {
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginUsername, '');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    expect(find.text('Enter your username and password'), findsOneWidget);
    verifyNever(
      () => auth.login(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
      ),
    );
  });

  testWidgets('Test connection reports the server version', (tester) async {
    when(() => auth.healthCheck(any())).thenAnswer((_) async => '1.0.0');
    await pumpLogin(tester);

    await tapFinder(tester, find.byKey(TestKeys.loginTestConnection));

    verify(() => auth.healthCheck('http://test.local')).called(1);
    expect(find.text('Server reachable · v1.0.0'), findsOneWidget);
  });

  testWidgets('Test connection reports an unreachable server', (tester) async {
    when(() => auth.healthCheck(any())).thenThrow(
      ApiException('Server timed out — is it running and reachable?'),
    );
    await pumpLogin(tester);

    await tapFinder(tester, find.byKey(TestKeys.loginTestConnection));

    expect(
      find.text('Server timed out — is it running and reachable?'),
      findsOneWidget,
    );
  });

  testWidgets('shows why the server ended the previous session', (
    tester,
  ) async {
    // A suspended account's still-valid token gets a 401 account_suspended;
    // the API client stores the message and signs out, and the login screen
    // explains the bounce instead of looping silently on 401.
    await pumpScreen(
      tester,
      const LoginScreen(),
      auth: auth,
      meals: meals,
      authState: const AuthState(baseUrl: 'http://test.local'),
      sessionNotice: 'Account suspended',
    );

    expect(find.byKey(TestKeys.loginNotice), findsOneWidget);
    expect(find.text('Account suspended'), findsOneWidget);
  });
}
