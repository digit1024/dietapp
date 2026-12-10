import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/data/repositories/recipes_repository.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/features/recipes/recipe_actions_provider.dart';
import 'package:dietapp/features/recipes/recipes_provider.dart';
import 'package:dietapp/features/today/today_provider.dart';
import 'package:dietapp/features/trends/trends_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/recipes_fakes.dart';

void main() {
  ProviderContainer buildContainer(
    FakeRecipesRepository recipes, {
    MealRepository? meals,
  }) {
    final container = ProviderContainer(
      overrides: [
        recipesRepositoryProvider.overrideWithValue(recipes),
        if (meals != null) mealRepositoryProvider.overrideWithValue(meals),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('the list provider maps scope/query onto the repository call', () async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 1)],
      globalRecipes: [sampleRecipe(id: 2, isGlobal: true, name: 'Oat bowl')],
    );
    final container = buildContainer(recipes);

    final mine = await container.read(
      recipesListProvider((scope: 'private', query: '', page: 1)).future,
    );
    expect(recipes.lastScope, 'private');
    expect(mine.items.map((r) => r.id), [1]);

    final shared = await container.read(
      recipesListProvider((scope: 'global', query: 'oat', page: 1)).future,
    );
    expect(recipes.lastScope, 'global');
    expect(recipes.lastQ, 'oat');
    expect(shared.items.single.isGlobal, isTrue);
  });

  test('pages are forwarded and a filter change resets to page 1', () async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [
        for (var i = 1; i <= 25; i++) sampleRecipe(id: i, name: 'Recipe $i'),
      ],
    );
    final container = buildContainer(recipes);
    final sub = container.listen(recipeFilterProvider, (_, _) {});
    addTearDown(sub.close);

    final pageTwo = await container.read(
      recipesListProvider((scope: 'private', query: '', page: 2)).future,
    );
    expect(recipes.lastPage, 2);
    expect(recipes.lastLimit, recipesPageSize);
    expect(pageTwo.items, hasLength(5));
    expect(pageTwo.total, 25);

    // Advancing then changing the scope returns to the first page.
    container.read(recipeFilterProvider.notifier).setPage(2);
    expect(container.read(recipeFilterProvider).page, 2);
    container.read(recipeFilterProvider.notifier).setScope('global');
    expect(container.read(recipeFilterProvider).page, 1);

    // Typing applies after the debounce and also resets the page.
    container.read(recipeFilterProvider.notifier).setPage(3);
    container.read(recipeFilterProvider.notifier).queryChanged('recipe');
    await Future<void>.delayed(
      RecipeFilterController.debounceDuration +
          const Duration(milliseconds: 20),
    );
    expect(container.read(recipeFilterProvider).page, 1);
    expect(container.read(recipeFilterProvider).query, 'recipe');
  });

  test(
    'the filter debounces typing but applies a scope switch immediately',
    () async {
      final container = buildContainer(FakeRecipesRepository());
      final sub = container.listen(recipeFilterProvider, (_, _) {});
      addTearDown(sub.close);

      expect(container.read(recipeFilterProvider), (
        scope: 'private',
        query: '',
        page: 1,
      ));

      container.read(recipeFilterProvider.notifier).queryChanged('oats');
      expect(container.read(recipeFilterProvider).query, isEmpty);
      await Future<void>.delayed(
        RecipeFilterController.debounceDuration +
            const Duration(milliseconds: 20),
      );
      expect(container.read(recipeFilterProvider).query, 'oats');

      container.read(recipeFilterProvider.notifier).setScope('global');
      expect(container.read(recipeFilterProvider), (
        scope: 'global',
        query: 'oats',
        page: 1,
      ));
    },
  );

  test('create invalidates the recipe list so it refetches', () async {
    final recipes = FakeRecipesRepository(privateRecipes: [sampleRecipe()]);
    final container = buildContainer(recipes);
    final query = (scope: 'private', query: '', page: 1);
    final sub = container.listen(
      recipesListProvider(query),
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);
    await pumpEventQueue();
    final before = recipes.listCalls;

    final saved = await container
        .read(recipeActionsProvider.notifier)
        .create(sampleRecipe(id: 0, name: 'New'));
    await pumpEventQueue();

    expect(saved, isNotNull);
    expect(recipes.created?.name, 'New');
    expect(recipes.listCalls, greaterThan(before));
  });

  test('log invalidates the daily and weekly diary providers', () async {
    final recipes = FakeRecipesRepository(privateRecipes: [sampleRecipe()]);
    final meals = CountingMealRepository();
    final container = buildContainer(recipes, meals: meals);

    final dailySub = container.listen(
      dailySummaryProvider('2026-12-10'),
      (_, _) {},
      fireImmediately: true,
    );
    final weekSub = container.listen(
      weeklySummaryProvider,
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(dailySub.close);
    addTearDown(weekSub.close);
    await pumpEventQueue();
    expect(meals.dailyCalls, 1);
    expect(meals.weeklyCalls, 1);

    recipes.logResult = const Meal(
      id: 7,
      date: '2026-12-10',
      time: '12:00',
      mealName: 'Oat bowl',
      quantity: 1,
      unit: 'serving',
      calories: 100,
    );
    final meal = await container
        .read(recipeActionsProvider.notifier)
        .log(1, date: '2026-12-10', time: '12:00', servings: 1);
    await pumpEventQueue();

    expect(meal, isNotNull);
    expect(meals.dailyCalls, greaterThan(1));
    expect(meals.weeklyCalls, greaterThan(1));
  });

  test('a quota refusal is surfaced as a friendly message', () async {
    final recipes = FakeRecipesRepository()
      ..createError = ApiException(
        'Private recipe limit reached',
        code: 'quota_exceeded',
        statusCode: 409,
        details: const {'limit': 3},
      );
    final container = buildContainer(recipes);

    final saved = await container
        .read(recipeActionsProvider.notifier)
        .create(sampleRecipe(id: 0));

    expect(saved, isNull);
    final error = container.read(recipeActionsProvider).error;
    expect(error, contains('Recipe limit reached'));
    expect(error, contains('3'));
  });

  test('a validation refusal surfaces the server message verbatim', () async {
    final recipes = FakeRecipesRepository()
      ..updateError = ApiException(
        'a recipe needs 1 to 100 ingredients',
        code: 'validation_error',
        statusCode: 422,
      );
    final container = buildContainer(recipes);

    await container
        .read(recipeActionsProvider.notifier)
        .update(1, sampleRecipe(id: 1));

    expect(
      container.read(recipeActionsProvider).error,
      'a recipe needs 1 to 100 ingredients',
    );
  });
}
