import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/account_email_repository.dart';
import '../../widgets/common.dart';
import '../account/email_code_field.dart';
import '../account/email_messages.dart';
import '../login/login_provider.dart';

/// The username and password typed a moment ago. Confirming an address needs
/// both. Kept in memory only, never in the URL or in storage.
typedef SignupCredentials = ({String username, String password});

class PendingSignup extends Notifier<SignupCredentials?> {
  @override
  SignupCredentials? build() => null;

  void set(String username, String password) =>
      state = (username: username.trim(), password: password);

  void clear() => state = null;
}

final pendingSignupProvider =
    NotifierProvider<PendingSignup, SignupCredentials?>(PendingSignup.new);

/// Types in the code from the sign-up email, then signs in.
class ConfirmEmailScreen extends ConsumerStatefulWidget {
  const ConfirmEmailScreen({super.key});

  @override
  ConsumerState<ConfirmEmailScreen> createState() => _ConfirmEmailScreenState();
}

class _ConfirmEmailScreenState extends ConsumerState<ConfirmEmailScreen> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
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

  Future<void> _confirm(SignupCredentials account) async {
    if (!emailCodePattern.hasMatch(_code.text)) {
      setState(() => _error = emailCodeInvalidMessage);
      return;
    }
    await _run(() async {
      final status = await ref
          .read(accountEmailRepositoryProvider)
          .confirmSignup(
            baseUrl: ref.read(authStateProvider).baseUrl,
            username: account.username,
            password: account.password,
            code: _code.text,
          );
      // Signing in also remembers the username, and routes a pending account.
      final outcome = status == 'active'
          ? await ref
                .read(loginControllerProvider.notifier)
                .signIn(username: account.username, password: account.password)
          : LoginOutcome.pending;
      if (!mounted) return;
      ref.read(pendingSignupProvider.notifier).clear();
      context.go(switch (outcome) {
        LoginOutcome.signedIn => '/today',
        LoginOutcome.pending => Uri(
          path: '/registration/pending',
          queryParameters: {'source': 'register', 'username': account.username},
        ).toString(),
        // The account is fine; the login screen says why signing in failed.
        _ => '/login',
      });
    });
  }

  Future<void> _resend(SignupCredentials account) => _run(() async {
    await ref
        .read(accountEmailRepositoryProvider)
        .resendSignupCode(
          baseUrl: ref.read(authStateProvider).baseUrl,
          username: account.username,
          password: account.password,
        );
    if (mounted) showAppSnackBar(context, 'A new code is on its way');
  });

  void _leave() {
    ref.read(pendingSignupProvider.notifier).clear();
    context.go('/login');
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(pendingSignupProvider);
    final back = TextButton(
      key: TestKeys.confirmEmailBack,
      onPressed: _busy ? null : _leave,
      child: const Text('Back to sign in'),
    );
    // After a page reload the password is gone, on purpose.
    if (account == null) {
      return EmailFormScaffold(
        key: TestKeys.confirmEmailScreen,
        icon: Icons.mark_email_unread_outlined,
        title: 'Confirm your email',
        body: 'Sign in with your new username and password to enter the code.',
        children: [back],
      );
    }
    return EmailFormScaffold(
      key: TestKeys.confirmEmailScreen,
      icon: Icons.mark_email_unread_outlined,
      title: 'Confirm your email',
      body:
          'We sent a 6-digit code to the address you gave. It works for 15 '
          'minutes. Nothing there? Check the spam folder. If you already have '
          'an account with that address, the email tells you so instead.',
      children: [
        EmailCodeField(
          fieldKey: TestKeys.confirmEmailCode,
          controller: _code,
          enabled: !_busy,
          onSubmitted: () => _confirm(account),
        ),
        if (_error != null)
          FormErrorText(_error!, key: TestKeys.confirmEmailError),
        const SizedBox(height: 20),
        BusyButton(
          key: TestKeys.confirmEmailSubmit,
          busy: _busy,
          label: 'Confirm',
          onPressed: () => _confirm(account),
        ),
        const SizedBox(height: 4),
        TextButton(
          key: TestKeys.confirmEmailResend,
          onPressed: _busy ? null : () => _resend(account),
          child: const Text('Send a new code'),
        ),
        back,
      ],
    );
  }
}
