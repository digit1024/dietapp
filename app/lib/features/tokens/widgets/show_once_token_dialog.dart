import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/config/test_keys.dart';
import '../../../theme.dart';

/// Shows the newly minted plaintext token exactly once.
///
/// The token lives only in this ephemeral widget's [widget.token] and in the
/// clipboard after the user taps Copy — it is never written to storage, a cache,
/// or a log. Dismissing the dialog loses it; the only way to get another is to
/// create a new token (or, if a copy was lost, revoke this one).
Future<void> showTokenOnceDialog(
  BuildContext context, {
  required String token,
}) => showDialog<void>(
  context: context,
  builder: (_) => _TokenOnceDialog(token: token),
);

class _TokenOnceDialog extends StatefulWidget {
  const _TokenOnceDialog({required this.token});

  final String token;

  @override
  State<_TokenOnceDialog> createState() => _TokenOnceDialogState();
}

class _TokenOnceDialogState extends State<_TokenOnceDialog> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.token));
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: TestKeys.tokensShowOnce,
      title: Text('Copy your token', style: AppText.display(size: 20)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: SelectableText(
              widget.token,
              key: TestKeys.tokensShowOnceToken,
              style: AppText.ui(size: 13).copyWith(fontFamily: 'monospace'),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, size: 18, color: scheme.error),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Copy it now — you won’t see it again.',
                  style: AppText.ui(size: 13, color: scheme.error),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
        FilledButton.icon(
          key: TestKeys.tokensCopy,
          onPressed: _copy,
          icon: Icon(_copied ? Icons.check : Icons.copy, size: 18),
          label: Text(_copied ? 'Copied' : 'Copy'),
        ),
      ],
    );
  }
}
