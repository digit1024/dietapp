import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/config/test_keys.dart';
import '../../../data/repositories/admin_repository.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../../account/email_messages.dart';
import '../admin_providers.dart';

/// One line about outgoing mail, with a test button. Absent when the server has
/// no mail settings (or is too old to say).
class AdminMailCard extends ConsumerStatefulWidget {
  const AdminMailCard({super.key});

  @override
  ConsumerState<AdminMailCard> createState() => _AdminMailCardState();
}

class _AdminMailCardState extends ConsumerState<AdminMailCard> {
  bool _busy = false;

  Future<void> _sendTest() async {
    setState(() => _busy = true);
    String? error;
    try {
      await ref.read(adminRepositoryProvider).sendTestMail();
    } on ApiException catch (e) {
      error = e.code == 'email_required'
          ? 'Add an email address to your own account in Settings first.'
          : emailErrorMessage(e);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ref.invalidate(adminMailProvider);
    showAppSnackBar(
      context,
      error ?? 'Test email sent to your own address',
      isError: error != null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final mail = ref.watch(adminMailProvider).value;
    if (mail == null || mail.isOff) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final full = mail.sentToday >= mail.dailyMax;
    final (text, bad) = switch (mail.state) {
      'failing' => ('Email is failing: ${mail.lastError ?? 'unknown'}', true),
      _ when full => ('Email: daily limit of ${mail.dailyMax} reached', true),
      'ok' => (
        'Email works · ${mail.sentToday} of ${mail.dailyMax} today',
        false,
      ),
      _ => ('Email is set up · nothing sent since the server started', false),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: AppCard(
        key: TestKeys.adminMailCard,
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(
          children: [
            Icon(
              bad ? Icons.error_outline : Icons.mail_outline,
              size: 18,
              color: bad ? scheme.error : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: AppText.ui(
                  size: 12,
                  color: bad ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(
              key: TestKeys.adminMailTest,
              onPressed: _busy ? null : _sendTest,
              child: Text(_busy ? 'Sending…' : 'Send test'),
            ),
          ],
        ),
      ),
    );
  }
}
