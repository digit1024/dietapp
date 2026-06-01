import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/daily_summary.dart';
import '../../domain/models/meal.dart';
import '../../domain/models/weekly_summary.dart';

class MealRepository {
  MealRepository(this._client);

  final ApiClient _client;

  Future<DailySummary> getDailySummary(String date) async {
    return _client.getData(
      '/api/v1/meals/summary/$date',
      parser: (json) => DailySummary.fromJson(json as Map<String, dynamic>),
    );
  }

  Future<WeeklySummary> getWeeklySummary({
    required String endDate,
    int days = 7,
  }) async {
    return _client.getData(
      '/api/v1/meals/summary/weekly',
      queryParameters: {'end': endDate, 'days': days},
      parser: (json) => WeeklySummary.fromJson(json as Map<String, dynamic>),
    );
  }

  Future<Meal> createMeal(Map<String, dynamic> body) async {
    return _client.postData(
      '/api/v1/meals',
      data: body,
      parser: (json) => Meal.fromJson(json as Map<String, dynamic>),
    );
  }

  Future<Meal> updateMeal(int id, Map<String, dynamic> body) async {
    return _client.putData(
      '/api/v1/meals/$id',
      data: body,
      parser: (json) => Meal.fromJson(json as Map<String, dynamic>),
    );
  }

  Future<void> deleteMeal(int id) => _client.delete('/api/v1/meals/$id');
}

final mealRepositoryProvider = Provider<MealRepository>((ref) {
  return MealRepository(ref.watch(apiClientProvider));
});
