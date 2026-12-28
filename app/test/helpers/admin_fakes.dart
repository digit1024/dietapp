import 'dart:async';

import 'package:dietapp/data/repositories/admin_repository.dart';
import 'package:dietapp/domain/models/admin_user.dart';
import 'package:dietapp/domain/models/audit_entry.dart';
import 'package:dietapp/domain/models/mail_status.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/domain/models/registration_flag.dart';

/// An [AdminUser] fixture builder.
AdminUser adminUser({
  int id = 1,
  String username = 'alice',
  String? email = 'alice@example.com',
  String role = 'user',
  String status = 'active',
  int? maxPrivateRecipes,
  int mealCount = 0,
  String setup = '',
  String? createdAt = '2026-12-01T09:00:00',
}) => AdminUser(
  id: id,
  username: username,
  email: email,
  role: role,
  status: status,
  createdAt: createdAt,
  approvedAt: status == 'pending' ? null : createdAt,
  suspendedAt: status == 'suspended' ? createdAt : null,
  maxPrivateRecipes: maxPrivateRecipes,
  mealCount: mealCount,
  setup: setup,
);

/// An [AuditEntry] fixture builder.
AuditEntry auditEntry({
  int id = 1,
  String action = 'user.approve',
  String? actor = 'admin',
  String? target = 'alice',
  String? detail,
}) => AuditEntry(
  id: id,
  actorUserId: actor == null ? null : 1,
  actorUsername: actor,
  action: action,
  targetUserId: target == null ? null : 2,
  targetUsername: target,
  detail: detail,
  createdAt: '2026-12-10T12:00:00',
);

/// In-memory admin repository that records every payload so widget tests can
/// assert exactly what the UI sent. Failures are injected per method.
class FakeAdminRepository implements AdminRepository {
  FakeAdminRepository({
    List<AdminUser>? users,
    List<AuditEntry>? audit,
    List<Recipe>? recipes,
    this.registrationEnabled = false,
  }) : users = users ?? [],
       audit = audit ?? [],
       recipes = recipes ?? [];

  List<AdminUser> users;
  List<AuditEntry> audit;
  List<Recipe> recipes;

  int listUsersCalls = 0;
  int lastUsersPage = 0;
  int listAuditCalls = 0;
  int listRecipesCalls = 0;
  int lastRecipesPage = 0;
  int lastRecipesLimit = 0;

  Object? listUsersError;
  Object? listAuditError;
  Object? listRecipesError;
  Object? actionError;

  NewUserCall? createdUser;

  // Recorded payloads.
  int? approvedId;
  int? suspendedId;
  String? suspendedReason;
  int? reactivatedId;
  int? roleId;
  String? roleValue;
  int? quotaId;
  int? quotaValue;
  bool quotaCalled = false;
  int? passwordId;
  String? passwordValue;

  Recipe? createdRecipe;
  int? updatedRecipeId;
  Recipe? updatedRecipe;
  int? deletedRecipeId;

  MailStatus mail = const MailStatus();
  Object? mailTestError;
  int mailTests = 0;

  @override
  Future<MailStatus> mailStatus() async => mail;

  @override
  Future<void> sendTestMail() async {
    mailTests++;
    if (mailTestError != null) throw mailTestError!;
  }

  // --- Self-registration flag ------------------------------------------------

  /// The state the fake server currently holds. A successful POST adopts the
  /// requested value unless [registrationFlagConfirmsTo] overrides it (the
  /// "server-confirmed value wins" case).
  bool registrationEnabled;

  /// Null mimics a server without the approval setting.
  bool? registrationAutomatic;

  /// When set, a successful POST resolves to THIS value instead of the
  /// requested one, mirroring a server that resolves the flag differently.
  bool? registrationFlagConfirmsTo;

  /// Thrown by `getRegistrationFlag` (the card's load path).
  Object? registrationFlagError;

  /// Thrown by `setRegistrationFlag` (the card's write path).
  Object? registrationFlagSetError;

  /// When set, both calls wait for it, which keeps the card in its in-flight
  /// state while a test inspects the switch.
  Completer<void>? registrationFlagGate;

  int getRegistrationFlagCalls = 0;
  int setRegistrationFlagCalls = 0;

  /// The value the UI asked the server to store, or null when never written.
  bool? lastRegistrationFlag;

  @override
  Future<AdminUserPage> listUsers({int page = 1, int limit = 20}) async {
    listUsersCalls++;
    lastUsersPage = page;
    if (listUsersError != null) throw listUsersError!;
    return (total: users.length, items: users);
  }

  @override
  Future<AdminUser> createUser({
    required String username,
    required String password,
    String? email,
    String role = 'user',
  }) async {
    if (actionError != null) throw actionError!;
    createdUser = NewUserCall(
      username: username,
      password: password,
      email: email,
      role: role,
    );
    return adminUser(username: username, email: email, role: role);
  }

  @override
  Future<AdminUser> approveUser(int id) async {
    if (actionError != null) throw actionError!;
    approvedId = id;
    return adminUser(id: id, status: 'active');
  }

  @override
  Future<AdminUser> suspendUser(int id, {required String reason}) async {
    if (actionError != null) throw actionError!;
    suspendedId = id;
    suspendedReason = reason;
    return adminUser(id: id, status: 'suspended');
  }

  @override
  Future<AdminUser> reactivateUser(int id) async {
    if (actionError != null) throw actionError!;
    reactivatedId = id;
    return adminUser(id: id, status: 'active');
  }

  @override
  Future<AdminUser> setRole(int id, String role) async {
    if (actionError != null) throw actionError!;
    roleId = id;
    roleValue = role;
    return adminUser(id: id, role: role);
  }

  @override
  Future<AdminUser> setQuota(int id, int? maxPrivateRecipes) async {
    if (actionError != null) throw actionError!;
    quotaCalled = true;
    quotaId = id;
    quotaValue = maxPrivateRecipes;
    return adminUser(id: id, maxPrivateRecipes: maxPrivateRecipes);
  }

  @override
  Future<AdminUser> resetPassword(int id, {required String password}) async {
    if (actionError != null) throw actionError!;
    passwordId = id;
    passwordValue = password;
    return adminUser(id: id);
  }

  @override
  Future<AuditPage> listAudit({int page = 1, int limit = 20}) async {
    listAuditCalls++;
    if (listAuditError != null) throw listAuditError!;
    return (total: audit.length, items: audit);
  }

  @override
  Future<AdminRecipePage> listRecipes({int page = 1, int limit = 20}) async {
    listRecipesCalls++;
    lastRecipesPage = page;
    lastRecipesLimit = limit;
    if (listRecipesError != null) throw listRecipesError!;
    // Mirror the server's offset pagination so the deep-link lookup's paging
    // loop is actually exercised (not handed the whole library every call).
    final start = (page - 1) * limit;
    final end = start + limit > recipes.length ? recipes.length : start + limit;
    final items = start >= recipes.length
        ? <Recipe>[]
        : recipes.sublist(start, end);
    return (total: recipes.length, items: items);
  }

  @override
  Future<Recipe> createRecipe(Recipe recipe) async {
    if (actionError != null) throw actionError!;
    createdRecipe = recipe;
    return Recipe(
      id: 99,
      name: recipe.name,
      description: recipe.description,
      servings: recipe.servings,
      isGlobal: true,
      ingredients: recipe.ingredients,
    );
  }

  @override
  Future<Recipe> updateRecipe(int id, Recipe recipe) async {
    if (actionError != null) throw actionError!;
    updatedRecipeId = id;
    updatedRecipe = recipe;
    return Recipe(
      id: id,
      name: recipe.name,
      description: recipe.description,
      servings: recipe.servings,
      isGlobal: true,
      ingredients: recipe.ingredients,
    );
  }

  @override
  Future<void> deleteRecipe(int id) async {
    if (actionError != null) throw actionError!;
    deletedRecipeId = id;
  }

  @override
  Future<RegistrationFlag> getRegistrationFlag() async {
    getRegistrationFlagCalls++;
    if (registrationFlagGate != null) await registrationFlagGate!.future;
    if (registrationFlagError != null) throw registrationFlagError!;
    return RegistrationFlag(
      enabled: registrationEnabled,
      automatic: registrationAutomatic,
    );
  }

  @override
  Future<RegistrationFlag> setRegistrationFlag(
    bool enabled, {
    bool? automatic,
  }) async {
    setRegistrationFlagCalls++;
    lastRegistrationFlag = enabled;
    if (registrationFlagGate != null) await registrationFlagGate!.future;
    if (registrationFlagSetError != null) throw registrationFlagSetError!;
    registrationEnabled = registrationFlagConfirmsTo ?? enabled;
    registrationAutomatic = automatic ?? registrationAutomatic;
    return RegistrationFlag(
      enabled: registrationEnabled,
      automatic: registrationAutomatic,
    );
  }
}

class NewUserCall {
  const NewUserCall({
    required this.username,
    required this.password,
    required this.email,
    required this.role,
  });

  final String username;
  final String password;
  final String? email;
  final String role;
}

/// A simple global (shared) recipe fixture.
Recipe sampleGlobalRecipe({int id = 1, String name = 'Shared stew'}) => Recipe(
  id: id,
  name: name,
  description: 'A shared favourite',
  servings: 2,
  isGlobal: true,
  ingredients: const [RecipeIngredient(foodId: 1, grams: 100)],
  createdAt: '2026-12-01T09:00:00',
  updatedAt: '2026-12-01T09:00:00',
);
