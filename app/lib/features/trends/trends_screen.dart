import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../domain/models/weekly_summary.dart';
import '../settings/settings_provider.dart';
import '../../theme.dart';
import '../../widgets/charts.dart';
import '../../widgets/common.dart';
import '../../widgets/date_navigator.dart';
import '../../widgets/macro_chips.dart';
import 'trends_provider.dart';

/// The week view: one bar per day against the calorie goal, plus averages.
class TrendsScreen extends ConsumerWidget {
  const TrendsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final weekAsync = ref.watch(weeklySummaryProvider);
    final goals = ref.watch(goalsProvider);
    final end = ref.watch(weekEndDateProvider);

    return Scaffold(
      key: TestKeys.weekScreen,
      appBar: AppBar(title: const Text('Week')),
      body: weekAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(key: TestKeys.loading),
        ),
        error: (error, _) => ErrorView(
          title: 'Cannot load the week',
          message: error is ApiException ? error.message : '$error',
          onRetry: () => ref.invalidate(weeklySummaryProvider),
        ),
        data: (week) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(weeklySummaryProvider);
            await ref.read(weeklySummaryProvider.future);
          },
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(
                child: DateNavigator(
                  scope: DateScope.week,
                  value: end,
                  prevKey: TestKeys.weekPrev,
                  nextKey: TestKeys.weekNext,
                  onChanged: (picked) =>
                      ref.read(weekEndDateProvider.notifier).set(picked),
                ),
              ),
              const SizedBox(height: 16),
              _AveragesCard(week: week, calorieGoal: goals.calorieGoal),
              const SizedBox(height: 16),
              SectionTitle('Calories per day'),
              SizedBox(
                key: TestKeys.weekChart,
                height: 240,
                child: WeeklyCalorieChart(
                  summaries: week.summaries,
                  calorieGoal: goals.calorieGoal,
                  onSelectDay: (date) => context.go('/today?date=$date'),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                week.summaries.any(
                      (day) => day.totalCalories > goals.calorieGoal,
                    )
                    ? 'Outlined bars are over your goal. Tap a bar to open that '
                          'day.'
                    : 'Tap a bar to open that day',
                textAlign: TextAlign.center,
                style: AppText.ui(
                  size: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}

class _AveragesCard extends StatelessWidget {
  const _AveragesCard({required this.week, required this.calorieGoal});

  final WeeklySummary week;
  final int calorieGoal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final onTarget = week.summaries
        .where((day) => day.totalCalories <= calorieGoal)
        .length;
    final range = week.summaries.isEmpty
        ? week.endDate
        : '${DateFormat('d MMM').format(_parse(week.summaries.first.date))} – '
              '${DateFormat('d MMM').format(_parse(week.endDate))}';

    return AppCard(
      key: TestKeys.weekAverages,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              AnimatedCount(
                week.averageCalories,
                style: AppText.display(size: 34, color: scheme.primary),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  'kcal / day avg',
                  style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '$range · $onTarget of ${week.summaries.length} days on target',
            style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          MacroChips(
            protein: week.averages['protein'] ?? 0,
            carbs: week.averages['carbs'] ?? 0,
            fat: week.averages['fat'] ?? 0,
          ),
        ],
      ),
    );
  }

  DateTime _parse(String date) => DateTime.tryParse(date) ?? DateTime.now();
}
