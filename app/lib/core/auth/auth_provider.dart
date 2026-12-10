import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config.dart';
import 'auth_storage_base.dart';

/// What the client knows about the current session.
class AuthState {
  const AuthState({
    required this.baseUrl,
    this.token,
    this.username = '',
    this.role = '',
  });

  final String? token;
  final String username;

  /// `user` | `admin` from the login response. Display-only — never gates
  /// anything (the server re-checks the role from its DB on every request).
  /// Not persisted: after a restart it is refetched via `GET /api/v1/me`.
  final String role;
  final String baseUrl;

  bool get isAuthenticated => (token ?? '').isNotEmpty;

  AuthState copyWith({
    String? token,
    String? username,
    String? role,
    String? baseUrl,
    bool clearToken = false,
  }) => AuthState(
    token: clearToken ? null : (token ?? this.token),
    username: clearToken ? '' : (username ?? this.username),
    role: clearToken ? '' : (role ?? this.role),
    baseUrl: baseUrl ?? this.baseUrl,
  );
}

/// Riverpod 3: `StateNotifierProvider` is gone, so the session is a `Notifier`.
///
/// The initial value is read from storage in `bootstrapApp()` *before*
/// `runApp` and injected through the constructor, which keeps `build()`
/// synchronous — the router never has to wait for a loading state.
class AuthNotifier extends Notifier<AuthState> {
  AuthNotifier([this._initial]);

  final AuthState? _initial;

  @override
  AuthState build() => _initial ?? AuthState(baseUrl: AppConfig.defaultServer);

  AuthStorageBase get _storage => ref.read(authStorageProvider);

  Future<void> signIn({
    required String baseUrl,
    required String token,
    String username = '',
    String role = '',
  }) async {
    final normalized = normalizeServerUrl(baseUrl);
    await _storage.saveBaseUrl(normalized);
    await _storage.saveToken(token);
    state = AuthState(
      baseUrl: normalized,
      token: token,
      username: username,
      role: role,
    );
  }

  /// Also the 401 handler: an expired or revoked token clears the session and
  /// the router redirect sends the user to `/login`.
  Future<void> signOut() async {
    await _storage.clearToken();
    if (state.isAuthenticated || state.username.isNotEmpty) {
      state = state.copyWith(clearToken: true);
    }
  }

  Future<void> setBaseUrl(String url) async {
    final normalized = normalizeServerUrl(url);
    await _storage.saveBaseUrl(normalized);
    state = state.copyWith(baseUrl: normalized);
  }

  void setUsername(String username) {
    state = state.copyWith(username: username);
  }
}

/// Trims and drops trailing slashes so `http://host/` and `http://host` build
/// the same request URLs.
String normalizeServerUrl(String url) =>
    url.trim().replaceAll(RegExp(r'/+$'), '');

/// Overridden in `bootstrapApp()` with a real store and in tests with
/// `MemoryAuthStorage`.
final authStorageProvider = Provider<AuthStorageBase>((ref) {
  throw UnimplementedError('authStorageProvider must be overridden');
});

final authStateProvider = NotifierProvider<AuthNotifier, AuthState>(
  AuthNotifier.new,
);

final isLoggedInProvider = Provider<bool>(
  (ref) => ref.watch(authStateProvider).isAuthenticated,
);

/// Why the session ended, when the SERVER ended it: a 401 with an envelope
/// message (e.g. "Account suspended" after an admin banned the account while
/// a valid token was on this device). The API client sets it as it signs the
/// session out; the login screen renders it once and the next sign-in
/// attempt clears it — so the user sees an explanation instead of a silent
/// bounce back to /login (or worse, a 401 retry loop).
class SessionNotice extends Notifier<String?> {
  SessionNotice([this._initial]);

  final String? _initial;

  @override
  String? build() => _initial;

  void show(String message) => state = message;

  void clear() => state = null;
}

final sessionNoticeProvider = NotifierProvider<SessionNotice, String?>(
  SessionNotice.new,
);
