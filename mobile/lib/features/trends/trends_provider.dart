import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/meal_repository.dart';
import '../../domain/models/weekly_summary.dart';
import '../today/today_provider.dart';

final weekEndDateProvider = StateProvider<DateTime>((ref) {
  return DateTime.now();
});

final weeklySummaryProvider =
    FutureProvider.autoDispose<WeeklySummary>((ref) async {
  final repo = ref.watch(mealRepositoryProvider);
  final end = ref.watch(weekEndDateProvider);
  return repo.getWeeklySummary(endDate: formatDate(end), days: 7);
});
