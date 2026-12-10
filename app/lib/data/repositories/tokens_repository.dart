import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/personal_access_token.dart';

/// The caller's Personal Access Tokens (`/api/v1/me/tokens`, docs/STACK.md §4).
///
/// Every call goes through [ApiClient], so a failure arrives as an `ApiException`
/// carrying the server's stable `code` (`bad_current_password`,
/// `token_limit_exceeded`, `rate_limited`, `validation_error`, …) plus the HTTP
/// status — that is what lets the UI distinguish a wrong current password from a
/// limit hit. The token surface is user-only; there is no admin token call.
class TokensRepository {
  TokensRepository(this._client);

  final ApiClient _client;

  /// A page of the caller's tokens, newest first. Revoked rows are retained and
  /// returned with `active: false`, so the list is what history is built from.
  Future<PersonalAccessTokenPage> list({int page = 1, int limit = 50}) async =>
      PersonalAccessTokenPage.fromJson(
        await _client.getMap(
          '/api/v1/me/tokens',
          queryParameters: {'page': page, 'limit': limit},
        ),
      );

  /// Mints a token and returns it WITH the one-time plaintext `token`. The
  /// current password is required re-auth; `current_password` is the wire key.
  Future<PersonalAccessTokenCreated> create({
    required String name,
    required String currentPassword,
  }) async => PersonalAccessTokenCreated.fromJson(
    await _client.postMap(
      '/api/v1/me/tokens',
      body: {'name': name, 'current_password': currentPassword},
    ),
  );

  /// Revokes one of the caller's tokens (204). A foreign/nonexistent id is a 404;
  /// revoking an already-revoked token is idempotent.
  Future<void> revoke(int id) =>
      _client.deleteForEmpty('/api/v1/me/tokens/$id');

  /// Revokes every active token and returns how many were actually revoked.
  Future<int> revokeAll() async {
    final body = await _client.postMap('/api/v1/me/tokens/revoke-all');
    final value = body['revoked'];
    return value is num ? value.toInt() : 0;
  }
}

final tokensRepositoryProvider = Provider<TokensRepository>(
  (ref) => TokensRepository(ref.watch(apiClientProvider)),
);
