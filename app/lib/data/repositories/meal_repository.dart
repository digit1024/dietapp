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

  /// One meal row WITH its composite payload (`items[]` + `totals` — the
  /// summary list rows and the POST/PATCH responses carry everything inline,
  /// so no per-meal GET is needed after a save).
  Future<Meal> getMeal(int id) async =>
      Meal.fromJson(await _client.getMap('/api/v1/meals/$id'));

  // --------------------------------------------------------------------------
  // v2 (P6a) surfaces. The wire contract lives in docs/STACK.md §4; the CLIENT
  // never sends macros for catalog lines — snapshots are the server's job
  // (snapshot-not-trusted). Bodies are built by the composer from
  // ComposerLineBody.
  // --------------------------------------------------------------------------

  /// `POST /api/v1/meals` v2 body → 201 composite meal.
  Future<Meal> createMealV2(Map<String, dynamic> body) async =>
      Meal.fromJson(await _client.postMap('/api/v1/meals', body: body));

  /// `PATCH /api/v1/meals/{id}` — header merge + FULL items[] replace
  /// (docs/STACK.md §4: PATCH is the v2 verb; PUT stays the v1 flat merge).
  Future<Meal> patchMeal(int id, Map<String, dynamic> body) async =>
      Meal.fromJson(await _client.patchMap('/api/v1/meals/$id', body: body));

  /// `POST /api/v1/meals/{id}/relog` — server-side copy, snapshots carried.
  Future<Meal> relogMeal(int id, {String? date}) async => Meal.fromJson(
    await _client.postMap('/api/v1/meals/$id/relog', body: {'date': ?date}),
  );

  /// Answers `204` with an empty body, or `404` when the meal is gone.
  Future<void> deleteMeal(int id) =>
      _client.deleteForEmpty('/api/v1/meals/$id');
}

final mealRepositoryProvider = Provider<MealRepository>(
  (ref) => MealRepository(ref.watch(apiClientProvider)),
);
