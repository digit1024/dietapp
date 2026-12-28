import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/test_keys.dart';
import '../../data/repositories/auth_repository.dart';
import '../../theme.dart';
import 'widgets/admin_audit_tab.dart';
import 'widgets/admin_error_view.dart';
import 'widgets/admin_mail_card.dart';
import 'widgets/admin_recipes_tab.dart';
import 'widgets/admin_registration_card.dart';
import 'widgets/admin_users_tab.dart';

/// The administration panel, reachable only from Settings for an admin.
///
/// Two gates protect it, and neither is the authorisation decision:
///  * this screen hides itself from a non-admin account (UX only),
///  * every list/action answers 403 from the server for a non-admin, which the
///    tabs render as an "access required" message with a way back.
class AdminScreen extends ConsumerWidget {
  const AdminScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountAsync = ref.watch(currentAccountProvider);
    final account = accountAsync.asData?.value;
    // A cold start persists only the token, so the role is refetched from
    // `/me`. Don't accuse the admin of having no access while that is in
    // flight — only decide once we have an answer (or a failure).
    if (accountAsync.isLoading && account == null) {
      return Scaffold(
        key: TestKeys.adminScreen,
        appBar: AppBar(title: const Text('Administration')),
        body: const Center(
          child: CircularProgressIndicator(key: TestKeys.loading),
        ),
      );
    }
    // A transient `/me` failure is NOT "this account is not an admin". Show a
    // load error with a Retry, and only fall through to the access gate when
    // the account really loaded and its role is not admin.
    if (accountAsync.hasError && account == null) {
      return Scaffold(
        key: TestKeys.adminScreen,
        appBar: AppBar(title: const Text('Administration')),
        body: AdminErrorView(
          error: accountAsync.error!,
          title: 'Cannot load your account',
          onRetry: () => ref.invalidate(currentAccountProvider),
        ),
      );
    }
    if (account == null || !account.isAdmin) {
      return Scaffold(
        key: TestKeys.adminScreen,
        appBar: AppBar(title: const Text('Administration')),
        body: Center(
          key: TestKeys.adminAccessDenied,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.lock_outline,
                  size: 44,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(height: 12),
                Text(
                  'Administrator access required',
                  style: AppText.ui(size: 16, weight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  'Your account does not have access to the admin panel.',
                  textAlign: TextAlign.center,
                  style: AppText.ui(
                    size: 13,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => _back(context),
                  child: const Text('Back'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        key: TestKeys.adminScreen,
        appBar: AppBar(
          title: const Text('Administration'),
          bottom: const TabBar(
            tabs: [
              Tab(key: TestKeys.adminUsersTab, text: 'Users'),
              Tab(key: TestKeys.adminRecipesTab, text: 'Shared meals'),
              Tab(key: TestKeys.adminAuditTab, text: 'Audit log'),
            ],
          ),
        ),
        body: const Column(
          children: [
            // The registration flag is instance-wide, not a list, so it sits
            // above the tabs instead of becoming a fourth one.
            Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: AdminRegistrationCard(),
            ),
            AdminMailCard(),
            Expanded(
              child: TabBarView(
                children: [AdminUsersTab(), AdminRecipesTab(), AdminAuditTab()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _back(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/settings');
    }
  }
}
