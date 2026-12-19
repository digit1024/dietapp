import 'dart:convert';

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
  String? getRememberedUsername(String baseUrl) {
    final username = _readUsernames()[normalizeServerUrl(baseUrl)];
    return (username == null || username.isEmpty) ? null : username;
  }

  @override
  Future<void> saveRememberedUsername(String baseUrl, String username) async {
    final name = username.trim();
    final key = normalizeServerUrl(baseUrl);
    final usernames = _readUsernames();
    if (name.isEmpty) {
      if (usernames.remove(key) == null) return;
    } else {
      if (usernames[key] == name) return;
      usernames[key] = name;
    }
    await _prefs.setString(AppConfig.kUsernames, jsonEncode(usernames));
  }

  @override
  Future<void> clearRememberedUsernames() =>
      _prefs.remove(AppConfig.kUsernames);

  @override
  Future<void> clearAll() async {
    await clearToken();
    await _prefs.remove(AppConfig.kServer);
    await clearRememberedUsernames();
  }

  /// The stored `{serverUrl: username}` map. A corrupt or hand-edited value
  /// degrades to "nothing remembered" instead of breaking the login screen.
  Map<String, String> _readUsernames() {
    final raw = _prefs.getString(AppConfig.kUsernames);
    if (raw == null || raw.isEmpty) return {};
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return {};
    }
    if (decoded is! Map) return {};
    return {
      for (final entry in decoded.entries)
        if (entry.value is String && (entry.value as String).isNotEmpty)
          entry.key.toString(): entry.value as String,
    };
  }
}
