import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../data/repositories/settings_repository.dart';
import '../../domain/models/goals.dart';
import '../../domain/models/user_preferences.dart';

/// The settings plus how they relate to the server copy.
///
/// The server is the source of truth (B3); [offline] marks the values as
/// cache-sourced after a connectivity failure so screens can show a
/// non-blocking "stale" hint, and [error] carries the message of the last
/// FAILED SAVE — a save that did not reach the server never pretends it did.
class SettingsState {
  const SettingsState({
    this.goals = const Goals(),
    this.preferences = const UserPreferences(),
    this.syncing = false,
    this.saving = false,
    this.offline = false,
    this.error,
  });

  final Goals goals;
  final UserPreferences preferences;

  /// A load from the server is in flight.
  final bool syncing;

  /// A save to the server is in flight.
  final bool saving;

  /// The last server contact failed for connectivity reasons: what is shown
  /// comes from the device cache and may be stale.
  final bool offline;

  /// Why the last save failed, safe to show verbatim. Null after a success.
  final String? error;

  SettingsState copyWith({
    Goals? goals,
    UserPreferences? preferences,
    bool? syncing,
    bool? saving,
    bool? offline,
    String? error,
    bool clearError = false,
  }) => SettingsState(
    goals: goals ?? this.goals,
    preferences: preferences ?? this.preferences,
    syncing: syncing ?? this.syncing,
    saving: saving ?? this.saving,
    offline: offline ?? this.offline,
    error: clearError ? null : (error ?? this.error),
  );
}

/// The cached settings snapshot read before `runApp`, tagged with the token it
/// was cached under. A seed from a DIFFERENT session (user switch on a shared
/// device) is ignored, so one user's cached goals never flash for another.
class SettingsSeed {
  const SettingsSeed({
    this.token,
    this.goals = const Goals(),
    this.preferences = const UserPreferences(),
  });

  final String? token;
  final Goals goals;
  final UserPreferences preferences;
}

/// Owns the server sync of goals + preferences (GET/PUT /api/v1/me/settings).
///
/// Riverpod 3 idiom: `Notifier` with constructor injection (`bootstrapApp()`
/// and tests pass a [SettingsSeed]); `build()` stays synchronous by seeding
/// from the cache, so the first frame — including the theme — never waits on
/// the network. The session is watched, so signing in re-syncs and signing
/// out drops back to device defaults.
///
/// Sync model (deliberately small — no background queue, no sync engine):
/// * load: server first; on success the cache is refreshed; on a connectivity
///   failure the cached values stay on screen and [SettingsState.offline] is
///   set. Every launch/sign-in re-runs [sync], which is also the retry.
/// * save: written to the server; the cache updates only after the server
///   confirms. A failed save keeps the previously known values, surfaces
///   [SettingsState.error], and the caller must not report success.
class SettingsNotifier extends Notifier<SettingsState> {
  SettingsNotifier([this._seed]);

  final SettingsSeed? _seed;
  bool _syncInFlight = false;

  /// Bumped when onboarding adopts server-calculated goals. A settings GET that
  /// started before that adoption must not overwrite the newer targets.
  int _goalsEpoch = 0;

  /// The session the in-flight work belongs to. Riverpod 3 does NOT recreate a
  /// `Notifier` when `build()` re-runs on invalidation, so these survive a
  /// sign-in/sign-out; both are advanced on every token change so a response
  /// from the previous session can be recognised and discarded.
  String? _sessionToken;
  int _generation = 0;

  @override
  SettingsState build() {
    final session = ref.watch(authStateProvider);
    if (session.token != _sessionToken) {
      // Abandon any request started under the previous session: bump the
      // generation (results compare against it) and clear the guard so the new
      // session's scheduled sync is not skipped by one that is still pending.
      _sessionToken = session.token;
      _generation++;
      _syncInFlight = false;
    }
    if (!session.isAuthenticated) {
      // Signed out: device defaults, never the previous user's cache.
      return const SettingsState();
    }
    final seed = _seed;
    final usable = seed != null && seed.token == session.token;
    // Non-blocking refresh: cached values render immediately and the server's
    // copy supersedes them the moment it answers.
    Future.microtask(sync);
    return SettingsState(
      goals: usable ? seed.goals : const Goals(),
      preferences: usable ? seed.preferences : const UserPreferences(),
      syncing: true,
    );
  }

  /// True only while [generation] still describes the live session. A response
  /// whose session changed mid-flight must neither update the visible state nor
  /// write the device cache — otherwise user A's values would land in B's.
  bool _isCurrent(int generation) =>
      generation == _generation &&
      ref.read(authStateProvider).token == _sessionToken;

  /// Refreshes from the server. Safe to call repeatedly (re-entrancy guarded)
  /// and on every launch: it is also the "retry" for a previously failed
  /// load. A 401 needs no handling here — the API client already signed the
  /// session out and the resulting rebuild resets this notifier.
  Future<void> sync() async {
    final generation = _generation;
    final goalsEpoch = _goalsEpoch;
    if (_syncInFlight || !ref.read(isLoggedInProvider)) return;
    _syncInFlight = true;
    try {
      final fresh = await ref.read(settingsRepositoryProvider).fetch();
      // The session may have changed while the request was in flight; a result
      // for a previous session must not reach this one (state or cache).
      if (!_isCurrent(generation)) return;
      // Onboarding may have adopted a newer calculated plan after this GET
      // started; keep those targets and still take the fresh preferences.
      final goals = goalsEpoch == _goalsEpoch ? fresh.goals : state.goals;
      state = SettingsState(goals: goals, preferences: fresh.preferences);
      unawaited(_writeCache(goals, fresh.preferences));
    } on ApiException catch (e) {
      if (e.isUnauthorized || !_isCurrent(generation)) return;
      // Keep the cached values on screen; flag staleness only when the server
      // was unreachable (no HTTP status). A server-side 5xx keeps the previous
      // values without claiming the device is offline.
      state = state.copyWith(syncing: false, offline: e.statusCode == null);
    } catch (_) {
      if (!_isCurrent(generation)) return;
      // Any non-API failure degrades the same way as being unreachable.
      state = state.copyWith(syncing: false, offline: true);
    } finally {
      // Only the current session may release the guard: a stale request must
      // not clear the flag the new session's in-flight sync now owns.
      if (generation == _generation) _syncInFlight = false;
    }
  }

  /// Saves the given sections (server-side merge; omitted sections untouched).
  /// [preferences] is a PARTIAL patch of only the keys that changed, so the
  /// server's `jsonb || jsonb` merge is actually exercised: saving the theme
  /// never overwrites another device's `language`/`units`/`week_start_day`.
  /// Returns true only when the server confirmed the write — on false, the
  /// state carries [SettingsState.error] and the previous values are kept.
  Future<bool> save({Goals? goals, Map<String, dynamic>? preferences}) async {
    final generation = _generation;
    state = state.copyWith(saving: true, clearError: true);
    try {
      final updated = await ref
          .read(settingsRepositoryProvider)
          .save(goals: goals, preferences: preferences);
      // Discard a write that belongs to a session the user has already left.
      if (!_isCurrent(generation)) return false;
      state = SettingsState(
        goals: updated.goals,
        preferences: updated.preferences,
      );
      unawaited(_writeCache(updated.goals, updated.preferences));
      return true;
    } on ApiException catch (e) {
      if (!_isCurrent(generation)) return false;
      state = state.copyWith(
        saving: false,
        error: e.message,
        offline: e.statusCode == null,
      );
      return false;
    }
  }

  /// Cache writes are best-effort: the store can be unavailable (e.g. host
  /// e2e runs without the platform plugin) and losing a cache entry costs a
  /// fallback to defaults, never correctness — the server stays authoritative.
  Future<void> _writeCache(Goals goals, UserPreferences preferences) async {
    try {
      final cache = ref.read(settingsCacheProvider);
      await cache.saveGoals(goals);
      await cache.savePreferences(preferences);
    } catch (_) {
      // Deliberately swallowed — see doc comment.
    }
  }

  /// Adopt goals the server just calculated for onboarding completion/update
  /// (or the canonical defaults after a reset). This is a local update only —
  /// no second PUT — so Today's ring is correct immediately. The cache write is
  /// best-effort and a failure is never surfaced as a save error.
  void adoptGoals(Goals goals) {
    _goalsEpoch++;
    state = state.copyWith(goals: goals);
    unawaited(_writeGoalsCache(goals));
  }

  /// Only the goals blob is touched: adoption must not overwrite a cached
  /// preference set with defaults before the first settings GET lands.
  Future<void> _writeGoalsCache(Goals goals) async {
    try {
      await ref.read(settingsCacheProvider).saveGoals(goals);
    } catch (_) {
      // Best-effort; the server remains authoritative.
    }
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, SettingsState>(
  SettingsNotifier.new,
);

/// The daily targets, derived so screens keep watching one small value.
final goalsProvider = Provider<Goals>(
  (ref) => ref.watch(settingsProvider).goals,
);

/// The server-backed preferences, derived like [goalsProvider].
final preferencesProvider = Provider<UserPreferences>(
  (ref) => ref.watch(settingsProvider).preferences,
);

/// True while the shown settings come from the device cache because the
/// server could not be reached — screens render a non-blocking stale hint.
final settingsOfflineProvider = Provider<bool>(
  (ref) => ref.watch(settingsProvider).offline,
);

/// The mapped Flutter [ThemeMode]. Seeded from the cache before the first
/// frame (no theme flash on startup), superseded by the server's preference
/// as soon as [SettingsNotifier.sync] lands. Unknown values degrade to
/// system, matching the server default.
final themeModeProvider = Provider<ThemeMode>(
  (ref) => switch (ref.watch(preferencesProvider).themeMode) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  },
);
