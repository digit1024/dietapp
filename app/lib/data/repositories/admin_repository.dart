import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/admin_user.dart';
import '../../domain/models/audit_entry.dart';
import '../../domain/models/mail_status.dart';
import '../../domain/models/recipe.dart';
import '../../domain/models/registration_flag.dart';

/// A page of admin accounts (`GET /api/v1/admin/users`).
typedef AdminUserPage = ({int total, List<AdminUser> items});

/// A page of audit rows (`GET /api/v1/admin/audit-log`).
typedef AuditPage = ({int total, List<AuditEntry> items});

/// A page of the shared/global recipe library (`GET /api/v1/admin/templates`).
typedef AdminRecipePage = ({int total, List<Recipe> items});

/// The admin-only API (`/api/v1/admin/*`, docs/STACK.md §4).
///
/// This repository is intentionally narrow: account management, the global
/// (owner-less) recipe library, and the audit feed. It exposes NO call that can
/// read a user's meals or settings — the admin-never-sees-user-data invariant
/// is enforced server-side and this client never asks.
class AdminRepository {
  AdminRepository(this._client);

  final ApiClient _client;

  // --- Accounts -------------------------------------------------------------

  Future<AdminUserPage> listUsers({int page = 1, int limit = 20}) async {
    final body = await _client.getMap(
      '/api/v1/admin/users',
      queryParameters: {'page': page, 'limit': limit},
    );
    return _userPage(body);
  }

  Future<AdminUser> createUser({
    required String username,
    required String password,
    String? email,
    String role = 'user',
  }) async => AdminUser.fromJson(
    await _client.postMap(
      '/api/v1/admin/users',
      body: {
        'username': username,
        'password': password,
        if (email != null && email.isNotEmpty) 'email': email,
        'role': role,
      },
    ),
  );

  Future<AdminUser> approveUser(int id) async => AdminUser.fromJson(
    await _client.postMap('/api/v1/admin/users/$id/approve'),
  );

  /// The reason is required by the server (1–500 chars) and lands in the audit
  /// log; `ApiException` (422) is surfaced verbatim if it is missing.
  Future<AdminUser> suspendUser(int id, {required String reason}) async =>
      AdminUser.fromJson(
        await _client.postMap(
          '/api/v1/admin/users/$id/suspend',
          body: {'reason': reason},
        ),
      );

  Future<AdminUser> reactivateUser(int id) async => AdminUser.fromJson(
    await _client.postMap('/api/v1/admin/users/$id/reactivate'),
  );

  Future<AdminUser> setRole(int id, String role) async => AdminUser.fromJson(
    await _client.postMap('/api/v1/admin/users/$id/role', body: {'role': role}),
  );

  /// `maxPrivateRecipes == null` clears the override back to the instance
  /// default. The field is always sent (the server requires the key), so
  /// "unset" and "leave unchanged" cannot be confused.
  Future<AdminUser> setQuota(int id, int? maxPrivateRecipes) async =>
      AdminUser.fromJson(
        await _client.postMap(
          '/api/v1/admin/users/$id/quota',
          body: {'max_private_recipes': maxPrivateRecipes},
        ),
      );

  Future<AdminUser> resetPassword(int id, {required String password}) async =>
      AdminUser.fromJson(
        await _client.postMap(
          '/api/v1/admin/users/$id/password',
          body: {'password': password},
        ),
      );

  // --- Audit ----------------------------------------------------------------

  Future<AuditPage> listAudit({int page = 1, int limit = 20}) async {
    final body = await _client.getMap(
      '/api/v1/admin/audit-log',
      queryParameters: {'page': page, 'limit': limit},
    );
    final items = ((body['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => AuditEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return (total: _totalOf(body, items.length), items: items);
  }

  // --- Self-registration ----------------------------------------------------

  /// Whether the instance currently accepts sign-ups
  /// (`GET /api/v1/admin/registration`).
  Future<RegistrationFlag> getRegistrationFlag() async =>
      RegistrationFlag.fromJson(
        await _client.getMap('/api/v1/admin/registration'),
      );

  /// Enables or disables self-registration and returns the state the server
  /// resolved afterwards (`POST /api/v1/admin/registration`). The server wins:
  /// the card renders this answer, never the requested one.
  ///
  /// [automatic] changes the approval mode; null leaves it alone (and is the
  /// only thing an older server understands).
  Future<RegistrationFlag> setRegistrationFlag(
    bool enabled, {
    bool? automatic,
  }) async => RegistrationFlag.fromJson(
    await _client.postMap(
      '/api/v1/admin/registration',
      body: {
        'enabled': enabled,
        if (automatic != null) 'approval': automatic ? 'automatic' : 'manual',
      },
    ),
  );

  // --- Outgoing mail --------------------------------------------------------

  Future<MailStatus> mailStatus() async =>
      MailStatus.fromJson(await _client.getMap('/api/v1/admin/mail'));

  /// Sends one mail to the acting admin's own address and waits for the result.
  Future<void> sendTestMail() =>
      _client.postForEmpty('/api/v1/admin/mail/test');

  // --- Global (shared) recipes ---------------------------------------------

  Future<AdminRecipePage> listRecipes({int page = 1, int limit = 20}) async {
    final body = await _client.getMap(
      '/api/v1/admin/templates',
      queryParameters: {'page': page, 'limit': limit},
    );
    final items = ((body['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Recipe.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return (total: _totalOf(body, items.length), items: items);
  }

  Future<Recipe> createRecipe(Recipe recipe) async => Recipe.fromJson(
    await _client.postMap(
      '/api/v1/admin/templates',
      body: recipe.toCreateJson(),
    ),
  );

  Future<Recipe> updateRecipe(int id, Recipe recipe) async => Recipe.fromJson(
    await _client.putMap(
      '/api/v1/admin/templates/$id',
      body: recipe.toUpdateJson(),
    ),
  );

  Future<void> deleteRecipe(int id) =>
      _client.deleteForEmpty('/api/v1/admin/templates/$id');

  AdminUserPage _userPage(Map<String, dynamic> body) {
    final items = ((body['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => AdminUser.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return (total: _totalOf(body, items.length), items: items);
  }

  int _totalOf(Map<String, dynamic> body, int fallback) =>
      (body['total'] as num?)?.toInt() ?? fallback;
}

final adminRepositoryProvider = Provider<AdminRepository>(
  (ref) => AdminRepository(ref.watch(apiClientProvider)),
);
