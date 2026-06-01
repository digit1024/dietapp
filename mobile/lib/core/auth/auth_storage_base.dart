/// Abstraction for reading/writing auth configuration.
abstract class AuthStorageBase {
  Future<String?> getApiKey();
  Future<void> saveApiKey(String key);
  Future<void> clearApiKey();
  String getBaseUrl();
  Future<void> saveBaseUrl(String url);
  Future<void> clearAll();
}
