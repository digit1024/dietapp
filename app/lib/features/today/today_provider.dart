import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/date_format.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/daily_summary.dart';
import '../../domain/models/weekly_summary.dart';

/// Riverpod 3: `StateProvider` was removed; use Notifier-based providers.
/// The day being viewed, normalised to midnight so `DateTime` equality works.
class SelectedDate extends Notifier<DateTime> {
  SelectedDate([this._initial]);

  final DateTime? _initial;

  @override
  DateTime build() {
    final now = _initial ?? DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  void set(DateTime date) => state = DateTime(date.year, date.month, date.day);

  void shift(int days) => set(state.add(Duration(days: days)));

  /// Applies a `YYYY-MM-DD` from a deep link (`/today?date=`); ignores junk.
  void fromIso(String? value) {
    final parsed = parseDateOnly(value);
    if (parsed != null) set(parsed);
  }
}

final selectedDateProvider = NotifierProvider<SelectedDate, DateTime>(
  SelectedDate.new,
);

/// The selected day in the API's `YYYY-MM-DD` form.
final selectedDateIsoProvider = Provider<String>(
  (ref) => formatDate(ref.watch(selectedDateProvider)),
);

final dailySummaryProvider = FutureProvider.autoDispose
    .family<DailySummary, String>((ref, date) {
      return ref.watch(mealRepositoryProvider).getDailySummary(date);
    });

/// The 7-day window a date lives in, for the P7b week strip's goal dots.
/// Keyed by the window's END date (the wire's parameter), independent of the
/// Week tab's own provider so the two never fight over a shared cache key.
final weekStripProvider = FutureProvider.autoDispose
    .family<WeeklySummary, String>((ref, endIso) {
      return ref
          .watch(mealRepositoryProvider)
          .getWeeklySummary(endDate: endIso, days: 7);
    });
