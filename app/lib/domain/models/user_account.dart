/// The signed-in account, as described by `GET /api/v1/me` and the login
/// response's `user` object.
///
/// Defensive parsing per docs/STACK.md §4: every field tolerates absence, a
/// null, or a wrong number type — a pre-B2 server answered `/me` with just
/// `{"username": ...}`, and the model must not care which server it faces.
class UserAccount {
  const UserAccount({
    required this.username,
    this.id = 0,
    this.email,
    this.emailVerified,
    this.role = '',
    this.status = '',
  });

  final int id;
  final String username;

  /// Genuinely optional on the wire (accounts may have no email).
  final String? email;

  /// Whether the user has proven that [email] is theirs. Null on a server that
  /// predates this.
  final bool? emailVerified;

  /// `user` | `admin`, or `''` when the server did not say. The client only
  /// DISPLAYS this — every authorisation decision stays on the server, which
  /// re-reads the role from its database on each request.
  final String role;

  /// `unconfirmed` | `pending` | `active` | `suspended`, or `''` when the server did not say.
  final String status;

  bool get isAdmin => role == 'admin';

  factory UserAccount.fromJson(Map<String, dynamic> j) => UserAccount(
    id: (j['id'] as num?)?.toInt() ?? 0,
    username: j['username'] as String? ?? '',
    email: j['email'] as String?,
    emailVerified: j['email_verified'] as bool?,
    role: j['role'] as String? ?? '',
    status: j['status'] as String? ?? '',
  );
}
