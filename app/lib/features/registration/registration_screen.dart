import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../theme.dart';
import '../../widgets/privacy_policy_link.dart';
import '../login/login_provider.dart';
import 'confirm_email_screen.dart';
import 'registration_provider.dart';

/// Self-registration (`docs/REGISTRATION_FLOWS.md` §3–4).
///
/// The screen opens on a status read, not on a form: only
/// `GET /api/v1/registration/status` can truthfully say whether an
/// administrator disabled sign-ups. A FAILED read is a connection problem with
/// a Retry — never the disabled copy.
class RegistrationScreen extends ConsumerStatefulWidget {
  const RegistrationScreen({super.key});

  @override
  ConsumerState<RegistrationScreen> createState() => _RegistrationScreenState();
}

class _RegistrationScreenState extends ConsumerState<RegistrationScreen> {
  final _username = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  final _usernameFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _confirmFocus = FocusNode();

  /// Fields the user has left (or a submit has visited). Field errors only
  /// appear after that, so the form does not shout while someone is typing.
  final _touched = <RegistrationField>{};

  /// Fields whose rule the docs check on blur (docs/REGISTRATION_FLOWS.md
  /// §4.2). Password length is a submit-time rule, so leaving the password
  /// field alone never raises an error by itself — the helper already states
  /// the rule.
  static const _blurCheckedFields = {
    RegistrationField.username,
    RegistrationField.email,
    RegistrationField.confirmPassword,
  };

  bool _obscurePassword = true;
  bool _obscureConfirm = true;

  @override
  void initState() {
    super.initState();
    _touchOnBlur(_usernameFocus, RegistrationField.username);
    _touchOnBlur(_emailFocus, RegistrationField.email);
    _touchOnBlur(_passwordFocus, RegistrationField.password);
    _touchOnBlur(_confirmFocus, RegistrationField.confirmPassword);
    // Every entry re-reads the switch, so an admin flip is picked up. Deferred
    // past the first frame: the controller writes provider state before its
    // first await, which must not happen during this widget's initState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(registrationControllerProvider.notifier).checkStatus();
    });
  }

  @override
  void dispose() {
    _username.dispose();
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    _usernameFocus.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  void _touchOnBlur(FocusNode node, RegistrationField field) {
    node.addListener(() {
      if (node.hasFocus || !mounted) return;
      // Marking a field touched and checking it are separate steps: a later
      // blur of an already-touched field still refreshes its verdict.
      if (!_touched.contains(field)) setState(() => _touched.add(field));
      if (!_blurCheckedFields.contains(field)) return;
      _validateField(field);
    });
  }

  /// Re-checks one field against the values on screen right now.
  void _validateField(RegistrationField field) {
    ref
        .read(registrationControllerProvider.notifier)
        .validateField(
          field,
          username: _username.text,
          email: _email.text,
          password: _password.text,
          confirmPassword: _confirm.text,
        );
  }

  /// A touched field's error goes stale the moment it is edited; drop it and
  /// let the next blur or submit say whether the value is good now. Untouched
  /// fields are ignored, so typing never validates a field the user has not
  /// reached yet.
  void _clearErrorWhileEditing(RegistrationField field) {
    if (!_touched.contains(field)) return;
    final controller = ref.read(registrationControllerProvider.notifier);
    controller.clearFieldError(field);
    // The confirm rule compares the two passwords, so editing the password can
    // leave a mismatch on a touched confirm field that is no longer true.
    if (field == RegistrationField.password &&
        _touched.contains(RegistrationField.confirmPassword)) {
      controller.clearFieldError(RegistrationField.confirmPassword);
    }
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final outcome = await ref
        .read(registrationControllerProvider.notifier)
        .submit(
          username: _username.text,
          email: _email.text,
          password: _password.text,
          confirmPassword: _confirm.text,
        );
    if (!mounted) return;

    if (outcome == RegistrationSubmitOutcome.needsCode) {
      ref
          .read(pendingSignupProvider.notifier)
          .set(_username.text, _password.text);
      context.go('/registration/confirm');
      return;
    }

    if (outcome == RegistrationSubmitOutcome.active) {
      // Automatic approval: straight in. The router then opens the setup, which
      // starts with the health-data consent.
      final signedIn = await ref
          .read(loginControllerProvider.notifier)
          .signIn(username: _username.text, password: _password.text);
      if (!mounted) return;
      if (signedIn != LoginOutcome.signedIn) {
        // The account exists; the login screen shows why signing in failed.
        try {
          await ref
              .read(authStateProvider.notifier)
              .rememberUsername(_username.text);
        } catch (_) {
          // Only the pre-fill is lost.
        }
        if (!mounted) return;
        context.go('/login');
        return;
      }
      context.go('/today');
      return;
    }

    if (outcome == RegistrationSubmitOutcome.registered) {
      final name = _username.text.trim();
      // A pending account is not a session: remember who registered (so the
      // login form is pre-filled) and store no token.
      try {
        await ref.read(authStateProvider.notifier).rememberUsername(name);
      } catch (_) {
        // A device-store failure must not strand an account the server
        // already created.
      }
      if (!mounted) return;
      context.go(
        Uri(
          path: '/registration/pending',
          queryParameters: {
            'source': 'register',
            if (name.isNotEmpty) 'username': name,
          },
        ).toString(),
      );
      return;
    }

    // Validation is shown in full once a submit has been attempted; a server
    // failure may also have flagged a field. Either way, land the user on the
    // first one that needs attention.
    setState(() => _touched.addAll(RegistrationField.values));
    final first = ref.read(registrationControllerProvider).firstInvalidField;
    if (first != null) _focusField(first);
  }

  void _focusField(RegistrationField field) {
    switch (field) {
      case RegistrationField.username:
        _usernameFocus.requestFocus();
      case RegistrationField.email:
        _emailFocus.requestFocus();
      case RegistrationField.password:
        _passwordFocus.requestFocus();
      case RegistrationField.confirmPassword:
        _confirmFocus.requestFocus();
    }
  }

  String? _errorFor(RegistrationState state, RegistrationField field) {
    if (!_touched.contains(field)) return null;
    return state.fieldErrors[field];
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(registrationControllerProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      key: TestKeys.registerScreen,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ...switch (state.status) {
                    RegistrationStatus.loading => [
                      ..._header(
                        icon: Icons.person_add_alt,
                        title: 'Create account',
                        body: 'Checking whether this server accepts new accounts…',
                      ),
                      const SizedBox(height: 24),
                      const Center(
                        child: SizedBox(
                          height: 24,
                          width: 24,
                          child: CircularProgressIndicator(
                            key: TestKeys.registerStatusLoading,
                            strokeWidth: 2,
                          ),
                        ),
                      ),
                    ],
                    RegistrationStatus.disabled => _disabledView(state),
                    RegistrationStatus.unavailable => _unavailableView(
                      state,
                      scheme,
                    ),
                    RegistrationStatus.enabled => _form(state, scheme),
                  },
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // --- Shared chrome ---------------------------------------------------------

  Widget _iconTile(IconData icon, ColorScheme scheme) => Container(
    width: 64,
    height: 64,
    decoration: BoxDecoration(
      color: scheme.primaryContainer,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Icon(icon, size: 32, color: scheme.onPrimaryContainer),
  );

  List<Widget> _header({
    required IconData icon,
    required String title,
    required String body,
    Key? bodyKey,
    bool bodyLiveRegion = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final bodyText = Text(
      body,
      key: bodyKey,
      style: AppText.ui(size: 14, color: scheme.onSurfaceVariant),
    );
    return [
      Align(alignment: Alignment.centerLeft, child: _iconTile(icon, scheme)),
      const SizedBox(height: 16),
      Text(title, style: AppText.display(size: 28)),
      const SizedBox(height: 8),
      // A live region so a state change (e.g. "admin disabled it" or "cannot
      // check availability") is announced, not just repainted.
      if (bodyLiveRegion)
        Semantics(liveRegion: true, child: bodyText)
      else
        bodyText,
    ];
  }

  Widget _backToSignIn({bool primary = false}) {
    void goToLogin() => context.go('/login');
    if (primary) {
      return FilledButton(
        key: TestKeys.registerBackToLogin,
        onPressed: goToLogin,
        child: const Text('Back to sign in'),
      );
    }
    return TextButton(
      key: TestKeys.registerBackToLogin,
      onPressed: goToLogin,
      child: const Text('Back to sign in'),
    );
  }

  // --- States ---------------------------------------------------------------

  /// Registration is off: a normal, neutral state. The copy names the admin
  /// decision so the user cannot read it as their own failure.
  List<Widget> _disabledView(RegistrationState state) => [
    ..._header(
      icon: Icons.lock_outline,
      title: state.disabledDuringSubmit
          ? registrationDisabledDuringSubmitMessage
          : 'Registration is disabled',
      body: registrationDisabledMessage,
      bodyKey: TestKeys.registerDisabled,
      bodyLiveRegion: true,
    ),
    const SizedBox(height: 24),
    _backToSignIn(primary: true),
  ];

  /// The status read failed. Deliberately does NOT claim an admin disabled
  /// registration: an unreachable server is not an answer.
  List<Widget> _unavailableView(
    RegistrationState state,
    ColorScheme scheme,
  ) => [
    ..._header(
      icon: Icons.settings_ethernet,
      title: 'Cannot check registration availability',
      body: registrationStatusFailedMessage,
      bodyKey: TestKeys.registerStatusError,
      bodyLiveRegion: true,
    ),
    if (state.statusMessage != null) ...[
      const SizedBox(height: 8),
      Text(
        state.statusMessage!,
        style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
      ),
    ],
    const SizedBox(height: 24),
    FilledButton(
      key: TestKeys.registerStatusRetry,
      onPressed: state.busy
          ? null
          : () =>
                ref.read(registrationControllerProvider.notifier).checkStatus(),
      child: const Text('Retry'),
    ),
    const SizedBox(height: 4),
    _backToSignIn(),
  ];

  /// What happens with a forgotten password differs per server.
  String _passwordNote(RegistrationState state) => state.emailVerification
      ? 'If you forget your password, you can reset it with your email address.'
      : state.passwordReset
      ? 'To be able to reset a forgotten password, confirm an email address in '
            'Settings after signing in.'
      : 'Keep your password safe: a forgotten password cannot be reset '
            'automatically.';

  List<Widget> _form(RegistrationState state, ColorScheme scheme) => [
    ..._header(
      icon: Icons.person_add_alt,
      title: 'Create account',
      body: state.needsApproval
          ? 'An administrator reviews new accounts before they can sign in. '
                'You will not be signed in automatically.'
          : 'Your account works right away. Next you can set up your targets.',
    ),
    const SizedBox(height: 24),
    TextField(
      key: TestKeys.registerUsername,
      controller: _username,
      focusNode: _usernameFocus,
      enabled: !state.busy,
      textInputAction: TextInputAction.next,
      autofillHints: const [AutofillHints.newUsername],
      onChanged: (_) => _clearErrorWhileEditing(RegistrationField.username),
      decoration: InputDecoration(
        labelText: 'Username',
        prefixIcon: const Icon(Icons.person_outline),
        errorText: _errorFor(state, RegistrationField.username),
      ),
    ),
    const SizedBox(height: 12),
    TextField(
      key: TestKeys.registerEmail,
      controller: _email,
      focusNode: _emailFocus,
      enabled: !state.busy,
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.next,
      autofillHints: const [AutofillHints.email],
      onChanged: (_) => _clearErrorWhileEditing(RegistrationField.email),
      decoration: InputDecoration(
        labelText: state.emailVerification ? 'Email' : 'Email (optional)',
        helperText: state.emailVerification
            ? 'We send a code to it to confirm your account.'
            : null,
        prefixIcon: const Icon(Icons.mail_outline),
        errorText: _errorFor(state, RegistrationField.email),
      ),
    ),
    const SizedBox(height: 12),
    TextField(
      key: TestKeys.registerPassword,
      controller: _password,
      focusNode: _passwordFocus,
      enabled: !state.busy,
      obscureText: _obscurePassword,
      textInputAction: TextInputAction.next,
      autofillHints: const [AutofillHints.newPassword],
      onChanged: (_) => _clearErrorWhileEditing(RegistrationField.password),
      onSubmitted: (_) => _focusField(RegistrationField.confirmPassword),
      decoration: InputDecoration(
        labelText: 'Password',
        helperText: 'At least 8 characters',
        prefixIcon: const Icon(Icons.lock_outline),
        errorText: _errorFor(state, RegistrationField.password),
        suffixIcon: IconButton(
          tooltip: _obscurePassword ? 'Show password' : 'Hide password',
          icon: Icon(
            _obscurePassword
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
          onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
        ),
      ),
    ),
    const SizedBox(height: 12),
    TextField(
      key: TestKeys.registerConfirmPassword,
      controller: _confirm,
      focusNode: _confirmFocus,
      enabled: !state.busy,
      obscureText: _obscureConfirm,
      textInputAction: TextInputAction.done,
      autofillHints: const [AutofillHints.newPassword],
      onChanged: (_) =>
          _clearErrorWhileEditing(RegistrationField.confirmPassword),
      onSubmitted: state.busy ? null : (_) => _submit(),
      decoration: InputDecoration(
        labelText: 'Confirm password',
        prefixIcon: const Icon(Icons.lock_outline),
        errorText: _errorFor(state, RegistrationField.confirmPassword),
        suffixIcon: IconButton(
          tooltip: _obscureConfirm ? 'Show password' : 'Hide password',
          icon: Icon(
            _obscureConfirm
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
          onPressed: () => setState(() => _obscureConfirm = !_obscureConfirm),
        ),
      ),
    ),
    const SizedBox(height: 12),
    Text(
      '${_passwordNote(state)}\n'
      'Diet Tracker is for adults. By creating an account you confirm that you '
      'are 18 or older.',
      key: TestKeys.registerNotes,
      style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
    ),
    if (state.error != null) ...[
      const SizedBox(height: 12),
      Semantics(
        liveRegion: true,
        label: state.error,
        excludeSemantics: true,
        child: Text(
          state.error!,
          key: TestKeys.registerError,
          textAlign: TextAlign.center,
          style: AppText.ui(size: 13, color: scheme.error),
        ),
      ),
    ],
    const SizedBox(height: 20),
    FilledButton(
      key: TestKeys.registerSubmit,
      onPressed: state.busy ? null : _submit,
      child: state.busy
          ? const SizedBox(
              height: 20,
              width: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(state.needsApproval ? 'Request account' : 'Create account'),
    ),
    const SizedBox(height: 4),
    const PrivacyPolicyLink(),
    _backToSignIn(),
  ];
}
