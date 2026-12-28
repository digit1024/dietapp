import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config.dart';
import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/account_email_repository.dart';
import '../../data/repositories/auth_repository.dart';
import '../../domain/models/food_meta.dart';
import '../../domain/models/goals.dart';
import '../../domain/models/user_account.dart';
import '../../domain/models/user_profile.dart';
import '../../features/onboarding/profile_provider.dart';
import '../../features/scan/scan_provider.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/off_attribution.dart';
import '../../widgets/privacy_policy_link.dart';
import '../../widgets/server_url_dialog.dart';
import '../account/account_actions.dart';
import '../account/email_dialog.dart';
import '../consent/health_consent.dart';
import 'settings_provider.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _testing = false;
  String? _connectionResult;
  bool _connectionFailed = false;

  Future<void> _editServerUrl() async {
    final current = ref.read(authStateProvider).baseUrl;
    final url = await showServerUrlDialog(
      context,
      current: current,
      hint: AppConfig.defaultServer,
    );
    if (url == null || !mounted) return;
    final leaving = !isSameServer(current, url);
    if (leaving) {
      final confirmed = await confirmDialog(
        context,
        title: 'Change server?',
        message:
            'You will be signed out of $current, and unfinished entries on '
            'this device will be removed. You need an account on the new '
            'server.',
        confirmLabel: 'Change server',
        confirmKey: TestKeys.settingsServerConfirm,
      );
      if (!confirmed || !mounted) return;
    }
    // Before the change: signing out may replace this screen.
    showAppSnackBar(context, 'Server URL updated');
    await changeServer(ref, url);
    if (!mounted) return;
    setState(() => _connectionResult = null);
    if (leaving) context.go('/login');
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _connectionResult = null;
    });
    try {
      final version = await ref
          .read(authRepositoryProvider)
          .healthCheck(ref.read(authStateProvider).baseUrl);
      if (!mounted) return;
      setState(() {
        _testing = false;
        _connectionFailed = false;
        _connectionResult = version.isEmpty
            ? 'Server reachable'
            : 'Server reachable · v$version';
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _connectionFailed = true;
        _connectionResult = e.message;
      });
    }
  }

  /// Theme mode is a server-backed preference (B3): the change is written to
  /// `/api/v1/me/settings` and applied from the provider's answer. A failure
  /// is surfaced as an error toast — the selector never pretends it saved.
  /// Only the changed key is sent (not the full preference set), so the
  /// server's per-key JSONB merge is exercised and this device cannot clobber
  /// another device's `language`/`units`/`week_start_day`.
  Future<void> _setThemeMode(String mode) async {
    final saved = await ref
        .read(settingsProvider.notifier)
        .save(preferences: {'theme_mode': mode});
    if (!mounted) return;
    if (saved) {
      showAppSnackBar(context, 'Theme updated');
    } else {
      showAppSnackBar(
        context,
        ref.read(settingsProvider).error ?? 'Could not save the theme',
        isError: true,
      );
    }
  }

  /// Food search language (server-backed preference, docs/STACK.md §4): the
  /// search ranks names written in THIS language first, and it is what lets a
  /// Polish query reach the imported generic ingredients ('Pomarańcza, surowa'
  /// for `pomarańcz`) — tier 0 is the user's language surface. Same partial-
  /// patch rule as the theme: only the changed key is sent.
  Future<void> _setLanguage(String code) async {
    final saved = await ref
        .read(settingsProvider.notifier)
        .save(preferences: {'language': code});
    if (!mounted) return;
    if (saved) {
      showAppSnackBar(context, 'Search language updated');
    } else {
      showAppSnackBar(
        context,
        ref.read(settingsProvider).error ?? 'Could not save the language',
        isError: true,
      );
    }
  }

  Future<void> _editEmail(UserAccount account) async {
    final done = await showEmailDialog(context, current: account.email);
    if (!done || !mounted) return;
    ref.invalidate(accountEmailProvider);
    showAppSnackBar(context, 'Email address confirmed');
  }

  void _updatePlan() => context.push('/onboarding?edit=1');

  Future<void> _resetSetup() async {
    final confirmed = await confirmDialog(
      context,
      title: 'Reset setup?',
      message: 'This removes your profile and current plan. Your meals stay.',
      confirmLabel: 'Reset setup',
      confirmKey: TestKeys.settingsPlanResetConfirm,
    );
    if (!confirmed || !mounted) return;
    final ok = await ref.read(profileProvider.notifier).reset();
    if (!mounted) return;
    if (ok) {
      context.go('/onboarding');
    } else {
      showAppSnackBar(
        context,
        ref.read(profileProvider).error ?? 'Could not reset your setup',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final auth = ref.watch(authStateProvider);
    final settings = ref.watch(settingsProvider);
    final profileState = ref.watch(profileProvider);
    final meta = ref.watch(foodMetaProvider).asData?.value;
    final username =
        ref.watch(currentUsernameProvider).asData?.value ?? auth.username;
    // Role from the session when the login response carried it; otherwise
    // from the refetched account. Display-only (B5 builds the admin panel).
    final account = ref.watch(currentAccountProvider).asData?.value;
    final emailAccount = ref.watch(accountEmailProvider).value;
    final role = auth.role.isNotEmpty ? auth.role : (account?.role ?? '');
    final serverLabel = kIsWeb
        ? 'Same origin (served by the API)'
        : auth.baseUrl.isEmpty
        ? AppConfig.defaultServer
        : auth.baseUrl;

    return Scaffold(
      key: TestKeys.settingsScreen,
      appBar: AppBar(title: const Text('Settings')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionTitle('Account'),
            AppCard(
              child: Column(
                children: [
                  ListTile(
                    key: TestKeys.settingsUsername,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      backgroundColor: scheme.primaryContainer,
                      child: Icon(
                        Icons.person,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    title: Text(
                      username.isEmpty ? 'Signed in' : username,
                      style: AppText.ui(size: 15, weight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      role == 'admin'
                          ? 'Administrator · Bearer token stored on this device'
                          : 'Bearer token stored on this device',
                      key: TestKeys.settingsRole,
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  // Absent on a server that predates confirmed addresses.
                  if (emailAccount?.emailVerified case final verified?)
                    ListTile(
                      key: TestKeys.settingsEmail,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.mail_outline),
                      title: Text(
                        emailAccount!.email ?? 'Add an email address',
                      ),
                      subtitle: Text(
                        verified
                            ? 'Confirmed · can reset your password'
                            : 'Confirm an address to be able to reset a '
                                  'forgotten password',
                        style: AppText.ui(
                          size: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _editEmail(emailAccount),
                    ),
                  ListTile(
                    key: TestKeys.settingsTokens,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.key_outlined),
                    title: const Text('API tokens'),
                    subtitle: Text(
                      'Create and revoke personal tokens for scripts and tools',
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/tokens'),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: TestKeys.settingsLogout,
                      onPressed: () => confirmLogout(context, ref),
                      icon: Icon(Icons.logout, size: 18, color: scheme.error),
                      label: Text(
                        'Log out',
                        style: AppText.ui(size: 14, color: scheme.error),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: TestKeys.settingsDeleteAccount,
                      onPressed: () => confirmDeleteAccount(context),
                      icon: Icon(
                        Icons.delete_forever_outlined,
                        size: 18,
                        color: scheme.error,
                      ),
                      label: Text(
                        'Delete account',
                        style: AppText.ui(size: 14, color: scheme.error),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // Administration is visible only to an admin; the server still
            // authorises every /admin/* call independently.
            if (role == 'admin') ...[
              const SizedBox(height: 20),
              const SectionTitle('Administration'),
              AppCard(
                child: ListTile(
                  key: TestKeys.settingsAdmin,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.admin_panel_settings_outlined),
                  title: const Text('Admin panel'),
                  subtitle: Text(
                    'Manage accounts, the shared meals and the audit log',
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/admin'),
                ),
              ),
            ],
            const SizedBox(height: 20),
            const SectionTitle('Server'),
            AppCard(
              child: Column(
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.dns_outlined),
                    title: const Text('Server URL'),
                    subtitle: Text(serverLabel, style: AppText.ui(size: 12)),
                    trailing: kIsWeb ? null : const Icon(Icons.edit_outlined),
                    onTap: kIsWeb ? null : _editServerUrl,
                  ),
                  ListTile(
                    key: TestKeys.settingsTestConnection,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.settings_ethernet),
                    title: const Text('Test connection'),
                    subtitle: Text(
                      'GET /healthz',
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    trailing: _testing
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.play_arrow_outlined),
                    onTap: _testing ? null : _testConnection,
                  ),
                  if (_connectionResult != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Icon(
                            _connectionFailed
                                ? Icons.error_outline
                                : Icons.check_circle_outline,
                            size: 16,
                            color: _connectionFailed
                                ? scheme.error
                                : scheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _connectionResult!,
                              style: AppText.ui(
                                size: 12,
                                color: _connectionFailed
                                    ? scheme.error
                                    : scheme.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const SectionTitle('Your plan'),
            _PlanCard(
              state: profileState,
              onUpdate: _updatePlan,
              onReset: _resetSetup,
              onRetry: () => ref.read(profileProvider.notifier).retry(),
            ),
            if (profileState.bundle?.healthConsent case final consent?) ...[
              const SizedBox(height: 20),
              const SectionTitle('Health data'),
              _healthDataCard(consent, profileState.bundle?.profile != null),
            ],
            const SizedBox(height: 20),
            const SectionTitle('Targets'),
            AppCard(
              child: ListTile(
                key: TestKeys.settingsGoals,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  settings.offline ? Icons.cloud_off : Icons.flag_outlined,
                ),
                title: const Text('Daily goals'),
                subtitle: Text(
                  settings.offline
                      ? '${_goalsSummary(settings.goals)} · offline'
                      : _goalsSummary(settings.goals),
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/goals'),
              ),
            ),
            const SizedBox(height: 20),
            const SectionTitle('Food search'),
            AppCard(
              child: ListTile(
                key: TestKeys.settingsLanguage,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.translate),
                title: const Text('Search language'),
                subtitle: Text(
                  _languageLabel(settings.preferences.language),
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
                trailing: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'en', label: Text('EN')),
                    ButtonSegment(value: 'pl', label: Text('PL')),
                  ],
                  selected: {settings.preferences.language},
                  onSelectionChanged: (selection) =>
                      _setLanguage(selection.first),
                ),
              ),
            ),
            const SizedBox(height: 20),
            const SectionTitle('Appearance'),
            AppCard(
              child: ListTile(
                key: TestKeys.settingsTheme,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.dark_mode_outlined),
                title: const Text('Theme'),
                subtitle: Text(
                  _themeLabel(settings.preferences.themeMode),
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
                trailing: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'system', label: Text('Auto')),
                    ButtonSegment(value: 'light', label: Text('Light')),
                    ButtonSegment(value: 'dark', label: Text('Dark')),
                  ],
                  selected: {settings.preferences.themeMode},
                  onSelectionChanged: (selection) =>
                      _setThemeMode(selection.first),
                ),
              ),
            ),
            const SizedBox(height: 20),
            const SectionTitle('About'),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppConfig.appName,
                    style: AppText.ui(size: 15, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Web and Android client for the FastAPI Diet Tracker server.\n'
                    'Default origin: ${AppConfig.defaultServer.isEmpty ? 'same origin' : AppConfig.defaultServer}',
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    healthDisclaimer,
                    key: TestKeys.settingsHealthNote,
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                  const PrivacyPolicyLink(),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // ODbL is a legal requirement for the imported product data (P3):
            // the attribution ships wherever that data can surface.
            OffAttributionCard(vintageLine: _vintageLine(meta)),
          ],
        ),
      ),
    );
  }

  Widget _healthDataCard(HealthConsent consent, bool hasProfile) {
    final scheme = Theme.of(context).colorScheme;
    final since = formatVintageDate(consent.grantedAt);
    return AppCard(
      key: TestKeys.settingsHealthData,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            consent.granted
                ? 'You agreed to storing your health data'
                      '${since == null ? '' : ' on $since'}.'
                : hasProfile
                ? 'Your health profile is waiting for your consent. Until '
                      'then your plan cannot be changed.'
                : 'No health data is stored. You will be asked before you set '
                      'up a plan.',
            style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
          ),
          if (consent.granted || hasProfile)
            Wrap(
              spacing: 8,
              children: [
                if (!consent.granted)
                  TextButton(
                    key: TestKeys.todayConsentReview,
                    onPressed: () =>
                        context.push('/health-consent?from=/settings'),
                    child: const Text('Review consent'),
                  ),
                TextButton(
                  key: TestKeys.healthConsentWithdraw,
                  onPressed: () async {
                    if (await confirmWithdrawConsent(context, ref) && mounted) {
                      showAppSnackBar(context, 'Health profile deleted');
                    }
                  },
                  child: Text(
                    'Withdraw consent and delete',
                    style: AppText.ui(size: 14, color: scheme.error),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  String _goalsSummary(Goals goals) =>
      '${goals.calorieGoal} kcal · P ${goals.proteinGoal.round()}g · '
      'C ${goals.carbsGoal.round()}g · F ${goals.fatGoal.round()}g';

  /// About's data-vintage line (ODbL currency): batch name + load date + the
  /// product count it carried. Null → no line (no import yet / meta offline).
  String? _vintageLine(FoodMeta? meta) {
    final batch = meta?.importBatch;
    if (batch == null) return null;
    final parts = <String>['Data vintage: $batch'];
    final loaded = formatVintageDate(meta?.loadedAt);
    if (loaded != null) parts.add('loaded $loaded');
    final count = meta?.productCount;
    if (count != null) parts.add('$count products');
    return parts.join(' · ');
  }

  String _themeLabel(String mode) => switch (mode) {
    'light' => 'Light',
    'dark' => 'Dark',
    _ => 'Follow system',
  };

  String _languageLabel(String code) => switch (code) {
    'pl' => 'Polish names first',
    _ => 'English names first',
  };
}

/// Settings → Your plan. Shows the last server bundle, never pretends an
/// offline/failed load is a plan, and exposes the two plan actions.
class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.state,
    required this.onUpdate,
    required this.onReset,
    required this.onRetry,
  });

  final ProfileState state;
  final VoidCallback onUpdate;
  final VoidCallback onReset;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final unavailable = state.status == ProfileGateStatus.unavailable;
    final bundle = state.bundle;
    final profile = bundle?.profile;
    final plan = bundle?.plan;

    if (unavailable) {
      return AppCard(
        key: TestKeys.settingsPlanUnavailable,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.cloud_off, size: 18, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    "Can't load your plan",
                    style: AppText.ui(size: 15, weight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              state.error ?? 'Connect to the server to see your plan. Nothing was changed.',
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            TextButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      );
    }

    // First profile sync: never claim "No plan yet" while the answer is still
    // in flight (the cached gate seed has a status but no bundle yet).
    if (bundle == null &&
        !state.offline &&
        state.status != ProfileGateStatus.unavailable) {
      return AppCard(
        key: TestKeys.settingsPlanLoading,
        child: Row(
          children: [
            const SizedBox(
              height: 18,
              width: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Text(
              'Loading your plan…',
              style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    if (profile == null) {
      if (state.offline) {
        return AppCard(
          key: TestKeys.settingsPlanOffline,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.cloud_off, size: 18, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Plan not available offline',
                      style: AppText.ui(size: 15, weight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Connect to the server to see your current plan. Nothing was '
                'changed.',
                style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              TextButton(onPressed: onRetry, child: const Text('Retry')),
            ],
          ),
        );
      }
      return AppCard(
        key: TestKeys.settingsPlan,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'No plan yet',
              style: AppText.ui(size: 15, weight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              'Set your goal and body details to get a calculated plan.',
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            FilledButton.tonal(
              key: TestKeys.settingsPlanUpdate,
              onPressed: onUpdate,
              child: const Text('Update plan'),
            ),
          ],
        ),
      );
    }

    final maintenance = profile.planMode == 'maintain';
    final goals = plan?.goals;
    final summary = goals == null
        ? 'Targets unavailable'
        : '${goals.calorieGoal} kcal · '
              'P ${goals.proteinGoal.round()} g · '
              'C ${goals.carbsGoal.round()} g · '
              'F ${goals.fatGoal.round()} g';
    final rate = plan?.effectiveRateKgPerWeek;
    final noDeficit = !maintenance && (rate == null || rate <= 0);
    final floor = profile.sex == 'male' ? '1,500' : '1,200';
    final rateText = maintenance
        ? 'Maintenance'
        : noDeficit
        ? 'No calorie deficit available at the $floor kcal safety floor'
        : '${_rateText(rate!)} → ${_dateText(plan?.projectedDate)}';
    final goalLabel = noDeficit
        ? 'No calorie deficit'
        : _goalLabel(profile.goalType);

    return AppCard(
      key: TestKeys.settingsPlan,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  goalLabel,
                  style: AppText.ui(size: 15, weight: FontWeight.w700),
                ),
              ),
              if (state.offline)
                Row(
                  key: TestKeys.settingsPlanOffline,
                  children: [
                    Icon(Icons.cloud_off, size: 14, color: scheme.error),
                    const SizedBox(width: 4),
                    Text(
                      'offline',
                      style: AppText.ui(size: 11, color: scheme.error),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            rateText,
            key: TestKeys.settingsPlanSummary,
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Text(
            summary,
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          if (profile.hasSafetyFlags) ...[
            const SizedBox(height: 8),
            Row(
              key: TestKeys.settingsPlanSafety,
              children: [
                Icon(Icons.shield_outlined, size: 15, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Targets are managed by your maintenance plan.',
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonal(
                key: TestKeys.settingsPlanUpdate,
                onPressed: onUpdate,
                child: const Text('Update plan'),
              ),
              OutlinedButton(
                key: TestKeys.settingsPlanReset,
                onPressed: onReset,
                child: Text(
                  'Reset setup',
                  style: AppText.ui(size: 14, color: scheme.error),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _goalLabel(String goal) => switch (goal) {
    'lose' => 'Lose weight',
    'gain' => 'Gain weight',
    _ => 'Maintain',
  };

  String _rateText(double rate) {
    final text = rate.toStringAsFixed(2);
    final trimmed = text.replaceAll(RegExp(r'0+$'), '');
    final clean = trimmed.endsWith('.')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
    return '$clean kg/week';
  }

  String _dateText(String? iso) {
    if (iso == null || iso.isEmpty) return 'no date';
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return iso;
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${parsed.day} ${months[parsed.month - 1]} ${parsed.year}';
  }
}
