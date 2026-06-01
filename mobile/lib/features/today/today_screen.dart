import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import 'edit_meal_sheet.dart';
import '../../data/repositories/goals_repository.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/daily_summary.dart';
import '../../domain/models/meal.dart';
import 'today_provider.dart';
import 'widgets/calorie_ring.dart';
import 'widgets/macro_chips.dart';

class TodayScreen extends ConsumerWidget {
  const TodayScreen({super.key, this.initialDate});

  final String? initialDate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (initialDate != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final parts = initialDate!.split('-');
        if (parts.length == 3) {
          ref.read(selectedDateProvider.notifier).state = DateTime(
            int.parse(parts[0]),
            int.parse(parts[1]),
            int.parse(parts[2]),
          );
        }
      });
    }

    final selected = ref.watch(selectedDateProvider);
    final dateStr = formatDate(selected);
    final summaryAsync = ref.watch(dailySummaryProvider(dateStr));
    final goals = ref.watch(goalsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Today'),
        actions: [
          IconButton(
            key: TestKeys.todayPrevDay,
            icon: const Icon(Icons.chevron_left),
            onPressed: () {
              ref.read(selectedDateProvider.notifier).state =
                  selected.subtract(const Duration(days: 1));
            },
          ),
          IconButton(
            icon: const Icon(Icons.calendar_today),
            onPressed: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: selected,
                firstDate: DateTime(2020),
                lastDate: DateTime.now().add(const Duration(days: 365)),
              );
              if (picked != null) {
                ref.read(selectedDateProvider.notifier).state = picked;
              }
            },
          ),
          IconButton(
            key: TestKeys.todayNextDay,
            icon: const Icon(Icons.chevron_right),
            onPressed: () {
              ref.read(selectedDateProvider.notifier).state =
                  selected.add(const Duration(days: 1));
            },
          ),
        ],
      ),
      body: summaryAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => _ErrorView(
          message: e is ApiException ? e.message : e.toString(),
          onRetry: () => ref.invalidate(dailySummaryProvider(dateStr)),
          onReauth: e is ApiException && e.isUnauthorized
              ? () => context.go('/onboarding')
              : null,
        ),
        data: (summary) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(dailySummaryProvider(dateStr));
            await ref.read(dailySummaryProvider(dateStr).future);
          },
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                DateFormat.yMMMEd().format(selected),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      CalorieRing(
                        consumed: summary.totalCalories,
                        goal: goals.calorieGoal,
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: MacroChips(
                          protein: summary.totalProtein,
                          carbs: summary.totalCarbs,
                          fat: summary.totalFat,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                key: TestKeys.todayMealCount,
                '${summary.mealCount} meals logged',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 16),
              ..._mealSections(context, ref, summary, dateStr),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _mealSections(
    BuildContext context,
    WidgetRef ref,
    DailySummary summary,
    String dateStr,
  ) {
    final grouped = summary.mealsByType();
    if (grouped.isEmpty) {
      return [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(
                'No meals logged yet',
                key: TestKeys.todayEmpty,
              ),
            ),
          ),
        ),
      ];
    }

    return grouped.entries.map((entry) {
      final type = entry.key;
      final meals = entry.value;
      final kcal = meals.fold<int>(0, (int s, Meal m) => s + m.calories);
      return Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: ExpansionTile(
          initiallyExpanded: true,
          title: Text(
            '${_labelForType(type)} ($kcal kcal)',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          children: meals
              .map(
                (meal) => Dismissible(
                  key: TestKeys.mealDismissible(meal.id),
                  direction: DismissDirection.endToStart,
                  background: Container(
                    color: Theme.of(context).colorScheme.error,
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(right: 20),
                    child: const Icon(Icons.delete, color: Colors.white),
                  ),
                  confirmDismiss: (_) async {
                    return await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Delete meal?'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                key: TestKeys.deleteConfirm,
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Delete'),
                              ),
                            ],
                          ),
                        ) ??
                        false;
                  },
                  onDismissed: (_) async {
                    try {
                      await ref
                          .read(mealRepositoryProvider)
                          .deleteMeal(meal.id);
                      ref.invalidate(dailySummaryProvider(dateStr));
                      if (context.mounted) {
                        HapticFeedback.lightImpact();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Meal deleted')),
                        );
                      }
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Delete failed: $e')),
                        );
                      }
                    }
                  },
                  child: ListTile(
                    key: TestKeys.mealTile(meal.id),
                    title: Text(meal.mealName),
                    subtitle: Text(
                      '${meal.time} · ${meal.quantity} ${meal.unit}',
                    ),
                    trailing: Text('${meal.calories} kcal'),
                    onTap: () => showEditMealSheet(
                      context: context,
                      ref: ref,
                      meal: meal,
                      dateStr: dateStr,
                    ),
                  ),
                ),
              )
              .toList(),
        ),
      );
    }).toList();
  }

  String _labelForType(String type) {
    switch (type) {
      case 'breakfast':
        return 'Breakfast';
      case 'lunch':
        return 'Lunch';
      case 'dinner':
        return 'Dinner';
      case 'snack':
        return 'Snack';
      default:
        return 'Other';
    }
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({
    required this.message,
    required this.onRetry,
    this.onReauth,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback? onReauth;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 48),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('Retry')),
            if (onReauth != null) ...[
              const SizedBox(height: 8),
              TextButton(onPressed: onReauth, child: const Text('Reconnect')),
            ],
          ],
        ),
      ),
    );
  }
}
