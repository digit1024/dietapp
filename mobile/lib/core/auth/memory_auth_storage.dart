import '../config/env.dart';
import 'auth_storage_base.dart';

/// In-memory auth storage for tests and integration harnesses.
class MemoryAuthStorage implements AuthStorageBase {
  MemoryAuthStorage({String? baseUrl, String? apiKey})
      : _baseUrl = baseUrl ?? kDefaultApiBaseUrl,
        _configured = baseUrl != null,
        _apiKey = apiKey;

  String _baseUrl;
  bool _configured;
  String? _apiKey;

  @override
  Future<String?> getApiKey() async => _apiKey;

  @override
  Future<void> saveApiKey(String key) async => _apiKey = key;

  @override
  Future<void> clearApiKey() async => _apiKey = null;

  @override
  String getBaseUrl() => _baseUrl;

  @override
  bool get isConfigured => _configured;

  @override
  Future<void> saveBaseUrl(String url) async {
    _baseUrl = url;
    _configured = true;
  }

  @override
  Future<void> clearAll() async {
    _apiKey = null;
    _baseUrl = kDefaultApiBaseUrl;
    _configured = false;
  }
}
