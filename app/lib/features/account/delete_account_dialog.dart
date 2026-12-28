import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../theme.dart';
import 'delete_account_provider.dart';

/// Explains what is deleted, asks for the current password and deletes the
/// account. Returns true when it is gone; by then the session has ended too.
///
/// A failure keeps the dialog open with the reason: a wrong password must not
/// sign the user out.
Future<bool> showDeleteAccountDialog(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => const _DeleteAccountDialog(),
    ) ??
    false;

class _DeleteAccountDialog extends ConsumerStatefulWidget {
  const _DeleteAccountDialog();

  @override
  ConsumerState<_DeleteAccountDialog> createState() =>
      _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends ConsumerState<_DeleteAccountDialog> {
  final _password = TextEditingController();
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    // Provider state must not change during a build.
    Future.microtask(() {
      if (mounted) ref.read(deleteAccountProvider.notifier).reset();
    });
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final messenger = ScaffoldMessenger.of(context);
    final deleted = await ref
        .read(deleteAccountProvider.notifier)
        .delete(_password.text);
    if (!deleted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Your account was deleted')));
    // The router may already have replaced this screen with the login one.
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = ref.watch(deleteAccountProvider);
    final server = ref.watch(authStateProvider.select((s) => s.baseUrl));
    // Not dismissible while the request runs: the outcome must be seen.
    return PopScope(
      canPop: !state.busy,
      child: AlertDialog(
        key: TestKeys.deleteAccountDialog,
        title: Text('Delete account?', style: AppText.display(size: 20)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'This permanently deletes your account'
                '${kIsWeb || server.isEmpty ? '' : ' on $server'}: '
                'your username and email, profile and body data, goals and '
                'settings, every logged meal, My Meals, custom foods and API '
                'tokens.',
                style: AppText.ui(size: 14),
              ),
              const SizedBox(height: 8),
              Text(
                'It cannot be undone.',
                style: AppText.ui(size: 14, weight: FontWeight.w700),
              ),
              const SizedBox(height: 16),
              TextField(
                key: TestKeys.deleteAccountPassword,
                controller: _password,
                enabled: !state.busy,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.password],
                decoration: InputDecoration(
                  labelText: 'Current password',
                  helperText: 'Required to confirm it is you.',
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Show password' : 'Hide password',
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              if (state.error != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    state.error!,
                    key: TestKeys.deleteAccountError,
                    style: AppText.ui(size: 13, color: scheme.error),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: state.busy ? null : () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: TestKeys.deleteAccountSubmit,
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: state.busy ? null : _submit,
            child: state.busy
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Delete permanently'),
          ),
        ],
      ),
    );
  }
}
