import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_exception.dart';
import '../../domain/models/user_account.dart';
import '../../core/auth/auth_provider.dart';

/// Everything that needs a code from an email: confirming a new account, a
/// forgotten password, and the address in Settings.
///
/// The calls that take a `baseUrl` are public and run on a token-less Dio, like
/// signing in. The others belong to the signed-in account.
class AccountEmailRepository {
  AccountEmailRepository(this._client);

  final ApiClient _client;

  /// The mails exist in English and Polish; the server falls back to English.
  String get _language => PlatformDispatcher.instance.locale.languageCode;

  Future<Map<String, dynamic>> _post(
    String baseUrl,
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      final response = await buildDio(baseUrl)
          .post<dynamic>('/api/v1$path', data: body);
      final data = response.data;
      return data is Map ? Map<String, dynamic>.from(data) : {};
    } on DioException catch (e) {
      throw ApiException.fromDioException(e);
    }
  }

  /// `POST /register` on a server that wants a proven address. The account can
  /// do nothing until [confirmSignup].
  Future<void> register({
    required String baseUrl,
    required String username,
    required String password,
    required String email,
  }) => _post(baseUrl, '/register', {
    'username': username,
    'password': password,
    'email': email.trim(),
    // Tells the server that this app has a place to type the code in.
    'email_code': true,
    'language': _language,
  });

  /// Returns the account's status: `active`, or `pending` when an administrator
  /// still has to approve it.
  Future<String> confirmSignup({
    required String baseUrl,
    required String username,
    required String password,
    required String code,
  }) async {
    final body = await _post(baseUrl, '/registration/confirm', {
      'username': username,
      'password': password,
      'code': code,
    });
    return body['status']?.toString() ?? 'pending';
  }

  Future<void> resendSignupCode({
    required String baseUrl,
    required String username,
    required String password,
  }) => _post(baseUrl, '/registration/resend', {
    'username': username,
    'password': password,
    'language': _language,
  });

  /// Always succeeds, whether or not [email] has an account.
  Future<void> requestPasswordReset({
    required String baseUrl,
    required String email,
  }) => _post(baseUrl, '/password-reset', {
    'email': email.trim(),
    'language': _language,
  });

  /// Returns the username the address belongs to.
  Future<String> confirmPasswordReset({
    required String baseUrl,
    required String email,
    required String code,
    required String newPassword,
  }) async {
    final body = await _post(baseUrl, '/password-reset/confirm', {
      'email': email.trim(),
      'code': code,
      'new_password': newPassword,
    });
    return body['username']?.toString() ?? '';
  }

  /// The signed-in account with its address.
  Future<UserAccount> account() async =>
      UserAccount.fromJson(await _client.getMap('/api/v1/me'));

  /// Sends a code to the NEW address.
  Future<void> requestEmailChange({
    required String email,
    required String currentPassword,
  }) => _client.postForEmpty(
    '/api/v1/me/email',
    body: {
      'email': email.trim(),
      'current_password': currentPassword,
      'language': _language,
    },
  );

  Future<void> confirmEmailChange(String code) =>
      _client.postForEmpty('/api/v1/me/email/confirm', body: {'code': code});
}

final accountEmailRepositoryProvider = Provider<AccountEmailRepository>(
  (ref) => AccountEmailRepository(ref.watch(apiClientProvider)),
);

/// The address shown in Settings. Null without a session.
final accountEmailProvider = FutureProvider.autoDispose<UserAccount?>((
  ref,
) async {
  if (!ref.watch(isLoggedInProvider)) return null;
  return ref.watch(accountEmailRepositoryProvider).account();
});
