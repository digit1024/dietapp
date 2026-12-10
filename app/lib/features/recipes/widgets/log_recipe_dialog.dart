import 'package:flutter/material.dart';

import '../../../core/config/test_keys.dart';
import '../../../core/utils/date_format.dart';
import '../../../theme.dart';

/// What the log-to-diary dialog collects. Dates/times are already in the wire
/// format (`YYYY-MM-DD` / `HH:MM`).
typedef RecipeLogInput = ({String date, String time, double servings});

/// A small dialog to choose when to log a recipe and how many servings.
///
/// Defaults: today, the current time, one serving. Returns null when dismissed.
Future<RecipeLogInput?> showRecipeLogDialog(
  BuildContext context, {
  required String recipeName,
  DateTime? now,
}) {
  return showDialog<RecipeLogInput>(
    context: context,
    builder: (_) => _LogRecipeDialog(recipeName: recipeName, now: now),
  );
}

class _LogRecipeDialog extends StatefulWidget {
  const _LogRecipeDialog({required this.recipeName, this.now});

  final String recipeName;
  final DateTime? now;

  @override
  State<_LogRecipeDialog> createState() => _LogRecipeDialogState();
}

class _LogRecipeDialogState extends State<_LogRecipeDialog> {
  late DateTime _date;
  late TimeOfDay _time;
  late final TextEditingController _servings = TextEditingController(text: '1');
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = widget.now ?? DateTime.now();
    _date = DateTime(now.year, now.month, now.day);
    _time = TimeOfDay(hour: now.hour, minute: now.minute);
  }

  @override
  void dispose() {
    _servings.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null) setState(() => _time = picked);
  }

  void _submit() {
    final servings = double.tryParse(_servings.text.trim());
    if (servings == null || servings <= 0) {
      setState(() => _error = 'Enter a serving count greater than 0');
      return;
    }
    Navigator.of(
      context,
    ).pop((date: formatDate(_date), time: _clock(_time), servings: servings));
  }

  String _clock(TimeOfDay value) =>
      '${value.hour.toString().padLeft(2, '0')}:'
      '${value.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('Log to diary', style: AppText.display(size: 20)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.recipeName,
            style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          ListTile(
            key: TestKeys.recipeLogDate,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.calendar_today_outlined),
            title: const Text('Date'),
            subtitle: Text(formatDate(_date)),
            onTap: _pickDate,
          ),
          ListTile(
            key: TestKeys.recipeLogTime,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.schedule_outlined),
            title: const Text('Time'),
            subtitle: Text(_clock(_time)),
            onTap: _pickTime,
          ),
          const SizedBox(height: 4),
          TextField(
            key: TestKeys.recipeLogServings,
            controller: _servings,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Servings'),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: AppText.ui(size: 12, color: scheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.recipeLogConfirm,
          onPressed: _submit,
          child: const Text('Log'),
        ),
      ],
    );
  }
}
