import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../widgets/common.dart';
import 'delete_account_dialog.dart';
import 'local_account_data.dart';

/// Asks, then signs out and goes to the login screen.
Future<void> confirmLogout(BuildContext context, WidgetRef ref) async {
  final auth = ref.read(authStateProvider.notifier);
  final confirmed = await confirmDialog(
    context,
    title: 'Log out?',
    message: 'This removes the stored token from this device.',
    confirmLabel: 'Log out',
  );
  if (!confirmed) return;
  await auth.signOut();
  if (context.mounted) context.go('/login');
}

/// The delete-account dialog, then the login screen once the account is gone.
Future<void> confirmDeleteAccount(BuildContext context) async {
  final deleted = await showDeleteAccountDialog(context);
  if (deleted && context.mounted) context.go('/login');
}

/// Points the app at [url]. For a different server, the session ends and
/// everything cached from the old one is removed BEFORE the new URL is set, so
/// nothing from one server is ever shown for, or sent to, another.
Future<void> changeServer(WidgetRef ref, String url) async {
  final auth = ref.read(authStateProvider.notifier);
  if (!isSameServer(ref.read(authStateProvider).baseUrl, url)) {
    await auth.signOut();
    await clearLocalAccountData(null);
  }
  await auth.setBaseUrl(url);
}

enum _AccountAction { logout, delete }

/// Log out and Delete account for the screens a signed-in user can be held on
/// before Settings is reachable (the gate and first-run setup).
class AccountMenuButton extends ConsumerWidget {
  const AccountMenuButton({super.key, this.enabled = true});

  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<_AccountAction>(
      key: TestKeys.accountMenu,
      enabled: enabled,
      tooltip: 'Account',
      icon: Icon(Icons.account_circle_outlined, color: scheme.onSurfaceVariant),
      onSelected: (action) => switch (action) {
        _AccountAction.logout => confirmLogout(context, ref),
        _AccountAction.delete => confirmDeleteAccount(context),
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          key: TestKeys.accountMenuLogout,
          value: _AccountAction.logout,
          child: Text('Log out'),
        ),
        PopupMenuItem(
          key: TestKeys.accountMenuDelete,
          value: _AccountAction.delete,
          child: Text('Delete account', style: TextStyle(color: scheme.error)),
        ),
      ],
    );
  }
}
