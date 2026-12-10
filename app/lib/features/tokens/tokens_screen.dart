import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../domain/models/personal_access_token.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/pager.dart';
import 'tokens_provider.dart';
import 'widgets/create_token_dialog.dart';
import 'widgets/show_once_token_dialog.dart';

/// The user's Personal Access Tokens: list, create (with a show-once panel),
/// revoke one and revoke all.
///
/// Revoked rows are retained server-side and shown here with a **Revoked** chip
/// and no revoke action, so the list doubles as history. The plaintext token is
/// never held by this screen: it exists only inside the create/show-once dialogs.
class TokensScreen extends ConsumerStatefulWidget {
  const TokensScreen({super.key});

  @override
  ConsumerState<TokensScreen> createState() => _TokensScreenState();
}

class _TokensScreenState extends ConsumerState<TokensScreen> {
  Future<void> _refresh(int page) async {
    ref.invalidate(tokensListProvider(page));
    await ref.read(tokensListProvider(page).future);
  }

  Future<void> _create() async {
    final created = await showCreateTokenDialog(context);
    if (created == null || !mounted) return;
    // The plaintext token lives only in this dialog; dismissing it loses it.
    await showTokenOnceDialog(context, token: created.token);
  }

  Future<void> _revoke(PersonalAccessToken token) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Revoke token?',
      message:
          '“${token.name}” will stop working immediately. This cannot be undone.',
      confirmLabel: 'Revoke',
      confirmKey: TestKeys.tokensRevokeConfirm,
    );
    if (!confirmed || !mounted) return;
    final ok = await ref.read(tokensActionsProvider.notifier).revoke(token.id);
    if (!mounted) return;
    if (ok) {
      showAppSnackBar(context, 'Token revoked');
    } else {
      showAppSnackBar(
        context,
        ref.read(tokensActionsProvider).error ?? 'Could not revoke token',
        isError: true,
      );
    }
  }

  Future<void> _revokeAll() async {
    final confirmed = await confirmDialog(
      context,
      title: 'Revoke all tokens?',
      message:
          'Every active API token will stop working immediately. '
          'This cannot be undone.',
      confirmLabel: 'Revoke all',
      confirmKey: TestKeys.tokensRevokeAllConfirm,
    );
    if (!confirmed || !mounted) return;
    final revoked = await ref.read(tokensActionsProvider.notifier).revokeAll();
    if (!mounted) return;
    if (revoked == null) {
      showAppSnackBar(
        context,
        ref.read(tokensActionsProvider).error ?? 'Could not revoke tokens',
        isError: true,
      );
      return;
    }
    showAppSnackBar(
      context,
      revoked == 0
          ? 'No active tokens to revoke'
          : 'Revoked $revoked ${revoked == 1 ? 'token' : 'tokens'}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = ref.watch(tokensPageProvider);
    final tokensAsync = ref.watch(tokensListProvider(page));
    final result = tokensAsync.value;
    // A later page can legitimately be empty (e.g. the last one shrank after a
    // revoke) and `total` alone would hide the pager at the 50-row boundary.
    // Keep it visible on any page past the first, and trust the server's parsed
    // `has_prev`/`has_next` when it says there is more than one page.
    final showPager =
        tokensAsync.hasValue &&
        !tokensAsync.hasError &&
        (page > 1 ||
            (result?.total ?? 0) > tokensPageSize ||
            (result?.pagination.hasPrev ?? false) ||
            (result?.pagination.hasNext ?? false));

    return Scaffold(
      key: TestKeys.tokensScreen,
      appBar: AppBar(
        title: const Text('API tokens'),
        actions: [
          IconButton(
            key: TestKeys.tokensRefresh,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => _refresh(page),
          ),
          IconButton(
            key: TestKeys.tokensRevokeAll,
            tooltip: 'Revoke all',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: _revokeAll,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: TestKeys.tokensAdd,
        onPressed: _create,
        icon: const Icon(Icons.add),
        label: const Text('New token'),
      ),
      body: Column(
        children: [
          const _UsageHint(),
          Expanded(
            child: tokensAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(key: TestKeys.loading),
              ),
              error: (error, _) => ErrorView(
                title: 'Cannot load API tokens',
                message: error is ApiException ? error.message : '$error',
                onRetry: () => ref.invalidate(tokensListProvider(page)),
              ),
              data: (result) => RefreshIndicator(
                onRefresh: () => _refresh(page),
                child: result.items.isEmpty
                    ? ListView(
                        padding: const EdgeInsets.all(16),
                        children: const [
                          EmptyState(
                            key: TestKeys.tokensEmpty,
                            title: 'No API tokens yet',
                            icon: Icons.key_outlined,
                            message:
                                'API tokens let scripts and tools call the '
                                'Diet Tracker API as you. Create one — it is '
                                'shown only once.',
                          ),
                        ],
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                        itemCount: result.items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, index) => _TokenCard(
                          token: result.items[index],
                          onRevoke: _revoke,
                        ),
                      ),
              ),
            ),
          ),
          if (showPager)
            // Keep the pager clear of the floating "New token" button.
            Padding(
              padding: const EdgeInsets.only(bottom: 72),
              child: Pager(
                page: page,
                total: result!.total,
                limit: tokensPageSize,
                prevKey: TestKeys.tokensPagePrev,
                nextKey: TestKeys.tokensPageNext,
                onPageChanged: (page) =>
                    ref.read(tokensPageProvider.notifier).setPage(page),
              ),
            ),
        ],
      ),
    );
  }
}

/// A short, copy-pasteable example of what a PAT is for. The origin is shown as
/// `<server>` because on web the bundle is same-origin and on native it is
/// whatever the user configured.
class _UsageHint extends StatelessWidget {
  const _UsageHint();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: AppCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.terminal, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Text(
                  'Use it with a Bearer header',
                  style: AppText.ui(size: 13, weight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SelectableText(
              'curl -H "Authorization: Bearer pat_…" <server>/api/v1/meals',
              style: AppText.ui(
                size: 12,
                color: scheme.onSurfaceVariant,
              ).copyWith(fontFamily: 'monospace'),
            ),
          ],
        ),
      ),
    );
  }
}

class _TokenCard extends StatelessWidget {
  const _TokenCard({required this.token, required this.onRevoke});

  final PersonalAccessToken token;
  final ValueChanged<PersonalAccessToken> onRevoke;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      key: TestKeys.tokenCard(token.id),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  token.name.isEmpty ? 'Unnamed token' : token.name,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.ui(size: 15, weight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              _StatusChip(
                active: token.active,
                key: TestKeys.tokenStatus(token.id),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.key_outlined,
                size: 15,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  token.tokenPrefix.isEmpty ? '—' : '${token.tokenPrefix}…',
                  overflow: TextOverflow.ellipsis,
                  style: AppText.ui(
                    size: 13,
                    color: scheme.onSurfaceVariant,
                  ).copyWith(fontFamily: 'monospace'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Created ${_stamp(token.createdAt)} · '
                  'Last used ${token.lastUsedAt == null ? 'never' : _stamp(token.lastUsedAt)}',
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
              ),
              if (token.active)
                TextButton.icon(
                  key: TestKeys.tokenRevoke(token.id),
                  onPressed: () => onRevoke(token),
                  icon: Icon(Icons.block, size: 16, color: scheme.error),
                  label: Text(
                    'Revoke',
                    style: AppText.ui(size: 13, color: scheme.error),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// `2026-12-10T09:00:00` → `2026-12-10 09:00`; a missing value is a dash.
  String _stamp(String? value) {
    if (value == null || value.isEmpty) return '—';
    final text = value.replaceFirst('T', ' ');
    return text.length >= 16 ? text.substring(0, 16) : text;
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({super.key, required this.active});

  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background = active ? scheme.primaryContainer : scheme.errorContainer;
    final foreground = active
        ? scheme.onPrimaryContainer
        : scheme.onErrorContainer;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        active ? 'Active' : 'Revoked',
        style: AppText.ui(size: 11, weight: FontWeight.w700, color: foreground),
      ),
    );
  }
}
