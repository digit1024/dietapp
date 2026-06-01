import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/meal_repository.dart';
import '../../domain/models/daily_summary.dart';

final selectedDateProvider = StateProvider<DateTime>((ref) {
  return DateTime.now();
});

String formatDate(DateTime date) {
  final y = date.year.toString().padLeft(4, '0');
  final m = date.month.toString().padLeft(2, '0');
  final d = date.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

final dailySummaryProvider =
    FutureProvider.autoDispose.family<DailySummary, String>((ref, date) async {
  final repo = ref.watch(mealRepositoryProvider);
  return repo.getDailySummary(date);
});
