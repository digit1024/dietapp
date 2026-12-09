import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import 'auth_storage_base.dart';

/// `shared_preferences`-backed session store, used on web and Android alike.
///
/// The JWT lives in preferences rather than an OS keystore because the web
/// target is first-class and `flutter_secure_storage` has no real web
/// implementation. The token is a bearer credential that expires, it is never
/// logged, and the origin it is sent to is the one the user configured.
class AuthStorage implements AuthStorageBase {
  AuthStorage(this._prefs);

  static Future<AuthStorage> create() async =>
      AuthStorage(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;

  @override
  Future<String?> getToken() async => _prefs.getString(AppConfig.kToken);

  @override
  Future<void> saveToken(String token) =>
      _prefs.setString(AppConfig.kToken, token);

  @override
  Future<void> clearToken() => _prefs.remove(AppConfig.kToken);

  @override
  String getBaseUrl() =>
      _prefs.getString(AppConfig.kServer) ?? AppConfig.defaultServer;

  @override
  Future<void> saveBaseUrl(String url) =>
      _prefs.setString(AppConfig.kServer, url);

  @override
  Future<void> clearAll() async {
    await clearToken();
    await _prefs.remove(AppConfig.kServer);
  }
}
