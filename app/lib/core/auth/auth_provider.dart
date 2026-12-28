import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config.dart';
import 'auth_storage_base.dart';

// `normalizeServerUrl` lives with the storage contract (the remembered-username
// key uses it) and stays visible to existing importers of this file.
export 'auth_storage_base.dart' show isSameServer, normalizeServerUrl;

/// What the client knows about the current session.
class AuthState {
  const AuthState({
    required this.baseUrl,
    this.token,
    this.username = '',
    this.role = '',
    this.rememberedUsername = '',
  });

  final String? token;
  final String username;

  /// `user` | `admin` from the login response. Display-only — never gates
  /// anything (the server re-checks the role from its DB on every request).
  /// Not persisted: after a restart it is refetched via `GET /api/v1/me`.
  final String role;
  final String baseUrl;

  /// The login form's pre-fill for [baseUrl]: the last username the SERVER
  /// confirmed (sign-in, registration, or a correct password with a pending
  /// account). Deliberately separate from [username], which is the signed-in
  /// identity and is cleared on sign-out; this one survives sign-out.
  final String rememberedUsername;

  bool get isAuthenticated => (token ?? '').isNotEmpty;

  AuthState copyWith({
    String? token,
    String? username,
    String? role,
    String? baseUrl,
    String? rememberedUsername,
    bool clearToken = false,
  }) => AuthState(
    token: clearToken ? null : (token ?? this.token),
    username: clearToken ? '' : (username ?? this.username),
    role: clearToken ? '' : (role ?? this.role),
    baseUrl: baseUrl ?? this.baseUrl,
    rememberedUsername: rememberedUsername ?? this.rememberedUsername,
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
      // Signing in never forgets the pre-fill; callers record a new one with
      // [rememberUsername] before (or after) this call.
      rememberedUsername: state.rememberedUsername,
    );
  }

  /// Records [username] as the login pre-fill for the current server: persists
  /// it and mirrors it into the state.
  ///
  /// ONLY call this after the server confirmed the credentials (sign-in,
  /// registration, or `account_pending`) — never after a `401`, a validation
  /// failure, or a network failure.
  Future<void> rememberUsername(String username) async {
    final name = username.trim();
    if (name.isEmpty) return;
    await _storage.saveRememberedUsername(state.baseUrl, name);
    state = state.copyWith(rememberedUsername: name);
  }

  /// Drops the login pre-fill for the current server when it names [username]
  /// (or when the name is unknown). Only for a deleted account; see [signOut].
  Future<void> forgetUsername(String username) async {
    final remembered = state.rememberedUsername;
    if (username.isNotEmpty && remembered != username) return;
    await _storage.saveRememberedUsername(state.baseUrl, '');
    state = state.copyWith(rememberedUsername: '');
  }

  /// Also the 401 handler: an expired or revoked token clears the session and
  /// the router redirect sends the user to `/login`.
  ///
  /// The remembered username is NOT session state: it survives this, so the
  /// login form still knows who was last signed in on this server.
  Future<void> signOut() async {
    await _storage.clearToken();
    if (state.isAuthenticated || state.username.isNotEmpty) {
      state = state.copyWith(clearToken: true);
    }
  }

  /// Points the app at [url]. A DIFFERENT server ends the session first: a
  /// token is only ever valid for, and only ever sent to, the server that issued
  /// it. The order matters twice. In storage, a crash between the two writes must
  /// not pair the old token with the new URL; in state, no rebuild may see both.
  ///
  /// Screens use `changeServer` (features/account), which also drops the caches.
  Future<void> setBaseUrl(String url) async {
    final normalized = normalizeServerUrl(url);
    if (!isSameServer(state.baseUrl, normalized)) await signOut();
    await _storage.saveBaseUrl(normalized);
    // Pointing at another server means another account history: re-resolve the
    // pre-fill from that server's entry instead of carrying the old one over.
    state = state.copyWith(
      baseUrl: normalized,
      rememberedUsername: _storage.getRememberedUsername(normalized) ?? '',
    );
  }

  void setUsername(String username) {
    state = state.copyWith(username: username);
  }
}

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
