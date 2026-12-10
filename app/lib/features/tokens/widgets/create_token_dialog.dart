import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/test_keys.dart';
import '../../../domain/models/personal_access_token.dart';
import '../../../theme.dart';
import '../tokens_provider.dart';

/// Collects a token name and the current password (re-auth), then mints the
/// token. Returns the created token — plaintext included — or `null` when
/// dismissed.
///
/// A failure keeps the dialog open with an inline message: a wrong current
/// password (`403 bad_current_password`) must not sign the user out, and a
/// `409 token_limit_exceeded` / `429 rate_limited` / `422` is shown here too.
Future<PersonalAccessTokenCreated?> showCreateTokenDialog(
  BuildContext context,
) => showDialog<PersonalAccessTokenCreated>(
  context: context,
  builder: (_) => const _CreateTokenDialog(),
);

class _CreateTokenDialog extends ConsumerStatefulWidget {
  const _CreateTokenDialog();

  @override
  ConsumerState<_CreateTokenDialog> createState() => _CreateTokenDialogState();
}

class _CreateTokenDialogState extends ConsumerState<_CreateTokenDialog> {
  final _name = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    final password = _password.text;
    if (name.isEmpty) {
      setState(() => _error = 'Enter a name for the token');
      return;
    }
    if (password.isEmpty) {
      setState(() => _error = 'Enter your current password');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final created = await ref
        .read(tokensActionsProvider.notifier)
        .create(name: name, currentPassword: password);
    if (!mounted) return;
    if (created != null) {
      Navigator.pop(context, created);
      return;
    }
    setState(() {
      _busy = false;
      _error =
          ref.read(tokensActionsProvider).error ?? 'Could not create token';
    });
  }

  @override
  Widget build(BuildContext context) {
    // While the POST is in flight the dialog must not be dismissed (barrier tap
    // or system back): the server may mint the token, but its one-time plaintext
    // is only in this dialog. The explicit Cancel stays available when idle.
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text('New API token', style: AppText.display(size: 20)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: TestKeys.tokensCreateName,
                controller: _name,
                autofocus: true,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  helperText: 'A label to recognise this token later.',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: TestKeys.tokensCreatePassword,
                controller: _password,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: 'Current password',
                  helperText: 'Required to confirm it is you.',
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Show password' : 'Hide password',
                    icon: Icon(
                      _obscure ? Icons.visibility : Icons.visibility_off,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
                onSubmitted: (_) => _busy ? null : _submit(),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _error!,
                    key: TestKeys.tokensCreateError,
                    style: AppText.ui(
                      size: 12,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: TestKeys.tokensCreateSubmit,
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Create'),
          ),
        ],
      ),
    );
  }
}
