/// Reads and writes the session (JWT + server origin).
///
/// Implementations: [AuthStorage] for the app, `MemoryAuthStorage` for tests.
abstract interface class AuthStorageBase {
  Future<String?> getToken();
  Future<void> saveToken(String token);
  Future<void> clearToken();

  String getBaseUrl();
  Future<void> saveBaseUrl(String url);

  /// Drops both the token and the stored origin.
  Future<void> clearAll();
}
