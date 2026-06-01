import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/env.dart';
import 'auth_storage_base.dart';

class AuthState {
  const AuthState({
    this.apiKey,
    this.baseUrl = kDefaultApiBaseUrl,
    this.isLoading = true,
  });

  final String? apiKey;
  final String baseUrl;
  final bool isLoading;

  /// Logged in when a server URL is configured (API key optional if backend allows).
  bool get isAuthenticated =>
      !isLoading && baseUrl.trim().isNotEmpty;

  AuthState copyWith({
    String? apiKey,
    String? baseUrl,
    bool? isLoading,
    bool clearApiKey = false,
  }) {
    return AuthState(
      apiKey: clearApiKey ? null : (apiKey ?? this.apiKey),
      baseUrl: baseUrl ?? this.baseUrl,
      isLoading: isLoading ?? this.isLoading,
    );
  }
}

class AuthNotifier extends StateNotifier<AuthState> {
  AuthNotifier(this._storage, {AuthState? initialState})
      : super(initialState ?? const AuthState()) {
    if (initialState == null) {
      _load();
    }
  }

  final AuthStorageBase _storage;

  Future<void> _load() async {
    final key = await _storage.getApiKey();
    final baseUrl = _storage.getBaseUrl();
    state = AuthState(apiKey: key, baseUrl: baseUrl, isLoading: false);
  }

  Future<void> saveCredentials({
    required String baseUrl,
    String? apiKey,
  }) async {
    final normalized = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    await _storage.saveBaseUrl(normalized);
    if (apiKey != null && apiKey.isNotEmpty) {
      await _storage.saveApiKey(apiKey.trim());
    }
    state = AuthState(
      apiKey: apiKey ?? state.apiKey,
      baseUrl: normalized,
      isLoading: false,
    );
  }

  Future<void> setApiKey(String apiKey) async {
    await _storage.saveApiKey(apiKey.trim());
    state = state.copyWith(apiKey: apiKey.trim());
  }

  Future<void> disconnect() async {
    await _storage.clearAll();
    state = const AuthState(isLoading: false);
  }
}

final authStorageProvider = Provider<AuthStorageBase>((ref) {
  throw UnimplementedError('Override authStorageProvider in main()');
});

final authStateProvider =
    StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  return AuthNotifier(ref.watch(authStorageProvider));
});
