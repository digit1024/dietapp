/// One row of the admin audit feed (`GET /api/v1/admin/audit-log`).
///
/// The server joins audit rows to usernames only, so this contains no user
/// data beyond the account names involved in the action. `detail` is free text
/// written by the server (e.g. `role user -> admin`) and never contains a
/// password or token.
///
/// Parsing is defensive (docs/STACK.md §4): a missing or wrong-typed field
/// degrades instead of throwing.
class AuditEntry {
  const AuditEntry({
    required this.id,
    this.actorUserId,
    this.actorUsername,
    this.action = '',
    this.targetUserId,
    this.targetUsername,
    this.detail,
    this.createdAt,
  });

  final int id;

  /// `null` for operations that did not come from an API admin session
  /// (e.g. `scripts/manage_users.py`).
  final int? actorUserId;
  final String? actorUsername;

  /// A stable machine token such as `user.suspend` or `recipe.create`.
  final String action;

  /// `null` for global (owner-less) recipe actions.
  final int? targetUserId;
  final String? targetUsername;

  final String? detail;
  final String? createdAt;

  factory AuditEntry.fromJson(Map<String, dynamic> j) => AuditEntry(
    id: _toInt(j['id']),
    actorUserId: _toNullableInt(j['actor_user_id']),
    actorUsername: j['actor_username']?.toString(),
    action: j['action']?.toString() ?? '',
    targetUserId: _toNullableInt(j['target_user_id']),
    targetUsername: j['target_username']?.toString(),
    detail: j['detail']?.toString(),
    createdAt: j['created_at']?.toString(),
  );
}

int _toInt(Object? value) => value is num ? value.toInt() : 0;

int? _toNullableInt(Object? value) => value is num ? value.toInt() : null;
