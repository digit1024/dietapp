import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/date_format.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/weekly_summary.dart';

/// Riverpod 3: `StateProvider` was removed; use Notifier-based providers.
/// The last day of the week on screen (the range is the 7 days ending here).
class WeekEndDate extends Notifier<DateTime> {
  WeekEndDate([this._initial]);

  final DateTime? _initial;

  @override
  DateTime build() {
    final now = _initial ?? DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  void set(DateTime date) => state = DateTime(date.year, date.month, date.day);

  void shiftWeeks(int weeks) => set(state.add(Duration(days: 7 * weeks)));
}

final weekEndDateProvider = NotifierProvider<WeekEndDate, DateTime>(
  WeekEndDate.new,
);

final weeklySummaryProvider = FutureProvider.autoDispose<WeeklySummary>((ref) {
  final end = formatDate(ref.watch(weekEndDateProvider));
  return ref
      .watch(mealRepositoryProvider)
      .getWeeklySummary(endDate: end, days: 7);
});
