/// Reads and writes the session (JWT + server origin).
///
/// Implementations: [AuthStorage] for the app, `MemoryAuthStorage` for tests.
abstract interface class AuthStorageBase {
  Future<String?> getToken();
  Future<void> saveToken(String token);
  Future<void> clearToken();

  String getBaseUrl();
  Future<void> saveBaseUrl(String url);

  /// The last server-confirmed username for [baseUrl], or `null` when this
  /// server has never had a successful sign-in/registration. Only written
  /// after the server verified the credentials, so it is safe to pre-fill.
  String? getRememberedUsername(String baseUrl);

  /// Records [username] as the remembered one for [baseUrl]. An empty
  /// username is ignored — there is nothing worth remembering.
  Future<void> saveRememberedUsername(String baseUrl, String username);

  /// Forgets every remembered username, for every server.
  Future<void> clearRememberedUsernames();

  /// Drops both the token and the stored origin (and, for a full reset, the
  /// remembered usernames).
  Future<void> clearAll();
}

/// Trims and drops trailing slashes so `http://host/` and `http://host` build
/// the same request URLs — and the same remembered-username key.
String normalizeServerUrl(String url) =>
    url.trim().replaceAll(RegExp(r'/+$'), '');

/// Whether two URLs name the same server: scheme and host ignoring case, the
/// port including its default, and any base path. Decides whether a session may
/// be kept, so anything unparsable only matches itself.
bool isSameServer(String a, String b) {
  final first = normalizeServerUrl(a);
  final second = normalizeServerUrl(b);
  if (first == second) return true;
  final x = Uri.tryParse(first);
  final y = Uri.tryParse(second);
  if (x == null || y == null || x.host.isEmpty || y.host.isEmpty) return false;
  return x.scheme == y.scheme &&
      x.host == y.host &&
      x.port == y.port &&
      x.path == y.path;
}
