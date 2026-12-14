import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/test_keys.dart';
import '../../../data/repositories/auth_repository.dart';
import '../../../domain/models/admin_user.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/pager.dart';
import '../admin_providers.dart';
import 'admin_error_view.dart';
import 'user_dialogs.dart';

/// The Users tab: paged account metadata plus every account action.
///
/// Nothing here can render a user's meals or settings — [AdminUser] has no such
/// fields and the repository has no such call.
class AdminUsersTab extends ConsumerStatefulWidget {
  const AdminUsersTab({super.key});

  @override
  ConsumerState<AdminUsersTab> createState() => _AdminUsersTabState();
}

class _AdminUsersTabState extends ConsumerState<AdminUsersTab> {
  static const _limit = 20;
  int _page = 1;

  Future<void> _refresh() async {
    ref.invalidate(adminUsersProvider(_page));
    await ref.read(adminUsersProvider(_page).future);
  }

  void _report(String success, AdminUser? user) {
    if (!mounted) return;
    if (user == null) {
      showAppSnackBar(
        context,
        ref.read(adminActionsProvider).error ?? 'The action failed',
        isError: true,
      );
    } else {
      showAppSnackBar(context, success);
    }
  }

  Future<void> _createUser() async {
    final input = await showCreateUserDialog(context);
    if (input == null || !mounted) return;
    final user = await ref
        .read(adminActionsProvider.notifier)
        .createUser(
          username: input.username,
          password: input.password,
          email: input.email,
          role: input.role,
        );
    _report('Created ${input.username}', user);
  }

  Future<void> _runAction(String action, AdminUser user) async {
    final actions = ref.read(adminActionsProvider.notifier);
    switch (action) {
      case 'approve':
        _report('Approved ${user.username}', await actions.approve(user.id));
      case 'suspend':
        final reason = await showSuspendUserDialog(context);
        if (reason == null || !mounted) return;
        _report(
          'Suspended ${user.username}',
          await actions.suspend(user.id, reason: reason),
        );
      case 'reactivate':
        _report(
          'Reactivated ${user.username}',
          await actions.reactivate(user.id),
        );
      case 'role':
        final role = await showRoleDialog(context, user.role);
        if (role == null || role == user.role || !mounted) return;
        _report('Role changed to $role', await actions.setRole(user.id, role));
      case 'quota':
        final quota = await showQuotaDialog(context, user.maxPrivateRecipes);
        if (quota == null || !mounted) return;
        _report(
          quota.maxPrivateRecipes == null
              ? 'Quota reset to default'
              : 'Quota set to ${quota.maxPrivateRecipes}',
          await actions.setQuota(user.id, quota.maxPrivateRecipes),
        );
      case 'password':
        final password = await showResetPasswordDialog(context);
        if (password == null || !mounted) return;
        final updated = await actions.resetPassword(
          user.id,
          password: password,
        );
        // Never echo the password — only that it changed.
        _report('Password reset for ${user.username}', updated);
    }
  }

  @override
  Widget build(BuildContext context) {
    final usersAsync = ref.watch(adminUsersProvider(_page));
    // The server refuses an admin suspending or demoting itself; hide those
    // actions on the current account's own row. The id is only known once
    // `/me` resolves (a restart stores just the token), so fall back to the
    // unique username when the id is not yet available.
    final own = ref.watch(currentAccountProvider).asData?.value;
    final ownId = own?.id ?? 0;
    final ownUsername = own?.username ?? '';
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: [
              Text(
                'Accounts',
                style: AppText.ui(size: 14, weight: FontWeight.w700),
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                key: TestKeys.adminUsersCreate,
                onPressed: _createUser,
                icon: const Icon(Icons.person_add_alt, size: 18),
                label: const Text('Create user'),
              ),
            ],
          ),
        ),
        Expanded(
          child: usersAsync.when(
            loading: () => const Center(
              child: CircularProgressIndicator(key: TestKeys.loading),
            ),
            error: (error, _) => AdminErrorView(
              error: error,
              title: 'Cannot load accounts',
              onRetry: () => ref.invalidate(adminUsersProvider(_page)),
            ),
            data: (page) => RefreshIndicator(
              onRefresh: _refresh,
              child: page.items.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.all(16),
                      children: const [
                        EmptyState(
                          key: TestKeys.adminUsersEmpty,
                          title: 'No accounts yet',
                          icon: Icons.people_outline,
                        ),
                      ],
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      itemCount: page.items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, index) => _UserCard(
                        user: page.items[index],
                        isSelf:
                            (ownId != 0 && page.items[index].id == ownId) ||
                            (ownUsername.isNotEmpty &&
                                page.items[index].username == ownUsername),
                        onAction: _runAction,
                      ),
                    ),
            ),
          ),
        ),
        if (usersAsync.hasValue)
          Pager(
            page: _page,
            total: usersAsync.value!.total,
            limit: _limit,
            onPageChanged: (page) => setState(() => _page = page),
          ),
      ],
    );
  }
}

class _UserCard extends StatelessWidget {
  const _UserCard({
    required this.user,
    required this.isSelf,
    required this.onAction,
  });

  final AdminUser user;
  final bool isSelf;
  final void Function(String action, AdminUser user) onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        user.username,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.ui(size: 15, weight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _StatusChip(user: user),
                    if (user.setup.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      _SetupChip(user: user),
                    ],
                    if (user.isAdmin) ...[
                      const SizedBox(width: 6),
                      _LabelChip(
                        text: 'admin',
                        background: scheme.secondaryContainer,
                        foreground: scheme.onSecondaryContainer,
                      ),
                    ],
                  ],
                ),
                if (user.email != null && user.email!.isNotEmpty)
                  Text(
                    user.email!,
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                const SizedBox(height: 2),
                Text(
                  '${_quotaLabel(user.maxPrivateRecipes)} · '
                  '${user.mealCount} ${user.mealCount == 1 ? 'meal' : 'meals'}'
                  '${_joined(user.createdAt)}',
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            key: TestKeys.adminUserMenu(user.id),
            tooltip: 'Account actions',
            onSelected: (action) => onAction(action, user),
            itemBuilder: (_) => [
              if (user.isPending)
                PopupMenuItem(
                  key: TestKeys.adminUserApprove(user.id),
                  value: 'approve',
                  child: const Text('Approve'),
                ),
              if (!user.isSuspended && !isSelf)
                PopupMenuItem(
                  key: TestKeys.adminUserSuspend(user.id),
                  value: 'suspend',
                  child: const Text('Suspend'),
                ),
              if (user.isSuspended)
                PopupMenuItem(
                  key: TestKeys.adminUserReactivate(user.id),
                  value: 'reactivate',
                  child: const Text('Reactivate'),
                ),
              if (!isSelf)
                PopupMenuItem(
                  key: TestKeys.adminUserRole(user.id),
                  value: 'role',
                  child: const Text('Change role'),
                ),
              PopupMenuItem(
                key: TestKeys.adminUserQuota(user.id),
                value: 'quota',
                child: const Text('Set quota'),
              ),
              PopupMenuItem(
                key: TestKeys.adminUserPassword(user.id),
                value: 'password',
                child: const Text('Reset password'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _quotaLabel(int? quota) =>
      quota == null ? 'default quota' : 'quota $quota';

  String _joined(String? createdAt) => createdAt == null
      ? ''
      : ' · joined ${createdAt.length >= 10 ? createdAt.substring(0, 10) : createdAt}';
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.user});

  final AdminUser user;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground) = switch (user.status) {
      'active' => (scheme.primaryContainer, scheme.onPrimaryContainer),
      'suspended' => (scheme.errorContainer, scheme.onErrorContainer),
      _ => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
    };
    return _LabelChip(
      key: TestKeys.adminUserStatus(user.id),
      text: user.isSuspended
          ? 'suspended'
          : user.isPending
          ? 'pending'
          : user.isActive
          ? 'active'
          : user.status,
      background: background,
      foreground: foreground,
    );
  }
}

class _SetupChip extends StatelessWidget {
  const _SetupChip({required this.user});

  final AdminUser user;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground) = switch (user.setup) {
      'done' => (scheme.primaryContainer, scheme.onPrimaryContainer),
      'legacy' => (scheme.secondaryContainer, scheme.onSecondaryContainer),
      _ => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
    };
    return _LabelChip(
      key: TestKeys.adminUserSetup(user.id),
      text: user.setup,
      background: background,
      foreground: foreground,
    );
  }
}

class _LabelChip extends StatelessWidget {
  const _LabelChip({
    super.key,
    required this.text,
    required this.background,
    required this.foreground,
  });

  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: AppText.ui(size: 11, weight: FontWeight.w700, color: foreground),
      ),
    );
  }
}
