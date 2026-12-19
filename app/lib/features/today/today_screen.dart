import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/test_keys.dart';
import '../../core/utils/date_format.dart';
import '../../data/repositories/auth_repository.dart';
import '../../domain/models/daily_summary.dart';
import '../../domain/models/goals.dart';
import '../../domain/models/meal.dart';
import '../../features/onboarding/profile_provider.dart';
import '../settings/settings_provider.dart';
import '../../theme.dart';
import '../../widgets/calorie_ring.dart';
import '../../widgets/common.dart';
import '../../widgets/macro_bars.dart';
import '../../widgets/week_strip.dart';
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
          // Scan lives on the FAB's home too (the shell's "Log meal" FAB is
          // not a scan button); one tap, camera on Android / dialog on web.
          IconButton(
            key: TestKeys.todayScanAction,
            tooltip: 'Scan barcode',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: () => context.push('/scan'),
          ),
          UserBadge(
            key: TestKeys.todayUserBadge,
            username: username,
            onLogout: _logout,
          ),
        ],
      ),
      body: summaryAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(key: TestKeys.loading),
        ),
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
          // P7b: the week strip (tap a day, swipe a week, calendar icon for
          // long jumps) replaces the prev/next pill — the day no longer
          // lives alone, and every logged day shows its goal status.
          WeekStrip(
            selected: date,
            onChanged: (picked) =>
                ref.read(selectedDateProvider.notifier).set(picked),
          ),
          const SizedBox(height: 16),
          const _LegacyPersonalizeCard(),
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
                      MacroBars(
                        key: TestKeys.todayMacroBars,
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
          // P7c: the day is a CHECKLIST — all four primary slots always
          // render ('other' only once used), each carrying its inline
          // quick-log panel. The old "No meals logged yet" void is gone:
          // an empty day is four open tasks, not a dead screen.
          for (final type in _slotTypes(groups))
            SlotCard(
              key: ValueKey('slot-$type'),
              type: type,
              meals: groups[type] ?? const [],
              date: summary.date,
              fitsHint: _fitsHint(type, groups),
            ),
          const SizedBox(height: 72),
        ],
      ),
    );
  }

  static const _primarySlots = ['breakfast', 'lunch', 'snack', 'dinner'];

  List<String> _slotTypes(Map<String, List<Meal>> groups) => [
    ..._primarySlots,
    if (groups.containsKey('other')) 'other',
  ];

  /// R3: "≈ N kcal fits" — today's remaining kcal split over its still-open
  // slots, rounded to a calm 10. Never on past/future days, never on a slot
  /// that already has a meal, never past goal.
  String? _fitsHint(String type, Map<String, List<Meal>> groups) {
    if (!_primarySlots.contains(type)) return null;
    if ((groups[type] ?? const []).isNotEmpty) return null;
    if (summary.date != formatDate(DateTime.now())) return null;
    final remaining = goals.calorieGoal - summary.totalCalories;
    if (remaining <= 0) return null;
    final open = _primarySlots.where((t) => (groups[t] ?? const []).isEmpty);
    if (open.isEmpty) return null;
    final per = (remaining / open.length).round();
    final nice = (per / 10).round() * 10;
    return '≈ $nice kcal fits';
  }
}

/// Grandfathered accounts (completed before v1, version 0) see a dismissible
/// prompt to personalize their targets. Dismissal is stored per token so it
/// does not nag; opening it runs the prefilled edit flow.
class _LegacyPersonalizeCard extends ConsumerStatefulWidget {
  const _LegacyPersonalizeCard();

  @override
  ConsumerState<_LegacyPersonalizeCard> createState() =>
      _LegacyPersonalizeCardState();
}

class _LegacyPersonalizeCardState
    extends ConsumerState<_LegacyPersonalizeCard> {
  String? _identity;
  bool? _dismissed;

  String _key(String identity) =>
      '${AppConfig.kPersonalizeDismissed}.$identity';

  Future<void> _loadDismissed(String identity) async {
    bool dismissed;
    try {
      final prefs = await SharedPreferences.getInstance();
      dismissed = prefs.getBool(_key(identity)) ?? false;
    } catch (_) {
      dismissed = false;
    }
    if (!mounted || _identity != identity) return;
    setState(() => _dismissed = dismissed);
  }

  Future<void> _dismiss() async {
    final identity = _identity;
    if (identity == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key(identity), true);
    } catch (_) {
      // Local preference is a convenience; dismissing still hides it now.
    }
    if (mounted) setState(() => _dismissed = true);
  }

  @override
  Widget build(BuildContext context) {
    // Key the dismissal by the account's username rather than the session
    // token, so logging out and back in as the same user keeps it dismissed.
    final username = ref.watch(currentUsernameProvider).asData?.value ?? '';
    if (username.isEmpty) return const SizedBox.shrink();
    if (_identity != username) {
      _identity = username;
      _dismissed = null;
      _loadDismissed(username);
    }
    if (_dismissed != false) return const SizedBox.shrink();
    final bundle = ref.watch(profileBundleProvider);
    if (bundle?.isLegacy != true) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        key: TestKeys.todayPersonalizeCard,
        child: Row(
          children: [
            Icon(Icons.auto_awesome, color: scheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Personalize your targets',
                    style: AppText.ui(size: 14, weight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Answer a few questions to get a plan calculated for you.',
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () =>
                          context.push('/onboarding?edit=1&from=/today'),
                      child: const Text('Personalize'),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: TestKeys.todayPersonalizeDismiss,
              tooltip: 'Dismiss',
              onPressed: _dismiss,
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
