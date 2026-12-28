import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../data/repositories/auth_repository.dart';

/// What a sign-in attempt produced. The screen navigates on this, never on the
/// server's message text: `account_pending` is the only code that opens the
/// approval-pending screen.
enum LoginOutcome {
  /// `200` + token: the session is live.
  signedIn,

  /// `403 account_pending`: the password was correct (the server only reveals
  /// this after verifying it), but no token was issued. The username is worth
  /// remembering; the user belongs on the approval-pending screen.
  pending,

  /// `403 email_unconfirmed`: the password was correct, but the address still has
  /// to be proven with the code from the sign-up email.
  unconfirmed,

  /// Anything else: show the error and stay on the login screen.
  failed,
}

/// Riverpod 3: `StateProvider` was removed; use Notifier-based providers.
class LoginState {
  const LoginState({this.busy = false, this.error, this.notice});

  final bool busy;

  /// Why signing in or probing the server failed. Safe to show verbatim.
  final String? error;

  /// Result of a successful "Test connection".
  final String? notice;

  LoginState copyWith({bool? busy, String? error, String? notice}) =>
      LoginState(busy: busy ?? this.busy, error: error, notice: notice);
}

class LoginController extends Notifier<LoginState> {
  @override
  LoginState build() => const LoginState();

  /// `POST /api/v1/login`, then persists the token. Returns a [LoginOutcome]
  /// so the screen can route: signed in → `/today`, pending → the approval
  /// screen, failed → stay put with the error.
  Future<LoginOutcome> signIn({
    required String username,
    required String password,
  }) async {
    final name = username.trim();
    if (name.isEmpty || password.isEmpty) {
      state = const LoginState(error: 'Enter your username and password');
      return LoginOutcome.failed;
    }

    // A new attempt supersedes any "why you were signed out" notice.
    ref.read(sessionNoticeProvider.notifier).clear();
    state = const LoginState(busy: true);
    final baseUrl = ref.read(authStateProvider).baseUrl;
    try {
      final session = await ref
          .read(authRepositoryProvider)
          .login(baseUrl: baseUrl, username: name, password: password);
      // The server verified these credentials, so this is a valid pre-fill.
      await ref.read(authStateProvider.notifier).rememberUsername(name);
      await ref
          .read(authStateProvider.notifier)
          .signIn(
            baseUrl: baseUrl,
            token: session.accessToken,
            username: session.username,
            role: session.role,
          );
      state = const LoginState();
      return LoginOutcome.signedIn;
    } on ApiException catch (e) {
      // `account_pending` is returned only after the password was verified.
      // Routing keys off the stable code — never the message, which is free to
      // change — and no token exists, so the session stays signed out.
      if (e.code == 'account_pending') {
        // Credentials were verified, so this username is worth remembering —
        // but a device-store failure must not stop the user from reaching the
        // screen that explains what happens next.
        try {
          await ref.read(authStateProvider.notifier).rememberUsername(name);
        } catch (_) {
          // Ignored: remembering is a convenience, not part of the outcome.
        }
        state = const LoginState();
        return LoginOutcome.pending;
      }
      if (e.code == 'email_unconfirmed') {
        state = const LoginState();
        return LoginOutcome.unconfirmed;
      }
      // 401 = bad credentials; the other 403 (account_suspended) carries a
      // server message meant for the user, so only the 401 is replaced with
      // the generic wording. Neither one goes to the pending screen.
      state = LoginState(
        error: e.isUnauthorized ? 'Invalid username or password' : e.message,
      );
      return LoginOutcome.failed;
    }
  }

  /// `GET /healthz` against the configured origin — the self-hosting sanity
  /// check, kept as a secondary action.
  Future<void> testConnection() async {
    state = const LoginState(busy: true);
    final baseUrl = ref.read(authStateProvider).baseUrl;
    try {
      final version = await ref
          .read(authRepositoryProvider)
          .healthCheck(baseUrl);
      state = LoginState(
        notice: version.isEmpty
            ? 'Server reachable'
            : 'Server reachable · v$version',
      );
    } on ApiException catch (e) {
      state = LoginState(error: e.message);
    }
  }
}

final loginControllerProvider = NotifierProvider<LoginController, LoginState>(
  LoginController.new,
);
