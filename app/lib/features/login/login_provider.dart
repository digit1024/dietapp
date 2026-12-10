import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../data/repositories/auth_repository.dart';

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

  /// `POST /api/v1/login`, then persists the token. Returns true on success so
  /// the screen can navigate.
  Future<bool> signIn({
    required String username,
    required String password,
  }) async {
    final name = username.trim();
    if (name.isEmpty || password.isEmpty) {
      state = const LoginState(error: 'Enter your username and password');
      return false;
    }

    // A new attempt supersedes any "why you were signed out" notice.
    ref.read(sessionNoticeProvider.notifier).clear();
    state = const LoginState(busy: true);
    final baseUrl = ref.read(authStateProvider).baseUrl;
    try {
      final session = await ref
          .read(authRepositoryProvider)
          .login(baseUrl: baseUrl, username: name, password: password);
      await ref
          .read(authStateProvider.notifier)
          .signIn(
            baseUrl: baseUrl,
            token: session.accessToken,
            username: session.username,
            role: session.role,
          );
      state = const LoginState();
      return true;
    } on ApiException catch (e) {
      // 401 = bad credentials; 403 account_pending/account_suspended carry a
      // server message meant for the user ("Account pending approval"), so
      // only the 401 is replaced with the generic wording.
      state = LoginState(
        error: e.isUnauthorized ? 'Invalid username or password' : e.message,
      );
      return false;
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
