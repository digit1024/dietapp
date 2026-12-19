import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../theme.dart';

enum DateScope { day, week }

/// A compact prev / label / next pill; tapping the label opens a date picker.
///
/// Unlike a dashboard, a diet tracker lets you plan ahead, so navigating into
/// the future is allowed (the server simply returns empty days).
class DateNavigator extends StatelessWidget {
  const DateNavigator({
    super.key,
    required this.scope,
    required this.value,
    required this.onChanged,
    this.prevKey,
    this.nextKey,
  });

  final DateScope scope;
  final DateTime value;
  final ValueChanged<DateTime> onChanged;

  /// Optional keys so tests can find the arrows without matching on icons.
  final Key? prevKey;
  final Key? nextKey;

  DateTime _shift(int direction) => switch (scope) {
    DateScope.day => DateTime(value.year, value.month, value.day + direction),
    DateScope.week => DateTime(
      value.year,
      value.month,
      value.day + 7 * direction,
    ),
  };

  String get _label => switch (scope) {
    DateScope.day => DateFormat('EEE d MMM yyyy').format(value),
    DateScope.week =>
      '${DateFormat('d MMM').format(_weekStart)} – ${DateFormat('d MMM yyyy').format(value)}',
  };

  DateTime get _weekStart => value.subtract(const Duration(days: 6));

  IconData get _icon => switch (scope) {
    DateScope.day => Icons.calendar_today_rounded,
    DateScope.week => Icons.date_range_rounded,
  };

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: value,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 1, now.month, now.day),
      helpText: scope == DateScope.week
          ? 'Pick the week ending on'
          : 'Pick a date',
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(30),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: prevKey,
            tooltip: scope == DateScope.week ? 'Previous week' : 'Previous day',
            onPressed: () => onChanged(_shift(-1)),
            icon: const Icon(Icons.chevron_left),
          ),
          Flexible(
            // The label is the only stretchable part of the pill: on a
            // narrow surface it scales down instead of overflowing the Row
            // (proven 3.0 px at 460 dp; P3a close-out drive-by).
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: InkWell(
                onTap: () => _pick(context),
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(_icon, size: 16, color: scheme.primary),
                      const SizedBox(width: 6),
                      Text(
                        _label,
                        style: AppText.ui(size: 14, weight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            key: nextKey,
            tooltip: scope == DateScope.week ? 'Next week' : 'Next day',
            onPressed: () => onChanged(_shift(1)),
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}
