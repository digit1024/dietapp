import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/account_email_repository.dart';
import '../account/email_code_field.dart';
import '../account/email_messages.dart';
import 'login_provider.dart';

/// "Forgot password?": an address, then the code from the email and a new
/// password. It never says whether the address has an account.
class ResetPasswordScreen extends ConsumerStatefulWidget {
  const ResetPasswordScreen({super.key});

  @override
  ConsumerState<ResetPasswordScreen> createState() =>
      _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends ConsumerState<ResetPasswordScreen> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  bool _requested = false;
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = emailErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _request() async {
    if (!_email.text.trim().contains(RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$'))) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    await _run(() async {
      await ref
          .read(accountEmailRepositoryProvider)
          .requestPasswordReset(
            baseUrl: ref.read(authStateProvider).baseUrl,
            email: _email.text,
          );
      if (mounted) setState(() => _requested = true);
    });
  }

  Future<void> _confirm() async {
    final problem = !emailCodePattern.hasMatch(_code.text)
        ? emailCodeInvalidMessage
        : _password.text.length < 8
        ? 'Password must be at least 8 characters.'
        : null;
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    await _run(() async {
      final username = await ref
          .read(accountEmailRepositoryProvider)
          .confirmPasswordReset(
            baseUrl: ref.read(authStateProvider).baseUrl,
            email: _email.text,
            code: _code.text,
            newPassword: _password.text,
          );
      final outcome = await ref
          .read(loginControllerProvider.notifier)
          .signIn(username: username, password: _password.text);
      if (!mounted) return;
      context.go(switch (outcome) {
        LoginOutcome.signedIn => '/today',
        LoginOutcome.pending => '/registration/pending?source=login',
        _ => '/login',
      });
    });
  }

  @override
  Widget build(BuildContext context) => EmailFormScaffold(
    key: TestKeys.resetScreen,
    icon: Icons.lock_reset,
    title: 'Reset your password',
    body: _requested
        ? 'If an account has confirmed this address, a 6-digit code is on its '
              'way. It works for 15 minutes. Check the spam folder too.\n'
              'A new password signs you out everywhere and disconnects API '
              'tokens and AI assistants.'
        : 'Enter the email address you confirmed for your account. We send a '
              'code to it.\n'
              'No confirmed address? Ask the people who run this server for '
              'help.',
    children: [
      TextField(
        key: TestKeys.resetEmail,
        controller: _email,
        enabled: !_busy && !_requested,
        keyboardType: TextInputType.emailAddress,
        autofillHints: const [AutofillHints.email],
        onSubmitted: (_) => _request(),
        decoration: const InputDecoration(
          labelText: 'Email',
          prefixIcon: Icon(Icons.mail_outline),
        ),
      ),
      if (_requested) ...[
        const SizedBox(height: 12),
        EmailCodeField(
          fieldKey: TestKeys.resetCode,
          controller: _code,
          enabled: !_busy,
        ),
        const SizedBox(height: 12),
        TextField(
          key: TestKeys.resetPassword,
          controller: _password,
          enabled: !_busy,
          obscureText: _obscure,
          autofillHints: const [AutofillHints.newPassword],
          onSubmitted: (_) => _confirm(),
          decoration: InputDecoration(
            labelText: 'New password',
            helperText: 'At least 8 characters',
            prefixIcon: const Icon(Icons.lock_outline),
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
      ],
      if (_error != null) FormErrorText(_error!, key: TestKeys.resetError),
      const SizedBox(height: 20),
      BusyButton(
        key: TestKeys.resetSubmit,
        busy: _busy,
        label: _requested ? 'Set new password' : 'Send code',
        onPressed: _requested ? _confirm : _request,
      ),
      const SizedBox(height: 4),
      if (_requested)
        TextButton(
          key: TestKeys.resetAgain,
          // Also the way back when the address had a typing error.
          onPressed: _busy
              ? null
              : () => setState(() {
                  _requested = false;
                  _error = null;
                  _code.clear();
                }),
          child: const Text('Send a new code'),
        ),
      TextButton(
        key: TestKeys.resetBack,
        onPressed: _busy ? null : () => context.go('/login'),
        child: const Text('Back to sign in'),
      ),
    ],
  );
}
