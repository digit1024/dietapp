import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../config.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/server_url_dialog.dart';
import '../account/account_actions.dart';
import '../registration/confirm_email_screen.dart';
import 'login_provider.dart';

/// Username + password sign-in against `POST /api/v1/login`. Replaces the old
/// pairing-code / API-key onboarding, which the FastAPI server does not have.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  // No hardcoded default: the field starts empty on a fresh install and is
  // pre-filled only with the last username THIS server confirmed.
  late final TextEditingController _username;
  final _password = TextEditingController();
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    _username = TextEditingController(
      text: ref.read(authStateProvider).rememberedUsername,
    );
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final outcome = await ref
        .read(loginControllerProvider.notifier)
        .signIn(username: _username.text, password: _password.text);
    if (!mounted) return;
    switch (outcome) {
      case LoginOutcome.signedIn:
        context.go('/today');
      case LoginOutcome.pending:
        context.go(_pendingLocation(_username.text));
      case LoginOutcome.unconfirmed:
        ref
            .read(pendingSignupProvider.notifier)
            .set(_username.text, _password.text);
        context.go('/registration/confirm');
      case LoginOutcome.failed:
        break;
    }
  }

  /// The approval screen after a correct password on a pending account. The
  /// username rides along as a query parameter so a reload keeps its context;
  /// the password never leaves this widget.
  String _pendingLocation(String username) {
    final name = username.trim();
    return Uri(
      path: '/registration/pending',
      queryParameters: {
        'source': 'login',
        if (name.isNotEmpty) 'username': name,
      },
    ).toString();
  }

  Future<void> _editServer() async {
    final current = ref.read(authStateProvider).baseUrl;
    final url = await showServerUrlDialog(
      context,
      current: current,
      hint: AppConfig.defaultServer,
    );
    if (url == null || !mounted) return;
    await changeServer(ref, url);
    if (!mounted) return;
    // Another server, another account history: show that server's pre-fill.
    _username.text = ref.read(authStateProvider).rememberedUsername;
    showAppSnackBar(context, 'Server URL updated');
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(loginControllerProvider);
    final auth = ref.watch(authStateProvider);
    final notice = ref.watch(sessionNoticeProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      key: TestKeys.loginScreen,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Icon(
                      Icons.restaurant_menu,
                      size: 32,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(AppConfig.appName, style: AppText.display(size: 30)),
                  const SizedBox(height: 4),
                  Text(
                    'Log meals, watch your macros, follow the trend',
                    textAlign: TextAlign.center,
                    style: AppText.ui(size: 14, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 28),
                  TextField(
                    key: TestKeys.loginUsername,
                    controller: _username,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Username',
                      prefixIcon: Icon(Icons.person_outline),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: TestKeys.loginPassword,
                    controller: _password,
                    obscureText: _obscure,
                    onSubmitted: state.busy ? null : (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: 'Password',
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
                  // Why the SERVER ended the previous session (e.g. the
                  // account was suspended while a valid token was stored).
                  // Shown until the next sign-in attempt clears it.
                  if (notice != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        notice,
                        key: TestKeys.loginNotice,
                        textAlign: TextAlign.center,
                        style: AppText.ui(size: 13, color: scheme.error),
                      ),
                    ),
                  if (state.error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        state.error!,
                        key: TestKeys.loginError,
                        textAlign: TextAlign.center,
                        style: AppText.ui(size: 13, color: scheme.error),
                      ),
                    ),
                  if (state.notice != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        state.notice!,
                        textAlign: TextAlign.center,
                        style: AppText.ui(size: 13, color: scheme.primary),
                      ),
                    ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: TestKeys.loginSubmit,
                      onPressed: state.busy ? null : _submit,
                      child: state.busy
                          ? const SizedBox(
                              height: 22,
                              width: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Sign in'),
                    ),
                  ),
                  const SizedBox(height: 4),
                  TextButton(
                    key: TestKeys.loginForgotPassword,
                    onPressed: state.busy
                        ? null
                        : () => context.go('/login/reset'),
                    // The mails name this label.
                    child: Text(
                      'Forgot password?',
                      style: AppText.ui(size: 14),
                    ),
                  ),
                  // Registration is always discoverable from here
                  // (docs/REGISTRATION_FLOWS.md §1). Secondary: signing in
                  // stays the only primary action on this screen.
                  TextButton.icon(
                    key: TestKeys.loginCreateAccount,
                    onPressed: state.busy
                        ? null
                        : () => context.go('/register'),
                    icon: const Icon(Icons.person_add_alt, size: 18),
                    label: Text(
                      'Create account',
                      style: AppText.ui(size: 14, weight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 16),
                  // Self-hosting helpers. Secondary on purpose: signing in is
                  // the only primary action on this screen.
                  if (!kIsWeb)
                    TextButton.icon(
                      key: TestKeys.loginServer,
                      onPressed: state.busy ? null : _editServer,
                      icon: const Icon(Icons.dns_outlined, size: 16),
                      label: Text(
                        auth.baseUrl.isEmpty
                            ? AppConfig.defaultServer
                            : auth.baseUrl,
                        style: AppText.ui(size: 12),
                      ),
                    ),
                  TextButton.icon(
                    key: TestKeys.loginTestConnection,
                    onPressed: state.busy ? null : _testConnection,
                    icon: const Icon(Icons.settings_ethernet, size: 16),
                    label: Text('Test connection', style: AppText.ui(size: 12)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _testConnection() =>
      ref.read(loginControllerProvider.notifier).testConnection();
}
