import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'core/auth/auth_provider.dart';
import 'core/auth/auth_storage.dart';
import 'core/auth/auth_storage_base.dart';
import 'core/config/server_url_policy.dart';
import 'data/repositories/settings_repository.dart';
import 'features/composer/composer_draft.dart';
import 'features/onboarding/profile_provider.dart';
import 'features/settings/appearance_provider.dart';
import 'features/settings/settings_provider.dart';

/// Starts the app; used by `main()` and by the integration-test harness.
///
/// Persisted state is read once here, before `runApp`, and injected into the
/// Notifiers through their constructors. Nothing downstream has to expose a
/// loading state, so the router's redirect AND the theme are correct on the
/// very first frame. The cached settings double as the offline fallback;
/// `SettingsNotifier` reconciles them with the server — the source of truth —
/// as soon as the session is live.
Future<void> bootstrapApp() async {
  WidgetsFlutterBinding.ensureInitialized();

  final storage = await AuthStorage.create();
  final (:session, :notice) = await restoreSession(storage);
  const cache = SettingsCache();
  final seed = SettingsSeed(
    token: session.token,
    goals: await cache.loadGoals(),
    preferences: await cache.loadPreferences(),
  );
  final appearance = await const AppearanceStore().load(
    fallback: seed.preferences,
  );
  final profileSeed = await const OnboardingCache().load();
  // Composer drafts age out (14 days) before the first frame — kept context
  // must not pile up across absences (F7, mirrors the onboarding sweeps).
  await const ComposerDraftStore().sweepExpired();

  runApp(
    ProviderScope(
      overrides: [
        authStorageProvider.overrideWithValue(storage),
        authStateProvider.overrideWith(() => AuthNotifier(session)),
        sessionNoticeProvider.overrideWith(() => SessionNotice(notice)),
        settingsProvider.overrideWith(() => SettingsNotifier(seed)),
        appearanceProvider.overrideWith(() => AppearanceNotifier(appearance)),
        profileProvider.overrideWith(() => ProfileNotifier(profileSeed)),
      ],
      child: const DietApp(),
    ),
  );
}

/// The session as stored on this device, plus a login-screen notice when it had
/// to be dropped.
///
/// A stored origin this build may not use (http:// in a release build) ends the
/// session: no request could succeed, and the login screen is where the user
/// can both read why and change the URL.
Future<({AuthState session, String? notice})> restoreSession(
  AuthStorageBase storage,
) async {
  final baseUrl = storage.getBaseUrl();
  final notice = serverUrlError(baseUrl);
  if (notice != null) await storage.clearToken();
  return (
    session: AuthState(
      baseUrl: baseUrl,
      token: await storage.getToken(),
      // Read once, before `runApp`, so the login form is already pre-filled on
      // the very first frame (there is no loading state on that screen).
      rememberedUsername: storage.getRememberedUsername(baseUrl) ?? '',
    ),
    notice: notice,
  );
}
