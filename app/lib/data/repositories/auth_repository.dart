import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../domain/models/user_account.dart';

/// The result of a successful `POST /api/v1/login`.
typedef Session = ({
  String accessToken,
  String username,
  String role,
  int expiresIn,
});

/// The result of a successful `POST /api/v1/register`.
///
/// Deliberately carries no token: a self-registered account starts `pending`
/// and cannot sign in until an admin approves it, so the client must not hold
/// a session after registration. `status` is the server's account status
/// (expected `pending`).
typedef RegistrationResult = ({String username, String status});

/// Authentication calls.
///
/// `login`, `healthCheck`, `registrationStatus` and `register` run against an
/// origin the caller supplies (the one typed on the login screen — registration
/// happens before a session exists), so they build their own Dio instead of
/// using the session-bound [ApiClient]. Construction still goes through
/// `buildDio` in `core/api`, the only place a Dio is created.
class AuthRepository {
  AuthRepository(this._client);

  final ApiClient _client;

  Future<Session> login({
    required String baseUrl,
    required String username,
    required String password,
  }) async {
    final dio = buildDio(baseUrl);
    try {
      final response = await dio.post<dynamic>(
        '/api/v1/login',
        data: {'username': username, 'password': password},
      );
      final body = response.data;
      final map = body is Map ? Map<String, dynamic>.from(body) : const {};
      final user = map['user'];
      final userMap = user is Map ? Map<String, dynamic>.from(user) : const {};
      return (
        accessToken: map['access_token']?.toString() ?? '',
        username: userMap['username']?.toString() ?? '',
        role: userMap['role']?.toString() ?? '',
        expiresIn: (map['expires_in'] as num?)?.toInt() ?? 0,
      );
    } on DioException catch (e) {
      throw ApiException.fromDioException(e);
    }
  }

  /// `GET /api/v1/me` — the account the bearer token belongs to. The model
  /// parses defensively, so a server that only sends `username` still works.
  Future<UserAccount> me() async =>
      UserAccount.fromJson(await _client.getMap('/api/v1/me'));

  /// `POST /api/v1/me/delete` (204) — permanently deletes the caller's account.
  /// A wrong password is `403 bad_current_password` and deletes nothing.
  Future<void> deleteAccount(String currentPassword) => _client.postForEmpty(
    '/api/v1/me/delete',
    body: {'current_password': currentPassword},
  );

  /// `GET /healthz` — unauthenticated reachability probe. Returns the server
  /// version, or throws when the origin is unreachable or unhealthy.
  Future<String> healthCheck(String baseUrl) async {
    final dio = buildDio(baseUrl);
    try {
      final response = await dio.get<dynamic>('/healthz');
      final body = response.data;
      if (body is Map && body['ok'] == true) {
        return body['version']?.toString() ?? '';
      }
      throw ApiException('Server did not report a healthy state');
    } on DioException catch (e) {
      throw ApiException.fromDioException(e);
    }
  }

  /// `GET /api/v1/registration/status` — public, unauthenticated, and always
  /// answered. The single truthful source for "an administrator disabled
  /// registration": a 404 from `/register` cannot tell that apart from a wrong
  /// server URL, so the disabled screen must be driven by this read only.
  ///
  /// Throws [ApiException] when the answer cannot be obtained; callers must
  /// render that as a connection problem, never as "registration is disabled".
  Future<bool> registrationStatus(String baseUrl) async {
    final dio = buildDio(baseUrl);
    try {
      final response = await dio.get<dynamic>('/api/v1/registration/status');
      final body = response.data;
      final enabled = body is Map ? body['enabled'] : null;
      if (enabled is! bool) {
        throw ApiException('Server did not report registration availability');
      }
      return enabled;
    } on DioException catch (e) {
      throw ApiException.fromDioException(e);
    }
  }

  /// `POST /api/v1/register` — creates a `pending` account.
  ///
  /// Sent on a fresh, token-less Dio: registration is a public call, so an
  /// existing session's bearer token must never leak into it. Nothing is
  /// stored here; the account cannot sign in until an admin approves it.
  Future<RegistrationResult> register({
    required String baseUrl,
    required String username,
    required String password,
    String? email,
  }) async {
    final dio = buildDio(baseUrl);
    final address = email?.trim() ?? '';
    try {
      final response = await dio.post<dynamic>(
        '/api/v1/register',
        data: {
          'username': username,
          'password': password,
          // Omitted rather than sent empty: the server treats the field as
          // optional and validates it when present.
          if (address.isNotEmpty) 'email': address,
        },
      );
      final body = response.data;
      final map = body is Map ? Map<String, dynamic>.from(body) : const {};
      return (
        username: map['username']?.toString() ?? username,
        status: map['status']?.toString() ?? 'pending',
      );
    } on DioException catch (e) {
      throw ApiException.fromDioException(e);
    }
  }
}

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(ref.watch(apiClientProvider)),
);

/// The signed-in account. Served straight from the session when the login
/// response already carried a username AND role; otherwise refetched from
/// `GET /api/v1/me` (after a restart only the token was persisted).
///
/// A 401 has already signed the session out (and surfaced the reason via
/// [sessionNoticeProvider]), so it degrades to `null`. Any other failure is a
/// transient load error and is rethrown: callers such as the admin gate must
/// show "failed to load + Retry", never a false "not an administrator".
final currentAccountProvider = FutureProvider.autoDispose<UserAccount?>((
  ref,
) async {
  if (!ref.watch(isLoggedInProvider)) return null;
  final session = ref.watch(authStateProvider);
  if (session.username.isNotEmpty && session.role.isNotEmpty) {
    return UserAccount(username: session.username, role: session.role);
  }
  try {
    return await ref.watch(authRepositoryProvider).me();
  } on ApiException catch (e) {
    if (e.isUnauthorized) return null;
    rethrow;
  }
});

/// The signed-in username. Known immediately after login; otherwise derived
/// from [currentAccountProvider].
final currentUsernameProvider = FutureProvider.autoDispose<String>((ref) async {
  final known = ref.watch(authStateProvider).username;
  if (known.isNotEmpty) return known;
  final account = await ref.watch(currentAccountProvider.future);
  return account?.username ?? '';
});
