import 'dart:async';

import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/data/repositories/recipes_repository.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/domain/models/recipe_macros.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';

/// A recipe fixture builder. Defaults to a one-ingredient private recipe whose
/// per-serving calories are easy to assert.
Recipe sampleRecipe({
  int id = 1,
  String name = 'Oat bowl',
  String? description = 'Breakfast',
  double servings = 2,
  bool isGlobal = false,
  List<RecipeIngredient>? ingredients,
}) {
  final lines =
      ingredients ??
      [
        const RecipeIngredient(
          foodId: 10,
          foodDescription: 'Oats',
          grams: 100,
          per100g: RecipeMacros(calories: 300, protein: 10, carbs: 50, fat: 5),
          macros: RecipeMacros(calories: 300, protein: 10, carbs: 50, fat: 5),
        ),
      ];
  final totals = lines.fold(
    RecipeMacros.zero,
    (sum, line) => sum + line.macros,
  );
  return Recipe(
    id: id,
    name: name,
    description: description,
    servings: servings,
    isGlobal: isGlobal,
    ingredients: lines,
    totals: totals,
    perServing: totals.scaled(1 / servings),
    createdAt: '2026-12-01T09:00:00',
    updatedAt: '2026-12-01T09:00:00',
  );
}

/// An in-memory recipes repository. It records the list filter, the mutation
/// payloads and the log arguments so tests can assert what the UI sent, and
/// it throws the injected error from the chosen method on demand.
class FakeRecipesRepository implements RecipesRepository {
  FakeRecipesRepository({
    List<Recipe>? privateRecipes,
    List<Recipe>? globalRecipes,
  }) : privateRecipes = privateRecipes ?? const [],
       globalRecipes = globalRecipes ?? const [];

  List<Recipe> privateRecipes;
  List<Recipe> globalRecipes;

  int listCalls = 0;
  String? lastScope;
  String? lastQ;
  int lastPage = 0;
  int lastLimit = 0;
  Object? listError;

  /// When set, [list] waits for this future instead of answering immediately,
  /// so a test can observe the loading state.
  Completer<RecipeListResult>? listGate;

  Object? getError;
  Object? createError;
  Object? updateError;
  Object? deleteError;
  Object? logError;

  Recipe? created;
  int? updatedId;
  Recipe? updated;
  int deleteCalls = 0;

  int logCalls = 0;
  String? logDate;
  String? logTime;
  double? logServings;
  Meal? logResult;

  @override
  Future<RecipeListResult> list({
    String scope = 'all',
    String? q,
    int page = 1,
    int limit = 20,
  }) async {
    listCalls++;
    lastScope = scope;
    lastQ = q;
    lastPage = page;
    lastLimit = limit;
    if (listGate != null) return listGate!.future;
    if (listError != null) throw listError!;
    final source = switch (scope) {
      'global' => globalRecipes,
      'private' => privateRecipes,
      _ => [...privateRecipes, ...globalRecipes],
    };
    final query = q?.trim().toLowerCase() ?? '';
    final filtered = query.isEmpty
        ? source
        : source.where((r) => r.name.toLowerCase().contains(query)).toList();
    // Mirror the server's offset pagination so a test can prove page 2 is
    // reachable rather than always receiving the whole list.
    final start = (page - 1) * limit;
    final end = start + limit > filtered.length
        ? filtered.length
        : start + limit;
    final items = start >= filtered.length
        ? <Recipe>[]
        : filtered.sublist(start, end);
    return (total: filtered.length, items: items);
  }

  @override
  Future<Recipe> get(int id) async {
    if (getError != null) throw getError!;
    final all = [...privateRecipes, ...globalRecipes];
    return all.firstWhere((r) => r.id == id);
  }

  @override
  Future<Recipe> create(Recipe recipe) async {
    if (createError != null) throw createError!;
    created = recipe;
    return sampleRecipe(
      id: 99,
      name: recipe.name,
      description: recipe.description,
      servings: recipe.servings,
      ingredients: recipe.ingredients,
    );
  }

  @override
  Future<Recipe> update(int id, Recipe recipe) async {
    if (updateError != null) throw updateError!;
    updatedId = id;
    updated = recipe;
    return sampleRecipe(
      id: id,
      name: recipe.name,
      description: recipe.description,
      servings: recipe.servings,
      ingredients: recipe.ingredients,
    );
  }

  @override
  Future<void> delete(int id) async {
    if (deleteError != null) throw deleteError!;
    deleteCalls++;
  }

  @override
  Future<Meal> log(
    int id, {
    required String date,
    required String time,
    required double servings,
  }) async {
    if (logError != null) throw logError!;
    logCalls++;
    logDate = date;
    logTime = time;
    logServings = servings;
    return logResult ??
        Meal(
          id: 7,
          date: date,
          time: time,
          mealName: 'Logged recipe',
          quantity: servings,
          unit: 'serving',
          calories: 100,
        );
  }
}

/// A meal repository that counts the daily/weekly reads, so a log action's
/// diary invalidation can be observed as a refetch.
class CountingMealRepository implements MealRepository {
  int dailyCalls = 0;
  int weeklyCalls = 0;

  @override
  Future<DailySummary> getDailySummary(String date) async {
    dailyCalls++;
    return DailySummary.fromJson({'date': date});
  }

  @override
  Future<WeeklySummary> getWeeklySummary({
    required String endDate,
    int days = 7,
  }) async {
    weeklyCalls++;
    return WeeklySummary.fromJson({'end_date': endDate, 'days': days});
  }

  int createV2Calls = 0;
  Map<String, dynamic>? lastCreateBody;
  int patchCalls = 0;
  int? patchedId;
  Map<String, dynamic>? lastPatchBody;
  int relogCalls = 0;
  int? reloggedId;
  String? relogDate;
  Meal? createResult;

  @override
  Future<Meal> getMeal(int id) async =>
      createResult ?? _fallback(id, 'Stored meal');

  @override
  Future<Meal> createMealV2(Map<String, dynamic> body) async {
    createV2Calls++;
    lastCreateBody = body;
    return createResult ?? _mealFromBody(7, body);
  }

  @override
  Future<Meal> patchMeal(int id, Map<String, dynamic> body) async {
    patchCalls++;
    patchedId = id;
    lastPatchBody = body;
    return _mealFromBody(id, body);
  }

  @override
  Future<Meal> relogMeal(int id, {String? date}) async {
    relogCalls++;
    reloggedId = id;
    relogDate = date;
    return _fallback(id, 'Re-logged meal');
  }

  @override
  Future<void> deleteMeal(int id) async {}

  Meal _fallback(int id, String name) => Meal(
    id: id,
    date: '2026-12-19',
    time: '12:00',
    mealName: name,
    quantity: 1,
    unit: 'serving',
    calories: 100,
  );

  Meal _mealFromBody(int id, Map<String, dynamic> body) => Meal(
    id: id,
    date: (body['date'] as String?) ?? '2026-12-19',
    time: (body['time'] as String?) ?? '12:00',
    mealName: (body['name'] as String?) ?? 'Composer meal',
    quantity: 1,
    unit: 'serving',
    calories: 42,
  );
}
