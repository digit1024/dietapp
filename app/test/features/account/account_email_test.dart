import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/mail_status.dart';
import 'package:dietapp/domain/models/registration_flag.dart';
import 'package:dietapp/domain/models/user_account.dart';
import 'package:dietapp/features/admin/admin_screen.dart';
import 'package:dietapp/features/registration/confirm_email_screen.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/admin_fakes.dart';
import '../../helpers/app_harness.dart';

/// Email codes in the app: signing up, a forgotten password, the address in
/// Settings, and the admin's view of outgoing mail.
void main() {
  const server = 'http://test.local';
  const signedOut = AuthState(baseUrl: server);
  const password = 'password123';

  late MockAuthRepository auth;
  late MockAccountEmailRepository email;

  setUp(() {
    auth = MockAuthRepository();
    email = MockAccountEmailRepository();
    when(() => auth.registrationStatus(any())).thenAnswer(
      (_) async => const RegistrationFlag(
        enabled: true,
        automatic: true,
        emailVerification: true,
        passwordReset: true,
      ),
    );
    when(
      () => email.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => email.requestPasswordReset(
        baseUrl: any(named: 'baseUrl'),
        email: any(named: 'email'),
      ),
    ).thenAnswer((_) async {});
  });

  void stubLogin({ApiException? error}) {
    final call = when(
      () => auth.login(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
      ),
    );
    if (error != null) {
      call.thenThrow(error);
    } else {
      call.thenAnswer(
        (_) async => (
          accessToken: 'fresh',
          username: 'alice',
          role: 'user',
          expiresIn: 60,
        ),
      );
    }
  }

  void stubConfirm(Future<String> Function() answer) => when(
    () => email.confirmSignup(
      baseUrl: server,
      username: 'alice',
      password: password,
      code: any(named: 'code'),
    ),
  ).thenAnswer((_) => answer());

  Future<void> open(WidgetTester tester, String location) => pumpApp(
    tester,
    auth: auth,
    accountEmail: email,
    authState: signedOut,
    initialLocation: location,
  );

  Future<void> tap(WidgetTester tester, Key key) =>
      tapFinder(tester, find.byKey(key));

  Future<void> signUp(WidgetTester tester, {String address = 'a@b.co'}) async {
    await open(tester, '/register');
    await enterTextAt(tester, TestKeys.registerUsername, 'alice');
    await enterTextAt(tester, TestKeys.registerEmail, address);
    await enterTextAt(tester, TestKeys.registerPassword, password);
    await enterTextAt(tester, TestKeys.registerConfirmPassword, password);
    await tap(tester, TestKeys.registerSubmit);
  }

  testWidgets('sign-up requires an address when the server verifies it', (
    tester,
  ) async {
    await signUp(tester, address: '');
    expect(find.text('Email (optional)'), findsNothing);
    expect(find.text('Enter a valid email address.'), findsOneWidget);
    verifyNever(
      () => email.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    );
  });

  testWidgets('sign-up asks for the code and then signs in', (tester) async {
    var answers = 0;
    stubConfirm(() async {
      if (answers++ == 0) {
        throw ApiException('no', code: 'invalid_code', statusCode: 400);
      }
      return 'active';
    });
    stubLogin();
    await signUp(tester);
    expect(find.byKey(TestKeys.confirmEmailScreen), findsOneWidget);

    await enterTextAt(tester, TestKeys.confirmEmailCode, '12');
    await tap(tester, TestKeys.confirmEmailSubmit);
    expect(find.text('Enter the 6 digits from the email.'), findsOneWidget);
    expect(answers, 0);

    await enterTextAt(tester, TestKeys.confirmEmailCode, '123 456');
    await tap(tester, TestKeys.confirmEmailSubmit);
    expect(find.textContaining('no longer valid'), findsOneWidget);
    expect(find.byKey(TestKeys.confirmEmailScreen), findsOneWidget);

    await tester.tap(find.byKey(TestKeys.confirmEmailSubmit));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(TestKeys.confirmEmailScreen), findsNothing);
    expect(find.byKey(TestKeys.loginScreen), findsNothing);
  });

  testWidgets('with manual approval the code leads to the waiting screen', (
    tester,
  ) async {
    stubConfirm(() async => 'pending');
    await signUp(tester);
    await enterTextAt(tester, TestKeys.confirmEmailCode, '123456');
    await tap(tester, TestKeys.confirmEmailSubmit);
    expect(find.byKey(TestKeys.pendingScreen), findsOneWidget);
  });

  testWidgets('signing in with an unconfirmed account opens the code screen', (
    tester,
  ) async {
    stubLogin(
      error: ApiException('x', code: 'email_unconfirmed', statusCode: 403),
    );
    when(
      () => email.resendSignupCode(
        baseUrl: server,
        username: 'alice',
        password: password,
      ),
    ).thenThrow(ApiException('x', code: 'code_cooldown', statusCode: 429));
    await open(tester, '/login');
    await enterTextAt(tester, TestKeys.loginUsername, 'alice');
    await enterTextAt(tester, TestKeys.loginPassword, password);
    await tap(tester, TestKeys.loginSubmit);
    expect(find.byKey(TestKeys.confirmEmailCode), findsOneWidget);

    await tap(tester, TestKeys.confirmEmailResend);
    expect(find.textContaining('Wait a minute'), findsOneWidget);

    // Leaving forgets the password.
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(TestKeys.confirmEmailScreen)),
    );
    await tap(tester, TestKeys.confirmEmailBack);
    expect(container.read(pendingSignupProvider), isNull);
  });

  testWidgets('after a reload the code screen sends you to sign in', (
    tester,
  ) async {
    await open(tester, '/registration/confirm');
    expect(find.byKey(TestKeys.confirmEmailCode), findsNothing);
    await tap(tester, TestKeys.confirmEmailBack);
    expect(find.byKey(TestKeys.loginScreen), findsOneWidget);
  });

  testWidgets('a forgotten password is reset with a code', (tester) async {
    when(
      () => email.confirmPasswordReset(
        baseUrl: server,
        email: 'a@b.co',
        code: '123456',
        newPassword: 'brand-new-1',
      ),
    ).thenAnswer((_) async => 'alice');
    stubLogin();
    await open(tester, '/login');
    await tap(tester, TestKeys.loginForgotPassword);

    await tap(tester, TestKeys.resetSubmit);
    expect(find.text('Enter a valid email address.'), findsOneWidget);
    await enterTextAt(tester, TestKeys.resetEmail, 'a@b.co');
    await tap(tester, TestKeys.resetSubmit);
    // Neutral: it does not claim that the account exists.
    expect(find.textContaining('If an account has confirmed'), findsOneWidget);

    await enterTextAt(tester, TestKeys.resetCode, '123456');
    await enterTextAt(tester, TestKeys.resetPassword, 'short');
    await tap(tester, TestKeys.resetSubmit);
    expect(
      find.text('Password must be at least 8 characters.'),
      findsOneWidget,
    );
    await enterTextAt(tester, TestKeys.resetPassword, 'brand-new-1');
    await tester.tap(find.byKey(TestKeys.resetSubmit));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    verify(
      () => auth.login(
        baseUrl: server,
        username: 'alice',
        password: 'brand-new-1',
      ),
    ).called(1);
    expect(find.byKey(TestKeys.resetScreen), findsNothing);
  });

  testWidgets('a server without mail says so', (tester) async {
    when(
      () => email.requestPasswordReset(
        baseUrl: any(named: 'baseUrl'),
        email: any(named: 'email'),
      ),
    ).thenThrow(ApiException('x', code: 'mail_disabled', statusCode: 503));
    await open(tester, '/login/reset');
    await enterTextAt(tester, TestKeys.resetEmail, 'a@b.co');
    await tap(tester, TestKeys.resetSubmit);
    expect(find.textContaining('cannot send email'), findsOneWidget);
    expect(find.byKey(TestKeys.resetCode), findsNothing);
  });

  testWidgets('Settings adds an address with password and code', (
    tester,
  ) async {
    var account = const UserAccount(username: 'admin', emailVerified: false);
    when(email.account).thenAnswer((_) async => account);
    when(() => email.requestEmailChange(email: 'a@b.co', currentPassword: 'pw'))
        .thenAnswer((_) async {});
    when(() => email.confirmEmailChange('123456')).thenAnswer((_) async {
      account = const UserAccount(
        username: 'admin',
        email: 'a@b.co',
        emailVerified: true,
      );
    });
    await pumpScreen(tester, const SettingsScreen(), accountEmail: email);
    expect(find.text('Add an email address'), findsOneWidget);

    await tap(tester, TestKeys.settingsEmail);
    await enterTextAt(tester, TestKeys.emailDialogAddress, 'a@b.co');
    await tap(tester, TestKeys.emailDialogSubmit);
    expect(find.byKey(TestKeys.emailDialogError), findsOneWidget);
    await enterTextAt(tester, TestKeys.emailDialogPassword, 'pw');
    await tap(tester, TestKeys.emailDialogSubmit);
    await enterTextAt(tester, TestKeys.emailDialogCode, '123456');
    await tap(tester, TestKeys.emailDialogSubmit);

    expect(find.byKey(TestKeys.emailDialog), findsNothing);
    expect(find.text('a@b.co'), findsOneWidget);
    expect(find.textContaining('Confirmed'), findsOneWidget);
  });

  testWidgets('Settings hides the address on an older server', (tester) async {
    await pumpScreen(tester, const SettingsScreen(), accountEmail: email);
    expect(find.byKey(TestKeys.settingsEmail), findsNothing);
  });

  group('admin panel', () {
    Future<void> pump(WidgetTester tester, FakeAdminRepository admin) =>
        pumpScreen(tester, const AdminScreen(), admin: admin);

    testWidgets('shows nothing while mail is off', (tester) async {
      await pump(tester, FakeAdminRepository());
      expect(find.byKey(TestKeys.adminMailCard), findsNothing);
    });

    testWidgets('shows a failure and sends a test', (tester) async {
      final admin = FakeAdminRepository()
        ..mail = const MailStatus(
          state: 'failing',
          verificationRequired: true,
          lastError: 'SMTP sign-in refused (535)',
          dailyMax: 90,
        );
      await pump(tester, admin);
      expect(
        find.text('Email is failing: SMTP sign-in refused (535)'),
        findsOneWidget,
      );

      admin.mail = const MailStatus(state: 'ok', sentToday: 1, dailyMax: 90);
      await tap(tester, TestKeys.adminMailTest);
      expect(admin.mailTests, 1);
      expect(find.text('Email works · 1 of 90 today'), findsOneWidget);
      expect(find.text('Test email sent to your own address'), findsOneWidget);
    });

    testWidgets('a test without an own address says what to do', (
      tester,
    ) async {
      final admin = FakeAdminRepository()
        ..mail = const MailStatus(state: 'unknown', dailyMax: 90)
        ..mailTestError = ApiException('x', code: 'email_required');
      await pump(tester, admin);
      await tap(tester, TestKeys.adminMailTest);
      expect(find.textContaining('your own account in Settings'), findsOne);
    });

    testWidgets('opening sign-up no longer warns about missing confirmation', (
      tester,
    ) async {
      final admin = FakeAdminRepository()
        ..registrationAutomatic = true
        ..mail = const MailStatus(
          state: 'ok',
          verificationRequired: true,
          dailyMax: 90,
        );
      await pump(tester, admin);
      await tap(tester, TestKeys.adminRegistrationSwitch);
      expect(find.textContaining('confirms an email address'), findsOneWidget);
    });
  });
}
