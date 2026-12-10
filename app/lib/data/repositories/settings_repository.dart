import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import '../../core/api/api_client.dart';
import '../../domain/models/goals.dart';
import '../../domain/models/user_preferences.dart';
import '../../domain/models/user_settings.dart';

/// The user's settings over HTTP — GET/PUT `/api/v1/me/settings`.
///
/// The server is the source of truth (docs/STACK.md §4): PUT sends only the
/// changed sections and the server merges them into the stored row, answering
/// with the FULL settings after the update — that echo is what callers should
/// trust. Every failure leaves here as an [ApiException] via [ApiClient]; a
/// 401 additionally triggers the shared sign-out wired into `dioProvider`.
class SettingsRepository {
  SettingsRepository(this._client);

  final ApiClient _client;

  Future<UserSettings> fetch() async =>
      UserSettings.fromJson(await _client.getMap('/api/v1/me/settings'));

  /// Merging partial update: omitted sections are untouched server-side, so
  /// saving goals never wipes preferences and vice versa. `preferences` is a
  /// PARTIAL patch of only the changed keys, so the server's per-key
  /// `jsonb || jsonb` merge (docs/STACK.md §4) is exercised end to end: a
  /// stale device changing its theme cannot overwrite another device's
  /// language/units change.
  Future<UserSettings> save({
    Goals? goals,
    Map<String, dynamic>? preferences,
  }) async => UserSettings.fromJson(
    await _client.putMap(
      '/api/v1/me/settings',
      body: {
        if (goals != null) 'goals': goals.toJson(),
        'preferences': ?preferences,
      },
    ),
  );
}

/// Device-local read-through cache for the settings (`shared_preferences`).
///
/// Exactly two jobs: seed the first frame before any network answer (no theme
/// flash, goals available instantly) and keep the last known values readable
/// while offline. The server's copy always wins when reachable — this cache is
/// never the source of truth. Blobs are the models' `toJson()` maps, stored
/// under the namespaced [AppConfig] keys; a corrupt blob degrades to defaults
/// rather than blocking startup.
class SettingsCache {
  const SettingsCache();

  Future<Goals> loadGoals() async {
    final raw = (await SharedPreferences.getInstance()).getString(
      AppConfig.kGoals,
    );
    return _decode(raw, Goals.fromJson, const Goals());
  }

  Future<void> saveGoals(Goals goals) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConfig.kGoals, jsonEncode(goals.toJson()));
  }

  Future<UserPreferences> loadPreferences() async {
    final raw = (await SharedPreferences.getInstance()).getString(
      AppConfig.kPreferences,
    );
    return _decode(raw, UserPreferences.fromJson, const UserPreferences());
  }

  Future<void> savePreferences(UserPreferences preferences) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppConfig.kPreferences,
      jsonEncode(preferences.toJson()),
    );
  }

  T _decode<T>(
    String? raw,
    T Function(Map<String, dynamic> json) parse,
    T fallback,
  ) {
    if (raw == null) return fallback;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return parse(Map<String, dynamic>.from(decoded));
    } on FormatException {
      // A corrupt blob falls back to the defaults rather than blocking startup.
    }
    return fallback;
  }
}

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(apiClientProvider)),
);

final settingsCacheProvider = Provider<SettingsCache>(
  (ref) => const SettingsCache(),
);
