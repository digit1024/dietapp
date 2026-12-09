import '../../config.dart';
import 'auth_storage_base.dart';

/// In-memory session store for widget and integration tests.
class MemoryAuthStorage implements AuthStorageBase {
  MemoryAuthStorage({String? baseUrl, String? token})
    : _baseUrl = baseUrl ?? AppConfig.defaultServer {
    _token = token;
  }

  String _baseUrl;
  late String? _token;

  @override
  Future<String?> getToken() async => _token;

  @override
  Future<void> saveToken(String token) async => _token = token;

  @override
  Future<void> clearToken() async => _token = null;

  @override
  String getBaseUrl() => _baseUrl;

  @override
  Future<void> saveBaseUrl(String url) async => _baseUrl = url;

  @override
  Future<void> clearAll() async {
    _token = null;
    _baseUrl = AppConfig.defaultServer;
  }
}
