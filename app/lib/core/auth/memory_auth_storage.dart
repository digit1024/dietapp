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

  /// The same per-server shape as [AuthStorage]; a test can seed it through
  /// [saveRememberedUsername] before pumping a screen.
  final Map<String, String> _usernames = {};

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
  String? getRememberedUsername(String baseUrl) {
    final username = _usernames[normalizeServerUrl(baseUrl)];
    return (username == null || username.isEmpty) ? null : username;
  }

  @override
  Future<void> saveRememberedUsername(String baseUrl, String username) async {
    final name = username.trim();
    final key = normalizeServerUrl(baseUrl);
    if (name.isEmpty) {
      _usernames.remove(key);
    } else {
      _usernames[key] = name;
    }
  }

  @override
  Future<void> clearRememberedUsernames() async => _usernames.clear();

  @override
  Future<void> clearAll() async {
    _token = null;
    _baseUrl = AppConfig.defaultServer;
    _usernames.clear();
  }
}
