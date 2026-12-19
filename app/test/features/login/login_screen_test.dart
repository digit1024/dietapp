import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/features/login/login_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

void main() {
  late MockAuthRepository auth;
  late MockMealRepository meals;
  late MemoryAuthStorage storage;

  const server = 'http://test.local';

  setUp(() {
    auth = MockAuthRepository();
    meals = MockMealRepository();
    storage = MemoryAuthStorage(baseUrl: server);
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-09'}));
  });

  /// Pumps the login screen as `bootstrapApp()` would leave it: no session, the
  /// remembered username resolved from the device store for [server].
  Future<void> pumpLogin(
    WidgetTester tester, {
    String remembered = '',
    String? notice,
  }) => pumpScreen(
    tester,
    const LoginScreen(),
    auth: auth,
    meals: meals,
    authStorage: storage,
    authState: AuthState(baseUrl: server, rememberedUsername: remembered),
    sessionNotice: notice,
  );

  void stubLoginFailure(ApiException error) {
    when(
      () => auth.login(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
      ),
    ).thenThrow(error);
  }

  testWidgets('renders the sign-in form with an empty username', (
    tester,
  ) async {
    await pumpLogin(tester);

    expect(find.byKey(TestKeys.loginUsername), findsOneWidget);
    expect(find.byKey(TestKeys.loginPassword), findsOneWidget);
    expect(find.byKey(TestKeys.loginSubmit), findsOneWidget);
    // The server health probe stays a secondary action, never the primary one.
    expect(find.byKey(TestKeys.loginTestConnection), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    // No hardcoded `admin`: a fresh install starts empty (REGISTRATION_FLOWS §2.1).
    expect(fieldValue(tester, TestKeys.loginUsername), isEmpty);
    expect(find.text('admin'), findsNothing);
    // "Create account" is always visible (REGISTRATION_FLOWS §1).
    expect(find.byKey(TestKeys.loginCreateAccount), findsOneWidget);
    expect(find.text('Create account'), findsOneWidget);
  });

  testWidgets('prefills the remembered username for this server', (
    tester,
  ) async {
    await storage.saveRememberedUsername(server, 'alice');
    await pumpLogin(tester, remembered: 'alice');

    expect(fieldValue(tester, TestKeys.loginUsername), 'alice');
    // The password is never remembered.
    expect(fieldValue(tester, TestKeys.loginPassword), isEmpty);
  });

  testWidgets('signs in, remembers the username and routes to Today', (
    tester,
  ) async {
    when(
      () => auth.login(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
      ),
    ).thenAnswer(
      (_) async => (
        accessToken: 'jwt-abc',
        username: 'alice',
        role: 'admin',
        expiresIn: 604800,
      ),
    );
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginUsername, 'alice');
    await enterTextAt(tester, TestKeys.loginPassword, 'correct horse');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    verify(
      () => auth.login(
        baseUrl: server,
        username: 'alice',
        password: 'correct horse',
      ),
    ).called(1);
    expectRoutedToToday(tester);
    expect(storage.getRememberedUsername(server), 'alice');
  });

  testWidgets('shows a specific message on 401 and stays put', (tester) async {
    stubLoginFailure(
      ApiException(
        'Invalid credentials',
        code: 'unauthorized',
        statusCode: 401,
      ),
    );
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginUsername, 'alice');
    await enterTextAt(tester, TestKeys.loginPassword, 'wrong');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    expect(find.byKey(TestKeys.loginError), findsOneWidget);
    expect(find.text('Invalid username or password'), findsOneWidget);
    expect(find.text('stub:/today'), findsNothing);
    // A 401 is not a confirmed credential: nothing is remembered.
    expect(storage.getRememberedUsername(server), isNull);
  });

  testWidgets('a failed login does not remember or overwrite the username', (
    tester,
  ) async {
    await storage.saveRememberedUsername(server, 'alice');
    stubLoginFailure(
      ApiException(
        'Invalid credentials',
        code: 'unauthorized',
        statusCode: 401,
      ),
    );
    await pumpLogin(tester, remembered: 'alice');

    await enterTextAt(tester, TestKeys.loginUsername, 'typo');
    await enterTextAt(tester, TestKeys.loginPassword, 'wrong');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    // The last *valid* username survives; the failed attempt never replaces it.
    expect(storage.getRememberedUsername(server), 'alice');
  });

  testWidgets('a validation failure sends nothing and remembers nothing', (
    tester,
  ) async {
    await pumpLogin(tester);

    // Both fields empty: the controller refuses before the network.
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    expect(find.text('Enter your username and password'), findsOneWidget);
    verifyNever(
      () => auth.login(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
      ),
    );
    expect(storage.getRememberedUsername(server), isNull);
  });

  testWidgets('a network failure remembers nothing', (tester) async {
    stubLoginFailure(ApiException('Cannot reach the server (network or URL)'));
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginUsername, 'alice');
    await enterTextAt(tester, TestKeys.loginPassword, 'anything');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    expect(
      find.text('Cannot reach the server (network or URL)'),
      findsOneWidget,
    );
    expect(storage.getRememberedUsername(server), isNull);
  });

  testWidgets('account_pending routes to the pending screen with login copy', (
    tester,
  ) async {
    stubLoginFailure(
      ApiException(
        'Account pending approval',
        code: 'account_pending',
        statusCode: 403,
      ),
    );
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginUsername, 'carol');
    await enterTextAt(tester, TestKeys.loginPassword, 'correct horse');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    expect(
      find.text('stub:/registration/pending?source=login&username=carol'),
      findsOneWidget,
    );
    // The password was verified, so this username is worth pre-filling.
    expect(storage.getRememberedUsername(server), 'carol');
    // No token was issued, so the session stays signed out.
    expect(await storage.getToken(), isNull);
  });

  testWidgets('account_suspended shows its message and stays off pending', (
    tester,
  ) async {
    stubLoginFailure(
      ApiException(
        'Account suspended',
        code: 'account_suspended',
        statusCode: 403,
      ),
    );
    await pumpLogin(tester);

    await enterTextAt(tester, TestKeys.loginUsername, 'alice');
    await enterTextAt(tester, TestKeys.loginPassword, 'correct horse');
    await tapFinder(tester, find.byKey(TestKeys.loginSubmit));

    expect(find.byKey(TestKeys.loginError), findsOneWidget);
    expect(find.text('Account suspended'), findsOneWidget);
    // A second 403 is NOT the approval flow (REGISTRATION_FLOWS §6.1).
    expect(find.textContaining('/registration/pending'), findsNothing);
    expect(storage.getRememberedUsername(server), isNull);
  });

  testWidgets('Create account navigates to the public register route', (
    tester,
  ) async {
    await pumpLogin(tester);

    await tapFinder(tester, find.byKey(TestKeys.loginCreateAccount));

    expect(find.text('stub:/register'), findsOneWidget);
  });

  testWidgets('Test connection reports the server version', (tester) async {
    when(() => auth.healthCheck(any())).thenAnswer((_) async => '1.0.0');
    await pumpLogin(tester);

    await tapFinder(tester, find.byKey(TestKeys.loginTestConnection));

    verify(() => auth.healthCheck(server)).called(1);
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
    await pumpLogin(tester, notice: 'Account suspended');

    expect(find.byKey(TestKeys.loginNotice), findsOneWidget);
    expect(find.text('Account suspended'), findsOneWidget);
  });
}
