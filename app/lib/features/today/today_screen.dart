import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/auth_repository.dart';
import '../../data/repositories/goals_repository.dart';
import '../../domain/models/daily_summary.dart';
import '../../domain/models/goals.dart';
import '../../theme.dart';
import '../../widgets/calorie_ring.dart';
import '../../widgets/common.dart';
import '../../widgets/date_navigator.dart';
import '../../widgets/macro_chips.dart';
import 'today_provider.dart';
import 'widgets/meal_group_card.dart';

/// The day view: calorie ring, macro totals and the meals grouped by the
/// type the server derived from each meal's time.
class TodayScreen extends ConsumerStatefulWidget {
  const TodayScreen({super.key, this.initialDate});

  /// `YYYY-MM-DD` from `/today?date=`, used by the Week drill-down.
  final String? initialDate;

  @override
  ConsumerState<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends ConsumerState<TodayScreen> {
  @override
  void initState() {
    super.initState();
    ref.read(selectedDateProvider.notifier).fromIso(widget.initialDate);
  }

  @override
  void didUpdateWidget(TodayScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialDate != widget.initialDate) {
      ref.read(selectedDateProvider.notifier).fromIso(widget.initialDate);
    }
  }

  Future<void> _logout() async {
    await ref.read(authStateProvider.notifier).signOut();
    if (mounted) context.go('/login');
  }

  @override
  Widget build(BuildContext context) {
    final date = ref.watch(selectedDateProvider);
    final dateIso = ref.watch(selectedDateIsoProvider);
    final summaryAsync = ref.watch(dailySummaryProvider(dateIso));
    final goals = ref.watch(goalsProvider);
    final username = ref.watch(currentUsernameProvider).asData?.value ?? '';

    return Scaffold(
      key: TestKeys.todayScreen,
      appBar: AppBar(
        title: const Text('Today'),
        actions: [
          UserBadge(
            key: TestKeys.todayUserBadge,
            username: username,
            onLogout: _logout,
          ),
        ],
      ),
      body: summaryAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ErrorView(
          title: 'Cannot load this day',
          message: error is ApiException ? error.message : '$error',
          onRetry: () => ref.invalidate(dailySummaryProvider(dateIso)),
          onReauth: error is ApiException && error.isUnauthorized
              ? () => context.go('/login')
              : null,
        ),
        data: (summary) => _DayView(
          date: date,
          dateIso: dateIso,
          summary: summary,
          goals: goals,
        ),
      ),
    );
  }
}

class _DayView extends ConsumerWidget {
  const _DayView({
    required this.date,
    required this.dateIso,
    required this.summary,
    required this.goals,
  });

  final DateTime date;
  final String dateIso;
  final DailySummary summary;
  final Goals goals;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final groups = summary.mealsByType();

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(dailySummaryProvider(dateIso));
        await ref.read(dailySummaryProvider(dateIso).future);
      },
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: DateNavigator(
              scope: DateScope.day,
              value: date,
              prevKey: TestKeys.todayPrevDay,
              nextKey: TestKeys.todayNextDay,
              onChanged: (picked) =>
                  ref.read(selectedDateProvider.notifier).set(picked),
            ),
          ),
          const SizedBox(height: 4),
          Center(
            child: Text(
              DateFormat.yMMMMEEEEd().format(date),
              style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 16),
          AppCard(
            child: Row(
              children: [
                CalorieRing(
                  key: TestKeys.todayCalorieRing,
                  consumed: summary.totalCalories,
                  goal: goals.calorieGoal,
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MacroChips(
                        key: TestKeys.todayMacroChips,
                        protein: summary.totalProtein,
                        carbs: summary.totalCarbs,
                        fat: summary.totalFat,
                        proteinGoal: goals.proteinGoal,
                        carbsGoal: goals.carbsGoal,
                        fatGoal: goals.fatGoal,
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: StatTile(
                              icon: Icons.grain,
                              color: AppColors.fiber,
                              value: '${summary.totalFiber.round()}g',
                              label: 'Fiber',
                            ),
                          ),
                          Expanded(
                            child: StatTile(
                              icon: Icons.cake_outlined,
                              color: AppColors.sugar,
                              value: '${summary.totalSugar.round()}g',
                              label: 'Sugar',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text(
            key: TestKeys.todayMealCount,
            summary.mealCount == 1
                ? '1 meal logged'
                : '${summary.mealCount} meals logged',
            style: AppText.ui(
              size: 13,
              weight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          if (groups.isEmpty)
            EmptyState(
              key: TestKeys.todayEmpty,
              title: 'No meals logged yet',
              message: 'Use “Log meal” to search a food or enter it by hand.',
            )
          else
            for (final entry in groups.entries)
              MealGroupCard(type: entry.key, meals: entry.value),
          const SizedBox(height: 72),
        ],
      ),
    );
  }
}
