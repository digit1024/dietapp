/// An account as described by the admin account endpoints
/// (`/api/v1/admin/users`, see `server/app/users.py::account_dict`).
///
/// This is deliberately NOT a user's data: it carries only account metadata and
/// a bare `meal_count` aggregate. There is no meal content, no diary, and no
/// settings in this model — the admin UI cannot even express them.
///
/// Parsing is defensive (docs/STACK.md §4): every field tolerates absence, a
/// null, or a wrong number/string type. `role` and `status` stay plain strings
/// so a future server value renders rather than crashing.
class AdminUser {
  const AdminUser({
    required this.id,
    required this.username,
    this.email,
    this.role = '',
    this.status = '',
    this.createdAt,
    this.approvedAt,
    this.suspendedAt,
    this.maxPrivateRecipes,
    this.mealCount = 0,
    this.setup = '',
  });

  final int id;
  final String username;

  /// Genuinely optional on the wire (accounts may have no email).
  final String? email;

  /// `user` | `admin`.
  final String role;

  /// `pending` | `active` | `suspended`.
  final String status;

  final String? createdAt;
  final String? approvedAt;
  final String? suspendedAt;

  /// Per-user override of the private-recipe limit; `null` = instance default.
  final int? maxPrivateRecipes;

  /// A bare COUNT of the user's diary entries — the only per-user aggregate an
  /// admin sees. Never the meals themselves.
  final int mealCount;

  /// Derived account metadata: `pending` | `done` | `legacy`. This is the only
  /// onboarding-related value the admin surface ever sees — never profile or
  /// plan data.
  final String setup;

  bool get isAdmin => role == 'admin';
  bool get isPending => status == 'pending';
  bool get isActive => status == 'active';
  bool get isSuspended => status == 'suspended';

  factory AdminUser.fromJson(Map<String, dynamic> j) => AdminUser(
    id: _toInt(j['id']),
    username: j['username']?.toString() ?? '',
    email: j['email']?.toString(),
    role: j['role']?.toString() ?? '',
    status: j['status']?.toString() ?? '',
    createdAt: j['created_at']?.toString(),
    approvedAt: j['approved_at']?.toString(),
    suspendedAt: j['suspended_at']?.toString(),
    maxPrivateRecipes: _toNullableInt(j['max_private_recipes']),
    mealCount: _toInt(j['meal_count']),
    setup: j['setup']?.toString() ?? '',
  );
}

int _toInt(Object? value) => value is num ? value.toInt() : 0;

int? _toNullableInt(Object? value) => value is num ? value.toInt() : null;
