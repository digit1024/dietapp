import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/env.dart';
import 'auth_storage_base.dart';

class AuthStorage implements AuthStorageBase {
  AuthStorage(this._secure, this._prefs);

  static const _keyApiKey = 'api_key';
  static const _keyBaseUrl = 'api_base_url';

  final FlutterSecureStorage _secure;
  final SharedPreferences _prefs;

  static Future<AuthStorage> create() async {
    const secure = FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
    );
    final prefs = await SharedPreferences.getInstance();
    return AuthStorage(secure, prefs);
  }

  @override
  Future<String?> getApiKey() => _secure.read(key: _keyApiKey);

  @override
  Future<void> saveApiKey(String key) =>
      _secure.write(key: _keyApiKey, value: key);

  @override
  Future<void> clearApiKey() => _secure.delete(key: _keyApiKey);

  @override
  String getBaseUrl() =>
      _prefs.getString(_keyBaseUrl) ?? kDefaultApiBaseUrl;

  @override
  bool get isConfigured => _prefs.containsKey(_keyBaseUrl);

  @override
  Future<void> saveBaseUrl(String url) =>
      _prefs.setString(_keyBaseUrl, url);

  @override
  Future<void> clearAll() async {
    await clearApiKey();
    await _prefs.remove(_keyBaseUrl);
  }
}
