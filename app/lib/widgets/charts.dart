import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../domain/models/weekly_summary.dart';
import '../theme.dart';

/// Seven (or more) bars of daily calories with the goal drawn as a dashed line.
/// Bars at or under the goal use the primary colour, over-goal bars the error
/// colour. Tapping a bar reports that day's `YYYY-MM-DD`.
class WeeklyCalorieChart extends StatelessWidget {
  const WeeklyCalorieChart({
    super.key,
    required this.summaries,
    required this.calorieGoal,
    required this.onSelectDay,
  });

  final List<DaySummary> summaries;
  final int calorieGoal;
  final ValueChanged<String> onSelectDay;

  /// Width kept free for the calorie labels, exposed so tests can work out
  /// where a bar actually is instead of hardcoding the same number.
  static const leftAxisReserved = 42.0;

  double get _maxY {
    final peak = summaries.fold<double>(
      0,
      (max, day) => day.totalCalories > max ? day.totalCalories : max,
    );
    final goal = calorieGoal.toDouble();
    return (peak > goal ? peak : goal) * 1.15 + 1;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final goal = calorieGoal.toDouble();

    return BarChart(
      BarChartData(
        alignment: BarChartAlignment.spaceAround,
        maxY: _maxY,
        barTouchData: BarTouchData(
          touchCallback: (event, response) {
            final index = response?.spot?.touchedBarGroupIndex;
            if (event is! FlTapUpEvent) return;
            if (index == null || index < 0 || index >= summaries.length) return;
            onSelectDay(summaries[index].date);
          },
        ),
        titlesData: FlTitlesData(
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              getTitlesWidget: (value, meta) {
                final i = value.toInt();
                if (i < 0 || i >= summaries.length) {
                  return const SizedBox.shrink();
                }
                final date = DateTime.tryParse(summaries[i].date);
                if (date == null) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    DateFormat.E().format(date).substring(0, 1),
                    style: AppText.ui(size: 11, color: scheme.onSurfaceVariant),
                  ),
                );
              },
            ),
          ),
          leftTitles: const AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: leftAxisReserved,
            ),
          ),
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
        ),
        gridData: const FlGridData(show: false),
        borderData: FlBorderData(show: false),
        extraLinesData: ExtraLinesData(
          horizontalLines: [
            HorizontalLine(
              y: goal,
              color: scheme.primary.withValues(alpha: 0.5),
              strokeWidth: 2,
              dashArray: const [6, 4],
              label: HorizontalLineLabel(
                show: true,
                alignment: Alignment.topRight,
                style: AppText.ui(size: 10, color: scheme.primary),
                labelResolver: (_) => 'goal',
              ),
            ),
          ],
        ),
        barGroups: [
          for (var i = 0; i < summaries.length; i++)
            BarChartGroupData(
              x: i,
              barRods: [
                BarChartRodData(
                  toY: summaries[i].totalCalories,
                  color: summaries[i].totalCalories <= goal
                      ? scheme.primary
                      : scheme.error,
                  width: 18,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(6),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
