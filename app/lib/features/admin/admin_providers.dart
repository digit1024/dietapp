import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../data/repositories/admin_repository.dart';
import '../../domain/models/admin_user.dart';
import '../../domain/models/mail_status.dart';
import '../../domain/models/recipe.dart';
import '../../domain/models/registration_flag.dart';

/// The per-page list providers. Each is a `family` keyed by page number; a
/// refresh is `ref.invalidate(provider(page))`, and a mutation invalidates the
/// family root so every visible page refetches.
final adminUsersProvider = FutureProvider.autoDispose
    .family<AdminUserPage, int>(
      (ref, page) => ref.watch(adminRepositoryProvider).listUsers(page: page),
    );

final adminAuditProvider = FutureProvider.autoDispose.family<AuditPage, int>(
  (ref, page) => ref.watch(adminRepositoryProvider).listAudit(page: page),
);

final adminRecipesProvider = FutureProvider.autoDispose
    .family<AdminRecipePage, int>(
      (ref, page) => ref.watch(adminRepositoryProvider).listRecipes(page: page),
    );

/// The instance-wide self-registration flag (`GET /api/v1/admin/registration`).
///
/// The admin card renders only this server-confirmed value: a toggle calls
/// `AdminActions.setRegistrationFlag`, which invalidates this provider, so the
/// refetch — not the requested value — is what the switch ends up showing.
final adminRegistrationProvider = FutureProvider.autoDispose<RegistrationFlag>(
  (ref) => ref.watch(adminRepositoryProvider).getRegistrationFlag(),
);

/// Outgoing mail. An older server has no such page; that reads as an error, which
/// the panel simply does not show.
final adminMailProvider = FutureProvider.autoDispose<MailStatus>(
  (ref) => ref.watch(adminRepositoryProvider).mailStatus(),
);

/// Resolve one shared recipe by id from the paged admin list: the admin API
/// has no single-recipe GET, so a deep link (web reload/bookmark) with no
/// `extra` must page until it finds the row. Throws [SharedRecipeNotFound] when
/// the id is absent from the whole library — the editor then shows an error
/// instead of silently defaulting to a create form.
const _adminRecipeLookupPageSize = 100; // the server's MAX_LIMIT

final adminRecipeByIdProvider = FutureProvider.autoDispose.family<Recipe, int>((
  ref,
  id,
) async {
  final repository = ref.watch(adminRepositoryProvider);
  var page = 1;
  while (true) {
    final result = await repository.listRecipes(
      page: page,
      limit: _adminRecipeLookupPageSize,
    );
    for (final recipe in result.items) {
      if (recipe.id == id) return recipe;
    }
    if (result.items.isEmpty ||
        page * _adminRecipeLookupPageSize >= result.total) {
      throw SharedRecipeNotFound(id);
    }
    page++;
  }
});

/// The id a shared-recipe UI link pointed at is not in the library (or not a
/// global recipe at all). Its message is safe to show verbatim.
class SharedRecipeNotFound implements Exception {
  const SharedRecipeNotFound(this.id);

  final int id;

  @override
  String toString() =>
      'Shared meal #$id could not be found. Open it from the shared library.';
}

/// Outcome of an admin mutation: on failure, the server's refusal verbatim
/// (403 not-admin, 409 conflict, 422 validation). Forms keep their own local
/// in-flight state, so there is no shared `busy` flag to read here.
class AdminActionState {
  const AdminActionState({this.error});

  final String? error;
}

/// Every account/global-recipe mutation lives here. Successful actions
/// invalidate the list they change (with `ref.invalidate`, never `ref.refresh`)
/// so the UI reflects the server's answer without a stale flash.
class AdminActions extends Notifier<AdminActionState> {
  @override
  AdminActionState build() => const AdminActionState();

  Future<AdminUser?> _userAction(Future<AdminUser> Function() run) async {
    try {
      final user = await run();
      ref.invalidate(adminUsersProvider);
      state = const AdminActionState();
      return user;
    } on ApiException catch (e) {
      state = AdminActionState(error: e.message);
      return null;
    }
  }

  Future<AdminUser?> createUser({
    required String username,
    required String password,
    String? email,
    String role = 'user',
  }) => _userAction(
    () => ref
        .read(adminRepositoryProvider)
        .createUser(
          username: username,
          password: password,
          email: email,
          role: role,
        ),
  );

  Future<AdminUser?> approve(int id) =>
      _userAction(() => ref.read(adminRepositoryProvider).approveUser(id));

  Future<AdminUser?> suspend(int id, {required String reason}) => _userAction(
    () => ref.read(adminRepositoryProvider).suspendUser(id, reason: reason),
  );

  Future<AdminUser?> reactivate(int id) =>
      _userAction(() => ref.read(adminRepositoryProvider).reactivateUser(id));

  Future<AdminUser?> setRole(int id, String role) =>
      _userAction(() => ref.read(adminRepositoryProvider).setRole(id, role));

  Future<AdminUser?> setQuota(int id, int? maxPrivateRecipes) => _userAction(
    () => ref.read(adminRepositoryProvider).setQuota(id, maxPrivateRecipes),
  );

  Future<AdminUser?> resetPassword(int id, {required String password}) =>
      _userAction(
        () => ref
            .read(adminRepositoryProvider)
            .resetPassword(id, password: password),
      );

  Future<Recipe?> _recipeAction(Future<Recipe> Function() run) async {
    try {
      final recipe = await run();
      ref.invalidate(adminRecipesProvider);
      ref.invalidate(adminRecipeByIdProvider);
      state = const AdminActionState();
      return recipe;
    } on ApiException catch (e) {
      state = AdminActionState(error: e.message);
      return null;
    }
  }

  Future<Recipe?> createRecipe(Recipe recipe) => _recipeAction(
    () => ref.read(adminRepositoryProvider).createRecipe(recipe),
  );

  Future<Recipe?> updateRecipe(int id, Recipe recipe) => _recipeAction(
    () => ref.read(adminRepositoryProvider).updateRecipe(id, recipe),
  );

  Future<bool> deleteRecipe(int id) async {
    try {
      await ref.read(adminRepositoryProvider).deleteRecipe(id);
      ref.invalidate(adminRecipesProvider);
      ref.invalidate(adminRecipeByIdProvider);
      state = const AdminActionState();
      return true;
    } on ApiException catch (e) {
      state = AdminActionState(error: e.message);
      return false;
    }
  }

  /// Enable or disable self-registration. Returns the state the server
  /// confirmed, or null when the call failed (the message is in [state]).
  ///
  /// The card re-reads [adminRegistrationProvider] for its switch and the audit
  /// log for the entry the server writes, so neither keeps a stale answer.
  Future<RegistrationFlag?> setRegistrationFlag(
    bool enabled, {
    bool? automatic,
  }) async {
    try {
      final confirmed = await ref
          .read(adminRepositoryProvider)
          .setRegistrationFlag(enabled, automatic: automatic);
      ref.invalidate(adminRegistrationProvider);
      ref.invalidate(adminAuditProvider);
      state = const AdminActionState();
      return confirmed;
    } on ApiException catch (e) {
      state = AdminActionState(error: e.message);
      return null;
    }
  }
}

final adminActionsProvider = NotifierProvider<AdminActions, AdminActionState>(
  AdminActions.new,
);
