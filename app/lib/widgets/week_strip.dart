import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/test_keys.dart';
import '../core/utils/date_format.dart';
import '../domain/models/weekly_summary.dart';
import '../features/settings/settings_provider.dart';
import '../features/today/today_provider.dart';
import '../theme.dart';

/// The P7b day strip: the Monday-anchored week containing [selected] —
/// weekday letter, day number, and a GOAL dot per logged day (green within
/// the calorie goal, amber over). Tap selects a day; a horizontal drag steps
/// a whole week; the calendar icon opens the picker for longer jumps. Data
/// comes from the existing weekly-summary wire (P7 plan R7) — no server work.
class WeekStrip extends ConsumerWidget {
  const WeekStrip({super.key, required this.selected, required this.onChanged});

  final DateTime selected;
  final ValueChanged<DateTime> onChanged;

  static const _letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  DateTime get _monday =>
      selected.subtract(Duration(days: selected.weekday - 1));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final monday = _monday;
    final end = DateTime(monday.year, monday.month, monday.day + 6);
    final week = ref.watch(weekStripProvider(formatDate(end))).asData?.value;
    final byDate = {
      for (final d in week?.summaries ?? const <DaySummary>[]) d.date: d,
    };
    final goal = ref.watch(goalsProvider).calorieGoal;
    final palette = AppPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final today = DateTime.now();
    final todayIso = formatDate(today);

    return GestureDetector(
      key: TestKeys.weekStrip,
      onHorizontalDragEnd: (d) {
        final delta = d.primaryVelocity ?? 0;
        if (delta > 120) {
          onChanged(DateTime(selected.year, selected.month, selected.day - 7));
        } else if (delta < -120) {
          onChanged(DateTime(selected.year, selected.month, selected.day + 7));
        }
      },
      child: Row(
        children: [
          for (var i = 0; i < 7; i++)
            Expanded(
              child: _DayCell(
                day: DateTime(monday.year, monday.month, monday.day + i),
                iso: formatDate(
                  DateTime(monday.year, monday.month, monday.day + i),
                ),
                letter: _letters[i],
                summary:
                    byDate[formatDate(
                      DateTime(monday.year, monday.month, monday.day + i),
                    )],
                goal: goal,
                selected: i == selected.weekday - 1,
                isToday:
                    formatDate(
                      DateTime(monday.year, monday.month, monday.day + i),
                    ) ==
                    todayIso,
                green: palette.green,
                amber: palette.amber,
                scheme: scheme,
                onTap: () => onChanged(
                  DateTime(monday.year, monday.month, monday.day + i),
                ),
              ),
            ),
          // Longer jumps keep the picker (the strip itself steps by swipe).
          IconButton(
            key: TestKeys.weekStripPick,
            tooltip: 'Pick a date',
            visualDensity: VisualDensity.compact,
            onPressed: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: selected,
                firstDate: DateTime(2020),
                lastDate: DateTime(today.year + 1, today.month, today.day),
                helpText: 'Pick a date',
              );
              if (picked != null) onChanged(picked);
            },
            icon: const Icon(Icons.calendar_today_rounded, size: 18),
          ),
        ],
      ),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.iso,
    required this.letter,
    required this.summary,
    required this.goal,
    required this.selected,
    required this.isToday,
    required this.green,
    required this.amber,
    required this.scheme,
    required this.onTap,
  });

  final DateTime day;
  final String iso;
  final String letter;
  final DaySummary? summary;
  final int goal;
  final bool selected;
  final bool isToday;
  final Color green;
  final Color amber;
  final ColorScheme scheme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final logged = (summary?.mealCount ?? 0) > 0;
    final over = logged && summary!.totalCalories > goal;
    final status = !logged ? null : (over ? amber : green);
    return Semantics(
      selected: selected,
      label:
          '${formatMonthDay(day)}, '
          '${logged ? '${summary!.totalCalories.round()} kcal, '
                    '${over ? 'over goal' : 'within goal'}' : 'nothing logged'}',
      child: InkWell(
        key: TestKeys.weekDay(iso),
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              Text(
                letter,
                style: AppText.ui(
                  size: 11,
                  weight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: selected ? scheme.primary : null,
                  borderRadius: BorderRadius.circular(12),
                  border: isToday && !selected
                      ? Border.all(color: scheme.primary, width: 1)
                      : null,
                ),
                child: Text(
                  '${day.day}',
                  style: AppText.ui(
                    size: 15,
                    weight: isToday || selected
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: selected
                        ? scheme.onPrimary
                        : (isToday ? scheme.primary : scheme.onSurface),
                  ),
                ),
              ),
              const SizedBox(height: 3),
              SizedBox(
                height: 6,
                child: status == null
                    ? null
                    : DecoratedBox(
                        key: TestKeys.weekDayDot(iso),
                        decoration: BoxDecoration(
                          color: status,
                          shape: BoxShape.circle,
                        ),
                        child: const SizedBox(width: 6, height: 6),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
