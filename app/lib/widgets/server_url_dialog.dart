import 'package:flutter/material.dart';

import '../core/config/server_url_policy.dart';
import '../core/config/test_keys.dart';
import '../theme.dart';

/// Asks for a new API origin. Returns the trimmed value, or `null` when the
/// user cancels or leaves it empty.
///
/// A URL this build may not use (http:// in a release build) keeps the dialog
/// open and says why.
///
/// Only reachable on native targets: on web the bundle is served by the API
/// itself, so the origin is never configurable.
Future<String?> showServerUrlDialog(
  BuildContext context, {
  required String current,
  required String hint,
}) async {
  final result = await showDialog<String>(
    context: context,
    builder: (_) => _ServerUrlDialog(current: current, hint: hint),
  );
  final url = result?.trim();
  return (url == null || url.isEmpty) ? null : url;
}

/// Owns its controller for as long as the dialog (and its exit transition) is
/// in the tree — disposing it from the caller would use it after dispose.
class _ServerUrlDialog extends StatefulWidget {
  const _ServerUrlDialog({required this.current, required this.hint});

  final String current;
  final String hint;

  @override
  State<_ServerUrlDialog> createState() => _ServerUrlDialogState();
}

class _ServerUrlDialogState extends State<_ServerUrlDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.current,
  );
  String? _error;

  void _save() {
    final url = _controller.text;
    // Empty means "no change", as before.
    final error = url.trim().isEmpty ? null : serverUrlError(url);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(context, url);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Server URL', style: AppText.display(size: 20)),
      content: TextField(
        key: TestKeys.settingsServerUrl,
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.url,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        decoration: InputDecoration(
          hintText: widget.hint,
          errorText: _error,
          errorMaxLines: 3,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.settingsServerSave,
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
