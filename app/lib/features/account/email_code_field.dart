import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme.dart';

/// The six-digit field of every email-code form.
class EmailCodeField extends StatelessWidget {
  const EmailCodeField({
    super.key,
    required this.controller,
    this.fieldKey,
    this.enabled = true,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final Key? fieldKey;
  final bool enabled;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) => TextField(
    key: fieldKey,
    controller: controller,
    enabled: enabled,
    keyboardType: TextInputType.number,
    autofillHints: const [AutofillHints.oneTimeCode],
    inputFormatters: [
      // Pasting "123 456" works too.
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(6),
    ],
    onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
    decoration: const InputDecoration(
      labelText: '6-digit code',
      prefixIcon: Icon(Icons.pin_outlined),
    ),
  );
}

/// The one-line error under a form, announced to screen readers.
class FormErrorText extends StatelessWidget {
  const FormErrorText(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: AppText.ui(size: 13, color: Theme.of(context).colorScheme.error),
      ),
    ),
  );
}

/// The layout of the signed-out email screens: icon, title, text, content.
class EmailFormScaffold extends StatelessWidget {
  const EmailFormScaffold({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.children,
  });

  final IconData icon;
  final String title;
  final String body;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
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
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Icon(
                        icon,
                        size: 32,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(title, style: AppText.display(size: 28)),
                  const SizedBox(height: 8),
                  Text(
                    body,
                    style: AppText.ui(size: 14, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 24),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A primary button that shows a spinner while [busy].
class BusyButton extends StatelessWidget {
  const BusyButton({
    super.key,
    required this.busy,
    required this.label,
    required this.onPressed,
  });

  final bool busy;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: busy ? null : onPressed,
    child: busy
        ? const SizedBox(
            height: 20,
            width: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Text(label),
  );
}
