import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config.dart';
import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/auth_repository.dart';
import '../../domain/models/goals.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/server_url_dialog.dart';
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
    await ref.read(authStateProvider.notifier).setBaseUrl(url);
    if (!mounted) return;
    setState(() => _connectionResult = null);
    showAppSnackBar(context, 'Server URL updated');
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

  Future<void> _logout() async {
    final confirmed = await confirmDialog(
      context,
      title: 'Log out?',
      message: 'This removes the stored token from this device.',
      confirmLabel: 'Log out',
    );
    if (!confirmed) return;
    await ref.read(authStateProvider.notifier).signOut();
    if (mounted) context.go('/login');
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final auth = ref.watch(authStateProvider);
    final settings = ref.watch(settingsProvider);
    final username =
        ref.watch(currentUsernameProvider).asData?.value ?? auth.username;
    // Role from the session when the login response carried it; otherwise
    // from the refetched account. Display-only (B5 builds the admin panel).
    final account = ref.watch(currentAccountProvider).asData?.value;
    final role = auth.role.isNotEmpty ? auth.role : (account?.role ?? '');
    final serverLabel = kIsWeb
        ? 'Same origin (served by the API)'
        : auth.baseUrl.isEmpty
        ? AppConfig.defaultServer
        : auth.baseUrl;

    return Scaffold(
      key: TestKeys.settingsScreen,
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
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
                    child: Icon(Icons.person, color: scheme.onPrimaryContainer),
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
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                ),
                ListTile(
                  key: TestKeys.settingsTokens,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.key_outlined),
                  title: const Text('API tokens'),
                  subtitle: Text(
                    'Create and revoke personal tokens for scripts and tools',
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/tokens'),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: TestKeys.settingsLogout,
                    onPressed: _logout,
                    icon: Icon(Icons.logout, size: 18, color: scheme.error),
                    label: Text(
                      'Log out',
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
                  'Manage accounts, the shared recipes and the audit log',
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
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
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
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _goalsSummary(Goals goals) =>
      '${goals.calorieGoal} kcal · P ${goals.proteinGoal.round()}g · '
      'C ${goals.carbsGoal.round()}g · F ${goals.fatGoal.round()}g';

  String _themeLabel(String mode) => switch (mode) {
    'light' => 'Light',
    'dark' => 'Dark',
    _ => 'Follow system',
  };
}
