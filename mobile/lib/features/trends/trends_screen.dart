import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/config/test_keys.dart';
import '../../data/repositories/goals_repository.dart';
import 'trends_provider.dart';

class TrendsScreen extends ConsumerWidget {
  const TrendsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final weekAsync = ref.watch(weeklySummaryProvider);
    final goals = ref.watch(goalsProvider);
    final end = ref.watch(weekEndDateProvider);

    return Scaffold(
      key: TestKeys.weekScreen,
      appBar: AppBar(
        title: const Text('Week'),
        actions: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: () {
              ref.read(weekEndDateProvider.notifier).state =
                  end.subtract(const Duration(days: 7));
            },
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: () {
              ref.read(weekEndDateProvider.notifier).state =
                  end.add(const Duration(days: 7));
            },
          ),
        ],
      ),
      body: weekAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('$e'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => ref.invalidate(weeklySummaryProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (week) {
          final onTarget = week.summaries
              .where((d) => d.totalCalories <= goals.calorieGoal)
              .length;
          final maxY = [
            goals.calorieGoal.toDouble(),
            ...week.summaries.map((d) => d.totalCalories.toDouble()),
          ].reduce((a, b) => a > b ? a : b);

          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(weeklySummaryProvider);
              await ref.read(weeklySummaryProvider.future);
            },
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Avg ${week.averages['calories']!.round()} kcal/day',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text('$onTarget / ${week.summaries.length} days on target'),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 240,
                  child: BarChart(
                    BarChartData(
                      alignment: BarChartAlignment.spaceAround,
                      maxY: maxY * 1.15 + 1,
                      barTouchData: BarTouchData(
                        touchCallback: (event, response) {
                          final index = response?.spot?.touchedBarGroupIndex;
                          if (index != null && index < week.summaries.length) {
                            final date = week.summaries[index].date;
                            context.go('/today?date=$date');
                          }
                        },
                      ),
                      titlesData: FlTitlesData(
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            getTitlesWidget: (value, meta) {
                              final i = value.toInt();
                              if (i < 0 || i >= week.summaries.length) {
                                return const SizedBox.shrink();
                              }
                              final d = DateTime.parse(week.summaries[i].date);
                              return Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  DateFormat.E().format(d).substring(0, 1),
                                  style: const TextStyle(fontSize: 11),
                                ),
                              );
                            },
                          ),
                        ),
                        leftTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: true, reservedSize: 40),
                        ),
                        topTitles: const AxisTitles(),
                        rightTitles: const AxisTitles(),
                      ),
                      gridData: const FlGridData(show: false),
                      borderData: FlBorderData(show: false),
                      extraLinesData: ExtraLinesData(
                        horizontalLines: [
                          HorizontalLine(
                            y: goals.calorieGoal.toDouble(),
                            color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.5),
                            strokeWidth: 2,
                            dashArray: [6, 4],
                          ),
                        ],
                      ),
                      barGroups: [
                        for (var i = 0; i < week.summaries.length; i++)
                          BarChartGroupData(
                            x: i,
                            barRods: [
                              BarChartRodData(
                                toY: week.summaries[i].totalCalories.toDouble(),
                                color: week.summaries[i].totalCalories <=
                                        goals.calorieGoal
                                    ? Theme.of(context).colorScheme.primary
                                    : Theme.of(context).colorScheme.error,
                                width: 18,
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(6),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
