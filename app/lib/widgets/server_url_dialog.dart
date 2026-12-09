import 'package:flutter/material.dart';

import '../core/config/test_keys.dart';
import '../theme.dart';

/// Asks for a new API origin. Returns the trimmed value, or `null` when the
/// user cancels or leaves it empty.
///
/// Only reachable on native targets: on web the bundle is served by the API
/// itself, so the origin is never configurable.
Future<String?> showServerUrlDialog(
  BuildContext context, {
  required String current,
  required String hint,
}) async {
  final controller = TextEditingController(text: current);
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('Server URL', style: AppText.display(size: 20)),
      content: TextField(
        key: TestKeys.settingsServerUrl,
        controller: controller,
        autofocus: true,
        keyboardType: TextInputType.url,
        decoration: InputDecoration(hintText: hint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.settingsServerSave,
          onPressed: () => Navigator.pop(dialogContext, controller.text),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  controller.dispose();
  final url = result?.trim();
  return (url == null || url.isEmpty) ? null : url;
}
