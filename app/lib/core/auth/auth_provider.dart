import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config.dart';
import 'auth_storage_base.dart';

/// What the client knows about the current session.
class AuthState {
  const AuthState({required this.baseUrl, this.token, this.username = ''});

  final String? token;
  final String username;
  final String baseUrl;

  bool get isAuthenticated => (token ?? '').isNotEmpty;

  AuthState copyWith({
    String? token,
    String? username,
    String? baseUrl,
    bool clearToken = false,
  }) => AuthState(
    token: clearToken ? null : (token ?? this.token),
    username: clearToken ? '' : (username ?? this.username),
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
  }) async {
    final normalized = normalizeServerUrl(baseUrl);
    await _storage.saveBaseUrl(normalized);
    await _storage.saveToken(token);
    state = AuthState(
      baseUrl: normalized,
      token: token,
      username: username,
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
