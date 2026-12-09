import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/daily_summary.dart';
import '../../domain/models/meal.dart';
import '../../domain/models/weekly_summary.dart';

class MealRepository {
  MealRepository(this._client);

  final ApiClient _client;

  Future<DailySummary> getDailySummary(String date) async =>
      DailySummary.fromJson(
        await _client.getMap('/api/v1/meals/summary/$date'),
      );

  Future<WeeklySummary> getWeeklySummary({
    required String endDate,
    int days = 7,
  }) async => WeeklySummary.fromJson(
    await _client.getMap(
      '/api/v1/meals/summary/weekly',
      queryParameters: {'end': endDate, 'days': days},
    ),
  );

  Future<Meal> createMeal(Meal meal) async => Meal.fromJson(
    await _client.postMap('/api/v1/meals', body: meal.toCreateJson()),
  );

  Future<Meal> updateMeal(Meal meal) async => Meal.fromJson(
    await _client.putMap('/api/v1/meals/${meal.id}', body: meal.toUpdateJson()),
  );

  /// Answers `204` with an empty body, or `404` when the meal is gone.
  Future<void> deleteMeal(int id) =>
      _client.deleteForEmpty('/api/v1/meals/$id');
}

final mealRepositoryProvider = Provider<MealRepository>(
  (ref) => MealRepository(ref.watch(apiClientProvider)),
);
