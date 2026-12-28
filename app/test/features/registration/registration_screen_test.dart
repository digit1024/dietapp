import 'dart:async';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/features/registration/registration_provider.dart';
import 'package:dietapp/features/registration/registration_screen.dart';
import 'package:dietapp/domain/models/registration_flag.dart';
import 'package:dietapp/domain/models/user_account.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

void main() {
  late MockAuthRepository auth;
  late MemoryAuthStorage storage;

  const server = 'http://test.local';
  const username = 'alice';
  const password = 'password123';

  setUp(() {
    auth = MockAuthRepository();
    storage = MemoryAuthStorage(baseUrl: server);
  });

  /// Pumps the screen as a signed-out visitor: the registration flow targets the
  /// configured server and never carries a token.
  Future<void> pumpRegister(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    bool settle = true,
  }) => pumpScreen(
    tester,
    const RegistrationScreen(),
    auth: auth,
    authStorage: storage,
    authState: const AuthState(baseUrl: server),
    brightness: brightness,
    settle: settle,
  );

  void stubStatus(bool enabled, {bool? automatic}) {
    when(() => auth.registrationStatus(any())).thenAnswer(
      (_) async => RegistrationFlag(enabled: enabled, automatic: automatic),
    );
  }

  void stubStatusError(ApiException error) {
    when(() => auth.registrationStatus(any())).thenThrow(error);
  }

  void stubRegisterSuccess() {
    when(
      () => auth.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    ).thenAnswer((_) async => (username: username, status: 'pending'));
  }

  void stubRegisterError(ApiException error) {
    when(
      () => auth.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    ).thenThrow(error);
  }

  /// Fills the enabled form. [email] is omitted by default (it is optional).
  Future<void> fillForm(
    WidgetTester tester, {
    String user = username,
    String? email,
    String pass = password,
    String? confirm,
  }) async {
    await enterTextAt(tester, TestKeys.registerUsername, user);
    if (email != null) await enterTextAt(tester, TestKeys.registerEmail, email);
    await enterTextAt(tester, TestKeys.registerPassword, pass);
    await enterTextAt(
      tester,
      TestKeys.registerConfirmPassword,
      confirm ?? pass,
    );
  }

  // --- Status read ---------------------------------------------------------

  testWidgets('shows a loading state while the status read is in flight', (
    tester,
  ) async {
    final status = Completer<RegistrationFlag>();
    when(() => auth.registrationStatus(any())).thenAnswer((_) => status.future);

    await pumpRegister(tester, settle: false);

    expect(find.byKey(TestKeys.registerStatusLoading), findsOneWidget);
    expect(find.byKey(TestKeys.registerUsername), findsNothing);
    expect(find.byKey(TestKeys.registerDisabled), findsNothing);

    status.complete(const RegistrationFlag(enabled: true));
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.registerUsername), findsOneWidget);
  });

  testWidgets('enabled status opens the form', (tester) async {
    stubStatus(true);
    await pumpRegister(tester);

    verify(() => auth.registrationStatus(server)).called(1);
    expect(find.byKey(TestKeys.registerUsername), findsOneWidget);
    expect(find.byKey(TestKeys.registerEmail), findsOneWidget);
    expect(find.byKey(TestKeys.registerPassword), findsOneWidget);
    expect(find.byKey(TestKeys.registerConfirmPassword), findsOneWidget);
    expect(find.byKey(TestKeys.registerSubmit), findsOneWidget);
    // The password rule is visible before the first submit.
    expect(find.text('At least 8 characters'), findsOneWidget);
    expect(find.byKey(TestKeys.registerDisabled), findsNothing);
  });

  testWidgets('disabled status says an administrator disabled registration', (
    tester,
  ) async {
    stubStatus(false);
    await pumpRegister(tester);

    expect(find.byKey(TestKeys.registerDisabled), findsOneWidget);
    expect(find.text(registrationDisabledMessage), findsOneWidget);
    // The copy names the admin decision, not a user failure.
    expect(find.textContaining('administrator'), findsOneWidget);
    expect(find.byKey(TestKeys.registerUsername), findsNothing);
    expect(find.byKey(TestKeys.registerBackToLogin), findsOneWidget);
  });

  testWidgets('status failure reports a connection problem, not a decision', (
    tester,
  ) async {
    stubStatusError(ApiException('Cannot reach the server (network or URL)'));
    await pumpRegister(tester);

    expect(find.byKey(TestKeys.registerStatusError), findsOneWidget);
    expect(find.text(registrationStatusFailedMessage), findsOneWidget);
    expect(find.byKey(TestKeys.registerStatusRetry), findsOneWidget);
    // A failed read can never prove that an administrator disabled anything.
    expect(find.byKey(TestKeys.registerDisabled), findsNothing);
    expect(find.text(registrationDisabledMessage), findsNothing);
    expect(find.textContaining('administrator'), findsNothing);
  });

  testWidgets('a status answer with a status code keeps its message', (
    tester,
  ) async {
    stubStatusError(
      ApiException('Server error', code: 'internal_error', statusCode: 500),
    );
    await pumpRegister(tester);

    expect(find.byKey(TestKeys.registerStatusError), findsOneWidget);
    expect(find.text('Server error'), findsOneWidget);
    expect(find.byKey(TestKeys.registerDisabled), findsNothing);
  });

  testWidgets('Retry re-reads the status and opens the form', (tester) async {
    // Start with a failure, then let the retry succeed.
    stubStatusError(ApiException('Cannot reach the server (network or URL)'));
    await pumpRegister(tester);
    expect(find.byKey(TestKeys.registerStatusRetry), findsOneWidget);

    stubStatus(true);
    await tapFinder(tester, find.byKey(TestKeys.registerStatusRetry));

    verify(() => auth.registrationStatus(server)).called(2);
    expect(find.byKey(TestKeys.registerUsername), findsOneWidget);
  });

  testWidgets('Back to sign in leaves the disabled state', (tester) async {
    stubStatus(false);
    await pumpRegister(tester);

    await tapFinder(tester, find.byKey(TestKeys.registerBackToLogin));

    expect(find.text('stub:/login'), findsOneWidget);
  });

  // --- Client validation ---------------------------------------------------

  testWidgets('rejects a username shorter than 3 characters', (tester) async {
    stubStatus(true);
    await pumpRegister(tester);

    await fillForm(tester, user: 'a');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.text(registrationInvalidUsernameMessage), findsOneWidget);
    verifyNever(
      () => auth.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    );
  });

  testWidgets('rejects a password shorter than 8 characters', (tester) async {
    stubStatus(true);
    await pumpRegister(tester);

    await fillForm(tester, pass: 'short');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.text(registrationWeakPasswordMessage), findsOneWidget);
    expect(await storage.getToken(), isNull);
  });

  // NOTE: blur-timing rules (docs/REGISTRATION_FLOWS.md §4.2). Username, email
  // and confirm-password are checked when their field is left; password length
  // stays a submit-time rule. The tests below pin that split, and the rule that
  // editing a touched field clears its stale error without accepting the value.

  testWidgets('an invalid username is flagged when the field is left', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    await enterTextAt(tester, TestKeys.registerUsername, 'a');
    expect(find.text(registrationInvalidUsernameMessage), findsNothing);

    // A real focus move: tapping the next field blurs the username.
    await tapFinder(tester, find.byKey(TestKeys.registerEmail));

    expect(find.text(registrationInvalidUsernameMessage), findsOneWidget);
  });

  testWidgets('editing the invalid username clears the stale error', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    await enterTextAt(tester, TestKeys.registerUsername, 'a');
    await blurField(tester, TestKeys.registerUsername);
    expect(find.text(registrationInvalidUsernameMessage), findsOneWidget);

    // Still invalid, but mid-edit the outdated verdict is withdrawn.
    await enterTextAt(tester, TestKeys.registerUsername, 'ab');
    expect(find.text(registrationInvalidUsernameMessage), findsNothing);

    // Withdrawing is not accepting: the next blur reports it again.
    await blurField(tester, TestKeys.registerUsername);
    expect(find.text(registrationInvalidUsernameMessage), findsOneWidget);
  });

  testWidgets('a malformed email is flagged when the field is left', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    await enterTextAt(tester, TestKeys.registerEmail, 'not-an-email');
    expect(find.text(registrationInvalidEmailMessage), findsNothing);

    await blurField(tester, TestKeys.registerEmail);

    expect(find.text(registrationInvalidEmailMessage), findsOneWidget);
  });

  testWidgets('a blank optional email is accepted when the field is left', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    // Visited and left without typing anything: "optional" means no error.
    await enterTextAt(tester, TestKeys.registerEmail, '');
    await blurField(tester, TestKeys.registerEmail);

    expect(find.text(registrationInvalidEmailMessage), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(TestKeys.registerEmail))
          .decoration
          ?.errorText,
      isNull,
    );
  });

  testWidgets('a mismatched confirm password is flagged when left', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    await enterTextAt(tester, TestKeys.registerPassword, 'password123');
    await enterTextAt(tester, TestKeys.registerConfirmPassword, 'password124');
    expect(find.text(registrationPasswordMismatchMessage), findsNothing);

    await blurField(tester, TestKeys.registerConfirmPassword);

    expect(find.text(registrationPasswordMismatchMessage), findsOneWidget);
  });

  testWidgets('correcting the password clears the stale mismatch', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    await enterTextAt(tester, TestKeys.registerPassword, 'password123');
    await enterTextAt(tester, TestKeys.registerConfirmPassword, 'password124');
    await blurField(tester, TestKeys.registerConfirmPassword);
    expect(find.text(registrationPasswordMismatchMessage), findsOneWidget);

    // Fixing the other half of the comparison invalidates the verdict.
    await enterTextAt(tester, TestKeys.registerPassword, 'password124');
    expect(find.text(registrationPasswordMismatchMessage), findsNothing);

    // They now match, so leaving the confirm field again raises nothing.
    await tapFinder(tester, find.byKey(TestKeys.registerConfirmPassword));
    await blurField(tester, TestKeys.registerConfirmPassword);
    expect(find.text(registrationPasswordMismatchMessage), findsNothing);
  });

  testWidgets('a short password is not flagged on blur, only on submit', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    await enterTextAt(tester, TestKeys.registerUsername, 'alice');
    await enterTextAt(tester, TestKeys.registerPassword, 'short');
    await blurField(tester, TestKeys.registerPassword);

    // Length is a submit-time rule; the helper states it before submit.
    expect(find.text(registrationWeakPasswordMessage), findsNothing);
    expect(find.text('At least 8 characters'), findsOneWidget);

    await enterTextAt(tester, TestKeys.registerConfirmPassword, 'short');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.text(registrationWeakPasswordMessage), findsOneWidget);
  });

  testWidgets('editing a short password clears the stale length error', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    await fillForm(tester, pass: 'short');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));
    expect(find.text(registrationWeakPasswordMessage), findsOneWidget);

    // Still too short, but the error goes while the value is being corrected.
    await enterTextAt(tester, TestKeys.registerPassword, 'shorter1');
    expect(find.text(registrationWeakPasswordMessage), findsNothing);
  });

  testWidgets('typing an invalid username without leaving shows no error', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(TestKeys.registerScreen)),
    );

    await enterTextAt(tester, TestKeys.registerUsername, 'a');

    // Focus is still in the field, so nothing has been validated yet.
    expect(_hasFocus(tester, TestKeys.registerUsername), isTrue);
    expect(find.text(registrationInvalidUsernameMessage), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(TestKeys.registerUsername))
          .decoration
          ?.errorText,
      isNull,
    );
    // Not merely hidden: an untouched field is never validated while typing.
    expect(container.read(registrationControllerProvider).fieldErrors, isEmpty);
  });

  testWidgets('fixing one field leaves another field error intact', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(TestKeys.registerScreen)),
    );

    // Leave both the username and the email invalid.
    await enterTextAt(tester, TestKeys.registerUsername, 'a');
    await tapFinder(tester, find.byKey(TestKeys.registerEmail));
    await enterTextAt(tester, TestKeys.registerEmail, 'not-an-email');
    await blurField(tester, TestKeys.registerEmail);
    expect(find.text(registrationInvalidUsernameMessage), findsOneWidget);
    expect(find.text(registrationInvalidEmailMessage), findsOneWidget);

    // Correcting the username must not drop the email verdict.
    await enterTextAt(tester, TestKeys.registerUsername, 'alice');

    expect(find.text(registrationInvalidUsernameMessage), findsNothing);
    expect(find.text(registrationInvalidEmailMessage), findsOneWidget);
    // One field at a time: only the email's verdict is still recorded.
    final errors = container.read(registrationControllerProvider).fieldErrors;
    expect(errors.keys, [RegistrationField.email]);
    expect(errors[RegistrationField.email], registrationInvalidEmailMessage);
  });

  testWidgets('rejects a confirm password that does not match', (tester) async {
    stubStatus(true);
    await pumpRegister(tester);

    await fillForm(tester, confirm: 'password124');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.text(registrationPasswordMismatchMessage), findsOneWidget);
    // The first invalid field (in form order) takes focus for a correction.
    expect(_hasFocus(tester, TestKeys.registerConfirmPassword), isTrue);
    verifyNever(
      () => auth.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    );
  });

  testWidgets('a failed submit focuses the first invalid field', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);

    // Username invalid AND password too short: the username comes first.
    await fillForm(tester, user: 'a', pass: 'short');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(_hasFocus(tester, TestKeys.registerUsername), isTrue);
    expect(_hasFocus(tester, TestKeys.registerPassword), isFalse);
  });

  testWidgets('rejects a malformed email but accepts a blank one', (
    tester,
  ) async {
    stubStatus(true);
    stubRegisterSuccess();
    await pumpRegister(tester);

    await fillForm(tester, email: 'not-an-email');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));
    expect(find.text(registrationInvalidEmailMessage), findsOneWidget);
    verifyNever(
      () => auth.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    );

    // Email is optional: a blank field submits.
    await enterTextAt(tester, TestKeys.registerEmail, '');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    verify(
      () => auth.register(
        baseUrl: server,
        username: username,
        password: password,
        email: '',
      ),
    ).called(1);
  });

  // --- Submit success ------------------------------------------------------

  testWidgets('a successful register sends the exact payload', (tester) async {
    stubStatus(true);
    stubRegisterSuccess();
    await pumpRegister(tester);

    await fillForm(tester, email: 'alice@example.com');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    verify(
      () => auth.register(
        baseUrl: server,
        username: username,
        password: password,
        email: 'alice@example.com',
      ),
    ).called(1);
  });

  testWidgets('success navigates to pending with source=register', (
    tester,
  ) async {
    stubStatus(true);
    stubRegisterSuccess();
    await pumpRegister(tester);

    await fillForm(tester);
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(
      find.text('stub:/registration/pending?source=register&username=alice'),
      findsOneWidget,
    );
  });

  group('automatic approval', () {
    void stubActive() => when(
      () => auth.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    ).thenAnswer((_) async => (username: username, status: 'active'));

    testWidgets(
      'signs the new user in and goes on without the pending screen',
      (tester) async {
        stubStatus(true, automatic: true);
        stubActive();
        when(
          () => auth.login(
            baseUrl: any(named: 'baseUrl'),
            username: any(named: 'username'),
            password: any(named: 'password'),
          ),
        ).thenAnswer(
          (_) async => (
            accessToken: 'new-token',
            username: username,
            role: 'user',
            expiresIn: 3600,
          ),
        );
        when(() => auth.me())
            .thenAnswer((_) async => const UserAccount(username: username));
        await pumpRegister(tester);
        expect(find.textContaining('administrator reviews'), findsNothing);
        expect(find.textContaining('works right away'), findsOneWidget);

        await fillForm(tester);
        await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

        expectRoutedToToday(tester);
        expect(await storage.getToken(), 'new-token');
      },
    );

    testWidgets('a failed sign-in still leaves a usable login screen', (
      tester,
    ) async {
      stubStatus(true, automatic: true);
      stubActive();
      when(
        () => auth.login(
          baseUrl: any(named: 'baseUrl'),
          username: any(named: 'username'),
          password: any(named: 'password'),
        ),
      ).thenThrow(ApiException('Too many requests', statusCode: 429));
      await pumpRegister(tester);
      await fillForm(tester);
      await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

      expectRoutedToLogin(tester);
      expect(await storage.getToken(), isNull);
      expect(storage.getRememberedUsername(server), username);
    });
  });

  testWidgets('says that passwords cannot be reset and that it is 18+', (
    tester,
  ) async {
    stubStatus(true);
    await pumpRegister(tester);
    final notes = tester.widget<Text>(find.byKey(TestKeys.registerNotes)).data!;
    expect(notes, contains('cannot be reset automatically'));
    expect(notes, contains('18 or older'));
  });

  testWidgets('a used-up sign-up budget shows the server message', (
    tester,
  ) async {
    const message = 'No more new accounts can be created right now.';
    stubStatus(true);
    stubRegisterError(
      ApiException(message, code: 'signup_limit_reached', statusCode: 429),
    );
    await pumpRegister(tester);
    await fillForm(tester);
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));
    expect(find.text(message), findsOneWidget);
    expect(find.text(registrationRateLimitedMessage), findsNothing);
  });

  testWidgets('registration stores no token and remembers the username', (
    tester,
  ) async {
    stubStatus(true);
    stubRegisterSuccess();
    await pumpRegister(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(TestKeys.registerScreen)),
    );

    await fillForm(tester);
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    // A pending account is not a session.
    expect(await storage.getToken(), isNull);
    expect(container.read(authStateProvider).token, isNull);
    expect(container.read(authStateProvider).isAuthenticated, isFalse);
    // The login form is pre-filled with who just registered.
    expect(storage.getRememberedUsername(server), username);
  });

  testWidgets('a busy submit cannot be sent twice', (tester) async {
    stubStatus(true);
    final release = Completer<void>();
    when(
      () => auth.register(
        baseUrl: any(named: 'baseUrl'),
        username: any(named: 'username'),
        password: any(named: 'password'),
        email: any(named: 'email'),
      ),
    ).thenAnswer((_) async {
      await release.future;
      return (username: username, status: 'pending');
    });
    await pumpRegister(tester);

    await fillForm(tester);
    await tester.tap(find.byKey(TestKeys.registerSubmit));
    await tester.pump();

    // Busy: the button is disabled and a second tap starts no second request.
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.registerSubmit))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(TestKeys.registerSubmit), warnIfMissed: false);
    await tester.pump();

    release.complete();
    await tester.pumpAndSettle();

    verify(
      () => auth.register(
        baseUrl: server,
        username: username,
        password: password,
        email: '',
      ),
    ).called(1);
  });

  // --- Submit failures -----------------------------------------------------

  testWidgets('a 409 username conflict is shown on the username field', (
    tester,
  ) async {
    stubStatus(true);
    stubRegisterError(
      ApiException('Username taken', code: 'conflict', statusCode: 409),
    );
    await pumpRegister(tester);

    await fillForm(tester);
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.text(registrationUsernameTakenMessage), findsOneWidget);
    // The typed values survive the failure.
    expect(fieldValue(tester, TestKeys.registerUsername), username);
    expect(fieldValue(tester, TestKeys.registerPassword), password);
  });

  testWidgets('a 409 with details.field=email lands on the email field', (
    tester,
  ) async {
    stubStatus(true);
    stubRegisterError(
      ApiException(
        'Email taken',
        code: 'conflict',
        statusCode: 409,
        details: const {'field': 'email'},
      ),
    );
    await pumpRegister(tester);

    await fillForm(tester, email: 'alice@example.com');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.text(registrationEmailTakenMessage), findsOneWidget);
    expect(find.text(registrationUsernameTakenMessage), findsNothing);
  });

  testWidgets('weak_password maps onto the password field', (tester) async {
    stubStatus(true);
    stubRegisterError(
      ApiException('Password too weak', code: 'weak_password', statusCode: 400),
    );
    await pumpRegister(tester);

    await fillForm(tester);
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.text(registrationWeakPasswordMessage), findsOneWidget);
  });

  testWidgets('a rate limit shows the retry-later banner', (tester) async {
    stubStatus(true);
    stubRegisterError(
      ApiException('Too many requests', code: 'rate_limited', statusCode: 429),
    );
    await pumpRegister(tester);

    await fillForm(tester);
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.byKey(TestKeys.registerError), findsOneWidget);
    expect(find.text(registrationRateLimitedMessage), findsOneWidget);
  });

  testWidgets('a bare 429 (no stable code) is still a rate limit', (
    tester,
  ) async {
    stubStatus(true);
    stubRegisterError(ApiException('Slow down', statusCode: 429));
    await pumpRegister(tester);

    await fillForm(tester);
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.text(registrationRateLimitedMessage), findsOneWidget);
  });

  testWidgets('a network failure keeps the form filled and asks to retry', (
    tester,
  ) async {
    stubStatus(true);
    stubRegisterError(ApiException('Cannot reach the server (network or URL)'));
    await pumpRegister(tester);

    await fillForm(tester, email: 'alice@example.com');
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(find.byKey(TestKeys.registerError), findsOneWidget);
    expect(find.text(registrationNetworkMessage), findsOneWidget);
    expect(find.byKey(TestKeys.registerUsername), findsOneWidget);
    expect(fieldValue(tester, TestKeys.registerUsername), username);
    expect(fieldValue(tester, TestKeys.registerEmail), 'alice@example.com');
  });

  for (final status in [404, 405]) {
    testWidgets('a submit-time $status shows the disabled race state', (
      tester,
    ) async {
      stubStatus(true);
      stubRegisterError(
        ApiException('Not found', code: 'not_found', statusCode: status),
      );
      await pumpRegister(tester);

      await fillForm(tester);
      await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

      // The admin switched registration off between the status read and submit.
      expect(
        find.text(registrationDisabledDuringSubmitMessage),
        findsOneWidget,
      );
      expect(find.byKey(TestKeys.registerDisabled), findsOneWidget);
      expect(find.byKey(TestKeys.registerError), findsNothing);
      expect(find.byKey(TestKeys.registerUsername), findsNothing);
    });
  }

  testWidgets('a failed register remembers nothing', (tester) async {
    stubStatus(true);
    stubRegisterError(
      ApiException('Username taken', code: 'conflict', statusCode: 409),
    );
    await pumpRegister(tester);

    await fillForm(tester);
    await tapFinder(tester, find.byKey(TestKeys.registerSubmit));

    expect(storage.getRememberedUsername(server), isNull);
    expect(await storage.getToken(), isNull);
  });

  // --- Visual / motion ----------------------------------------------------

  for (final brightness in Brightness.values) {
    testWidgets('renders without throwing in ${brightness.name} theme', (
      tester,
    ) async {
      stubStatus(true);
      await pumpRegister(tester, brightness: brightness);

      final context = tester.element(find.byKey(TestKeys.registerScreen));
      expect(Theme.of(context).brightness, brightness);
      expect(find.byKey(TestKeys.registerSubmit), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('reduced motion renders the form without throwing', (
    tester,
  ) async {
    useReducedMotion(tester);
    stubStatus(true);
    await pumpRegister(tester);

    expect(find.byKey(TestKeys.registerSubmit), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// Whether the keyed text field currently owns the keyboard focus.
bool _hasFocus(WidgetTester tester, Key key) =>
    tester.widget<TextField>(find.byKey(key)).focusNode?.hasFocus ?? false;

/// Leaves the keyed field the way a user does (tab/tap away), which is what
/// runs its blur rule. Uses the field's own focus node so the intent does not
/// depend on which other control happens to be on screen.
Future<void> blurField(WidgetTester tester, Key key) async {
  final node = tester.widget<TextField>(find.byKey(key)).focusNode;
  expect(node, isNotNull, reason: '$key must own a focus node');
  expect(
    node!.hasFocus,
    isTrue,
    reason: '$key must be focused before it can be left',
  );
  node.unfocus();
  await tester.pumpAndSettle();
}
