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

/// Outcome of a recipe mutation: whether it is in flight and, on failure, the
/// message to show. The server's refusal is surfaced verbatim (or, for a quota
/// hit, as a friendlier line) rather than being swallowed.
class RecipeActionState {
  const RecipeActionState({this.busy = false, this.error});

  final bool busy;
  final String? error;
}

/// Create/update/delete/log actions for recipes.
///
/// Every mutation invalidates the caches that show the result: the list (all
/// scopes) and the detail after a write, and the Today/Week diary providers
/// after a log — with `ref.invalidate`, never `ref.refresh`, so an on-screen
/// value does not flash back to a spinner.
class RecipeActions extends Notifier<RecipeActionState> {
  @override
  RecipeActionState build() => const RecipeActionState();

  String _messageFor(ApiException e) {
    if (e.code == 'quota_exceeded' || e.statusCode == 409) {
      final limit = e.details['limit'];
      return limit is num
          ? 'Recipe limit reached ($limit). Delete one to make room.'
          : 'Recipe limit reached — delete one to make room.';
    }
    // 422 validation and other refusals carry a human-readable server message.
    return e.message;
  }

  Future<Recipe?> create(Recipe recipe) async {
    state = const RecipeActionState(busy: true);
    try {
      final saved = await ref.read(recipesRepositoryProvider).create(recipe);
      ref.invalidate(recipesListProvider);
      ref.invalidate(recipeDetailProvider(saved.id));
      state = const RecipeActionState();
      return saved;
    } on ApiException catch (e) {
      state = RecipeActionState(error: _messageFor(e));
      return null;
    }
  }

  Future<Recipe?> update(int id, Recipe recipe) async {
    state = const RecipeActionState(busy: true);
    try {
      final saved = await ref
          .read(recipesRepositoryProvider)
          .update(id, recipe);
      ref.invalidate(recipesListProvider);
      ref.invalidate(recipeDetailProvider(id));
      state = const RecipeActionState();
      return saved;
    } on ApiException catch (e) {
      state = RecipeActionState(error: _messageFor(e));
      return null;
    }
  }

  Future<bool> delete(int id) async {
    state = const RecipeActionState(busy: true);
    try {
      await ref.read(recipesRepositoryProvider).delete(id);
      ref.invalidate(recipesListProvider);
      ref.invalidate(recipeDetailProvider(id));
      state = const RecipeActionState();
      return true;
    } on ApiException catch (e) {
      state = RecipeActionState(error: _messageFor(e));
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
    state = const RecipeActionState(busy: true);
    try {
      final meal = await ref
          .read(recipesRepositoryProvider)
          .log(id, date: date, time: time, servings: servings);
      ref.invalidate(dailySummaryProvider(meal.date));
      ref.invalidate(weeklySummaryProvider);
      state = const RecipeActionState();
      return meal;
    } on ApiException catch (e) {
      state = RecipeActionState(error: _messageFor(e));
      return null;
    }
  }
}

final recipeActionsProvider =
    NotifierProvider<RecipeActions, RecipeActionState>(RecipeActions.new);
