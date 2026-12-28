import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import '../composer/composer_draft.dart';
import '../onboarding/profile_provider.dart';

/// Removes everything this device cached for a DELETED account: cached goals
/// and preferences, the onboarding status and drafts, composer drafts, and the
/// per-user hint flags. The token and the remembered username belong to the
/// session and are cleared by `AuthNotifier`.
///
/// Signing out keeps most of this on purpose; deleting the account must not.
Future<void> clearLocalAccountData(String username) async {
  await const OnboardingCache().clear();
  await const OnboardingDraftStore().clearAll();
  // Drafts of other accounts were already purged when this one signed in.
  await const ComposerDraftStore().purge();
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConfig.kGoals);
    await prefs.remove(AppConfig.kPreferences);
    if (username.isNotEmpty) {
      await prefs.remove('${AppConfig.kPersonalizeDismissed}.$username');
      await prefs.remove('${AppConfig.kOffBatch}.$username');
    }
  } catch (_) {
    // The account is already gone on the server; a device-store failure must
    // not be reported as a failed deletion.
  }
}
