import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/account_email_repository.dart';
import '../../theme.dart';
import 'email_code_field.dart';
import 'email_messages.dart';

/// Adds, confirms or changes the account's address: the address and the current
/// password first, then the code. Returns true once the address is confirmed.
Future<bool> showEmailDialog(BuildContext context, {String? current}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _EmailDialog(current: current),
    ) ??
    false;

class _EmailDialog extends ConsumerStatefulWidget {
  const _EmailDialog({this.current});

  final String? current;

  @override
  ConsumerState<_EmailDialog> createState() => _EmailDialogState();
}

class _EmailDialogState extends ConsumerState<_EmailDialog> {
  late final _email = TextEditingController(text: widget.current);
  final _password = TextEditingController();
  final _code = TextEditingController();
  bool _sent = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_sent && !emailCodePattern.hasMatch(_code.text)) {
      setState(() => _error = emailCodeInvalidMessage);
      return;
    }
    if (_email.text.trim().isEmpty || _password.text.isEmpty) {
      setState(() => _error = 'Enter the address and your current password.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final repository = ref.read(accountEmailRepositoryProvider);
    try {
      if (_sent) {
        await repository.confirmEmailChange(_code.text);
        if (mounted) Navigator.pop(context, true);
        return;
      }
      await repository.requestEmailChange(
        email: _email.text,
        currentPassword: _password.text,
      );
      if (mounted) setState(() => _sent = true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = emailErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      key: TestKeys.emailDialog,
      title: Text('Email address', style: AppText.display(size: 20)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _sent
                  ? 'We sent a 6-digit code to ${_email.text.trim()}. If that '
                        'address already belongs to another account, the email '
                        'says so and contains no code.'
                  : 'A confirmed address lets you reset a forgotten password. '
                        'We use it for account messages only.',
              style: AppText.ui(size: 14),
            ),
            const SizedBox(height: 16),
            if (_sent)
              EmailCodeField(
                fieldKey: TestKeys.emailDialogCode,
                controller: _code,
                enabled: !_busy,
                onSubmitted: _submit,
              )
            else ...[
              TextField(
                key: TestKeys.emailDialogAddress,
                controller: _email,
                enabled: !_busy,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                decoration: const InputDecoration(labelText: 'Email'),
              ),
              const SizedBox(height: 12),
              TextField(
                key: TestKeys.emailDialogPassword,
                controller: _password,
                enabled: !_busy,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                onSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  labelText: 'Current password',
                ),
              ),
            ],
            if (_error != null)
              FormErrorText(_error!, key: TestKeys.emailDialogError),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        BusyButton(
          key: TestKeys.emailDialogSubmit,
          busy: _busy,
          label: _sent ? 'Confirm' : 'Send code',
          onPressed: _submit,
        ),
      ],
    ),
  );
}
