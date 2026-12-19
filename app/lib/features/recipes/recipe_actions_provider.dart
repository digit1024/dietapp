import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../data/repositories/recipes_repository.dart';
import '../../domain/models/meal.dart';
import '../../domain/models/recipe.dart';
import '../today/today_provider.dart';
import '../trends/trends_provider.dart';
import 'recipes_provider.dart';

/// The recipe being viewed/edited. `autoDispose.family` by id; a missing,
/// foreign or deleted id surfaces as a 404 [ApiException] from the repository.
final recipeDetailProvider = FutureProvider.autoDispose.family<Recipe, int>(
  (ref, id) => ref.watch(recipesRepositoryProvider).get(id),
);

/// Outcome of a recipe mutation: on failure, the server's message verbatim
/// (delete/log have no quota-shaped refusal to soften — the old
/// 'Recipe limit reached' friendly line died with create/update). Forms keep
/// their own local in-flight state, so there is no shared `busy` flag here.
class RecipeActionState {
  const RecipeActionState({this.error});

  final String? error;
}

/// Delete/log actions for My Meals. Creation and editing have been the
/// composer's job since P6b (its template modes call the repository directly),
/// so the former create/update helpers are deleted (P6c).
///
/// Every mutation invalidates the caches that show the result: the list (all
/// scopes) and the detail after a write, and the Today/Week diary providers
/// after a log — with `ref.invalidate`, never `ref.refresh`, so an on-screen
/// value does not flash back to a spinner.
class RecipeActions extends Notifier<RecipeActionState> {
  @override
  RecipeActionState build() => const RecipeActionState();

  Future<bool> delete(int id) async {
    try {
      await ref.read(recipesRepositoryProvider).delete(id);
      ref.invalidate(recipesListProvider);
      ref.invalidate(recipeDetailProvider(id));
      state = const RecipeActionState();
      return true;
    } on ApiException catch (e) {
      state = RecipeActionState(error: e.message);
      return false;
    }
  }

  /// Logs the recipe into the diary, then invalidates the day and week views so
  /// the new meal shows up immediately. Returns the created meal, or null on
  /// failure (with [state].error set).
  Future<Meal?> log(
    int id, {
    required String date,
    required String time,
    required double servings,
  }) async {
    try {
      final meal = await ref
          .read(recipesRepositoryProvider)
          .log(id, date: date, time: time, servings: servings);
      ref.invalidate(dailySummaryProvider(meal.date));
      ref.invalidate(weeklySummaryProvider);
      state = const RecipeActionState();
      return meal;
    } on ApiException catch (e) {
      state = RecipeActionState(error: e.message);
      return null;
    }
  }
}

final recipeActionsProvider =
    NotifierProvider<RecipeActions, RecipeActionState>(RecipeActions.new);
