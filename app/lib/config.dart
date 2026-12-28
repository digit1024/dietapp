import 'package:flutter/foundation.dart';

/// App-wide constants: the display name, the default API origin and the
/// namespaced keys used to persist state in `shared_preferences`.
class AppConfig {
  const AppConfig._();

  static const appName = 'Diet Tracker';

  /// Keep in sync with `applicationId` in android/app/build.gradle.kts (a test
  /// compares the two).
  static const androidApplicationId = 'io.github.digit1024.dietapp';

  /// The public privacy policy, set with `--dart-define=PRIVACY_URL=https://…`.
  /// Empty hides the link. scripts/build_play.sh requires it.
  static const privacyUrl = String.fromEnvironment('PRIVACY_URL');

  /// On web the bundle is served *by* the FastAPI server (`server/static/`, see
  /// `scripts/build_app.sh`), so the API is same-origin and the base URL is
  /// empty. Native targets need an absolute origin: the Android emulator
  /// reaches the host machine at `10.0.2.2`, and 8000 is the uvicorn/Docker
  /// default port. Override at build time with
  /// `--dart-define=DIET_SERVER=http://<host>:8000`. A release build only
  /// accepts an `https://` origin (core/config/server_url_policy.dart).
  static String get defaultServer => kIsWeb
      ? ''
      : const String.fromEnvironment(
          'DIET_SERVER',
          defaultValue: 'http://10.0.2.2:8000',
        );

  static const kToken = 'dietapp.token';
  static const kServer = 'dietapp.server';

  /// The last server-confirmed username, as a JSON object keyed by normalized
  /// server URL (`{"http://host:8000": "alice"}`). Per server because the app
  /// can point at a different backend at any time. Not a credential: it only
  /// pre-fills the login form and survives sign-out.
  static const kUsernames = 'dietapp.usernames';

  /// Offline read-through caches of the server-owned settings (B3): the daily
  /// goals blob and the preferences blob (language/theme/units/week start).
  static const kGoals = 'dietapp.goals';
  static const kPreferences = 'dietapp.preferences';

  /// The look of the app on this device. Unlike [kPreferences] it is not tied to
  /// a session: the login screen uses it, and so does web/index.html, which reads
  /// it before the app has loaded.
  static const kAppearance = 'dietapp.appearance';

  /// The onboarding gate's cached `{token, status}` pair. Only the gate status
  /// is cached locally; the profile bundle itself always comes from the server.
  static const kOnboarding = 'dietapp.onboarding';

  /// Prefix for the resumable onboarding draft, keyed by the session token so
  /// one account's answers never flash for another.
  static const kOnboardingDraft = 'dietapp.onboarding.draft';

  /// Prefix for the grandfathered-account "personalize targets" dismissal,
  /// keyed by the session token.
  static const kPersonalizeDismissed = 'dietapp.personalize.dismissed';

  /// Prefix for "Not now" on the health-consent card, keyed by username and
  /// consent version: existing users are asked once per version.
  static const kConsentLater = 'dietapp.consent.later';

  /// Prefix for the composer's device-local drafts (P6b), keyed
  /// `dietapp.composer.draft.<username>.<date>.<slot>` — account-namespaced
  /// like the entries above. Drafts are NEVER sent anywhere; they die on
  /// save, explicit discard, session change, or the 14-day TTL sweep.
  static const kComposerDraft = 'dietapp.composer.draft';

  /// Prefix for the last-seen OFF import batch (P3 template-hint chip), keyed
  /// by username like the dismissal above: acknowledging a recalculated import
  /// is per user on a shared device. A cache, never authoritative — the
  /// vintage always comes from `GET /api/v1/foods/meta`.
  static const kOffBatch = 'dietapp.off.batch';
}
