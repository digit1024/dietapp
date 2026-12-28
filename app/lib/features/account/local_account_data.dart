import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import '../composer/composer_draft.dart';
import '../onboarding/profile_provider.dart';

/// Removes everything this device cached for an account: goals and preferences,
/// the onboarding status and drafts, composer drafts, and the per-user hint
/// flags. The token and the remembered username belong to the session and are
/// cleared by `AuthNotifier`. The look of the app ([AppConfig.kAppearance]) stays:
/// it belongs to the device, and the login screen that follows uses it.
///
/// Signing out keeps most of this on purpose. Deleting the account must not, and
/// neither may moving to another server. Pass null to drop the hint flags of ALL
/// users: they are keyed by name only, and "alice" on another server is somebody
/// else.
Future<void> clearLocalAccountData(String? username) async {
  await const OnboardingCache().clear();
  await const OnboardingDraftStore().clearAll();
  // Drafts of other accounts were already purged when this one signed in.
  await const ComposerDraftStore().purge();
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConfig.kGoals);
    await prefs.remove(AppConfig.kPreferences);
    for (final prefix in [
      '${AppConfig.kPersonalizeDismissed}.',
      '${AppConfig.kOffBatch}.',
      // Key: `<username>/<consent version>`; a name cannot contain a slash.
      '${AppConfig.kConsentLater}.',
    ]) {
      for (final key in prefs.getKeys().toList()) {
        if (!key.startsWith(prefix)) continue;
        final owner = key.substring(prefix.length).split('/').first;
        if (username == null || owner == username) await prefs.remove(key);
      }
    }
  } catch (_) {
    // Best-effort: the account is already gone, or the session already ended.
    // A device-store failure must not be reported as a failure of either.
  }
}
