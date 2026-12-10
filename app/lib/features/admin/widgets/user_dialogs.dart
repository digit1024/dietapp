import 'package:flutter/material.dart';

import '../../../core/config/test_keys.dart';
import '../../../theme.dart';

/// The payload of the create-user dialog.
class NewUserInput {
  const NewUserInput({
    required this.username,
    required this.password,
    this.email,
    required this.role,
  });

  final String username;
  final String password;
  final String? email;
  final String role;
}

/// The payload of the quota dialog. A `null` [maxPrivateRecipes] means "clear
/// the override and use the instance default"; a non-null value is the new
/// integer limit.
class QuotaInput {
  const QuotaInput(this.maxPrivateRecipes);

  final int? maxPrivateRecipes;
}

/// Server-mirroring constraints (server/app/models.py).
final _usernameRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{2,31}$');
final _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
const _minPasswordLength = 8;

Future<NewUserInput?> showCreateUserDialog(BuildContext context) =>
    showDialog<NewUserInput>(
      context: context,
      builder: (_) => const _CreateUserDialog(),
    );

/// A mandatory-reason suspension dialog. Returns `null` when dismissed.
Future<String?> showSuspendUserDialog(BuildContext context) =>
    showDialog<String>(
      context: context,
      builder: (_) => const _SuspendDialog(),
    );

/// Pick a new role. Returns `null` when dismissed or unchanged.
Future<String?> showRoleDialog(BuildContext context, String current) =>
    showDialog<String>(
      context: context,
      builder: (_) => _RoleDialog(current: current),
    );

/// Set or clear the per-user recipe quota. Returns `null` when dismissed.
Future<QuotaInput?> showQuotaDialog(BuildContext context, int? current) =>
    showDialog<QuotaInput>(
      context: context,
      builder: (_) => _QuotaDialog(current: current),
    );

/// Ask for a new password. The caller must never echo it back.
Future<String?> showResetPasswordDialog(BuildContext context) =>
    showDialog<String>(
      context: context,
      builder: (_) => const _ResetPasswordDialog(),
    );

class _CreateUserDialog extends StatefulWidget {
  const _CreateUserDialog();

  @override
  State<_CreateUserDialog> createState() => _CreateUserDialogState();
}

class _CreateUserDialogState extends State<_CreateUserDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _email = TextEditingController();
  String _role = 'user';
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _email.dispose();
    super.dispose();
  }

  void _submit() {
    final username = _username.text.trim();
    final password = _password.text;
    final email = _email.text.trim();
    String? error;
    if (!_usernameRe.hasMatch(username)) {
      error =
          'Username must be 3–32 characters, starting with a letter or digit.';
    } else if (password.length < _minPasswordLength) {
      error = 'Password must be at least $_minPasswordLength characters.';
    } else if (email.isNotEmpty && !_emailRe.hasMatch(email)) {
      error = 'Enter a valid email address (or leave it blank).';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(
      context,
      NewUserInput(
        username: username,
        password: password,
        email: email.isEmpty ? null : email,
        role: _role,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create user'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: TestKeys.adminUserNewUsername,
              controller: _username,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Username'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: TestKeys.adminUserNewPassword,
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password',
                helperText: 'At least $_minPasswordLength characters',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: TestKeys.adminUserNewEmail,
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email (optional)'),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'user', label: Text('User')),
                  ButtonSegment(value: 'admin', label: Text('Admin')),
                ],
                selected: {_role},
                onSelectionChanged: (selection) =>
                    setState(() => _role = selection.first),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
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
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.adminUserNewSubmit,
          onPressed: _submit,
          child: const Text('Create'),
        ),
      ],
    );
  }
}

class _SuspendDialog extends StatefulWidget {
  const _SuspendDialog();

  @override
  State<_SuspendDialog> createState() => _SuspendDialogState();
}

class _SuspendDialogState extends State<_SuspendDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final valid = _reason.text.trim().isNotEmpty;
    return AlertDialog(
      title: const Text('Suspend account'),
      content: TextField(
        key: TestKeys.adminSuspendReason,
        controller: _reason,
        autofocus: true,
        maxLength: 500,
        maxLines: 3,
        minLines: 1,
        decoration: const InputDecoration(
          labelText: 'Reason (required)',
          helperText: 'Recorded in the audit log.',
        ),
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.adminSuspendSubmit,
          onPressed: valid
              ? () => Navigator.pop(context, _reason.text.trim())
              : null,
          child: const Text('Suspend'),
        ),
      ],
    );
  }
}

class _RoleDialog extends StatefulWidget {
  const _RoleDialog({required this.current});

  final String current;

  @override
  State<_RoleDialog> createState() => _RoleDialogState();
}

class _RoleDialogState extends State<_RoleDialog> {
  late String _role = widget.current == 'admin' ? 'admin' : 'user';

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Change role'),
      content: SegmentedButton<String>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 'user', label: Text('User')),
          ButtonSegment(value: 'admin', label: Text('Admin')),
        ],
        selected: {_role},
        onSelectionChanged: (selection) =>
            setState(() => _role = selection.first),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.adminRoleSubmit,
          onPressed: () => Navigator.pop(context, _role),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _QuotaDialog extends StatefulWidget {
  const _QuotaDialog({required this.current});

  final int? current;

  @override
  State<_QuotaDialog> createState() => _QuotaDialogState();
}

class _QuotaDialogState extends State<_QuotaDialog> {
  late final TextEditingController _value = TextEditingController(
    text: widget.current?.toString() ?? '',
  );

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  int? get _parsed => int.tryParse(_value.text.trim());

  bool get _valid =>
      _value.text.trim().isEmpty ||
      (_parsed != null && _parsed! >= 0 && _parsed! <= 2147483647);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Private recipe quota'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: TestKeys.adminQuotaValue,
            controller: _value,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Max private recipes',
              helperText: 'Leave blank or use “Use default”.',
            ),
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: TestKeys.adminQuotaClear,
          onPressed: () => Navigator.pop(context, const QuotaInput(null)),
          child: const Text('Use default'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.adminQuotaSubmit,
          onPressed: _valid && _parsed != null
              ? () => Navigator.pop(context, QuotaInput(_parsed))
              : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _ResetPasswordDialog extends StatefulWidget {
  const _ResetPasswordDialog();

  @override
  State<_ResetPasswordDialog> createState() => _ResetPasswordDialogState();
}

class _ResetPasswordDialogState extends State<_ResetPasswordDialog> {
  final _password = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final valid = _password.text.length >= _minPasswordLength;
    return AlertDialog(
      title: const Text('Reset password'),
      content: TextField(
        key: TestKeys.adminPasswordValue,
        controller: _password,
        autofocus: true,
        obscureText: _obscure,
        decoration: InputDecoration(
          labelText: 'New password',
          helperText: 'At least $_minPasswordLength characters',
          suffixIcon: IconButton(
            tooltip: _obscure ? 'Show password' : 'Hide password',
            icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.adminPasswordSubmit,
          onPressed: valid
              ? () => Navigator.pop(context, _password.text)
              : null,
          child: const Text('Reset'),
        ),
      ],
    );
  }
}
