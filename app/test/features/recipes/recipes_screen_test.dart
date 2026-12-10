import 'dart:async';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/recipes_repository.dart';
import 'package:dietapp/features/recipes/recipes_screen.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/recipes_fakes.dart';

void main() {
  Future<void> pumpRecipes(
    WidgetTester tester,
    FakeRecipesRepository recipes,
  ) => pumpScreen(tester, const RecipesScreen(), recipes: recipes);

  testWidgets('lists My recipes with calories, servings and ingredient count', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 1, name: 'Oat bowl', servings: 2)],
    );
    await pumpRecipes(tester, recipes);

    expect(find.byKey(TestKeys.recipeCard(1)), findsOneWidget);
    expect(find.text('Oat bowl'), findsOneWidget);
    // 300 kcal of oats / 2 servings = 150 per serving.
    expect(find.text('150 kcal / serving'), findsOneWidget);
    expect(find.text('2 servings'), findsOneWidget);
    expect(find.text('1 ingredient'), findsOneWidget);
    // A private recipe shows no Shared badge.
    expect(find.byKey(TestKeys.recipeSharedBadge(1)), findsNothing);
    expect(recipes.lastScope, 'private');
  });

  testWidgets('Shared switches to the global scope and badges shared recipes', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 1)],
      globalRecipes: [sampleRecipe(id: 2, isGlobal: true, name: 'Shared stew')],
    );
    await pumpRecipes(tester, recipes);

    await tapFinder(tester, find.text('Shared'));

    expect(recipes.lastScope, 'global');
    expect(find.text('Shared stew'), findsOneWidget);
    expect(find.byKey(TestKeys.recipeSharedBadge(2)), findsOneWidget);
    // The private recipe is not in the global scope.
    expect(find.text('Oat bowl'), findsNothing);
  });

  testWidgets('debounces the search and forwards the trimmed query', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [
        sampleRecipe(id: 1, name: 'Oat bowl'),
        sampleRecipe(id: 2, name: 'Rice bowl'),
      ],
    );
    await pumpRecipes(tester, recipes);
    final before = recipes.listCalls;

    await tester.enterText(find.byKey(TestKeys.recipesSearch), 'oat');
    await tester.pump(const Duration(milliseconds: 200));
    // Not yet — the 300 ms debounce has not elapsed.
    expect(recipes.listCalls, before);

    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    expect(recipes.lastQ, 'oat');
    expect(recipes.listCalls, greaterThan(before));
    expect(find.text('Oat bowl'), findsOneWidget);
    expect(find.text('Rice bowl'), findsNothing);
  });

  testWidgets('shows an empty state when there are no recipes', (tester) async {
    await pumpRecipes(tester, FakeRecipesRepository());

    expect(find.byKey(TestKeys.recipesEmpty), findsOneWidget);
    expect(find.text('No recipes yet'), findsOneWidget);
  });

  testWidgets('shows the loading state while the list is in flight', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 1)],
    );
    final gate = Completer<RecipeListResult>();
    recipes.listGate = gate;

    await pumpScreen(
      tester,
      const RecipesScreen(),
      recipes: recipes,
      settle: false,
    );
    expect(find.byKey(TestKeys.loading), findsOneWidget);

    gate.complete((total: 1, items: [sampleRecipe(id: 1)]));
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.recipeCard(1)), findsOneWidget);
  });

  testWidgets('shows the error view and retries', (tester) async {
    final recipes = FakeRecipesRepository(privateRecipes: [sampleRecipe(id: 1)])
      ..listError = ApiException('Cannot reach the server (network or URL)');
    await pumpRecipes(tester, recipes);

    expect(find.text('Cannot load recipes'), findsOneWidget);
    expect(
      find.text('Cannot reach the server (network or URL)'),
      findsOneWidget,
    );

    recipes.listError = null;
    await tapFinder(tester, find.text('Retry'));
    expect(find.byKey(TestKeys.recipeCard(1)), findsOneWidget);
  });

  testWidgets('tapping a card opens that recipe', (tester) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 5)],
    );
    await pumpRecipes(tester, recipes);

    await tapFinder(tester, find.byKey(TestKeys.recipeCard(5)));
    expect(find.text('stub:/recipes/5'), findsOneWidget);
  });

  testWidgets('the New recipe action opens the editor route', (tester) async {
    await pumpRecipes(tester, FakeRecipesRepository());

    await tapFinder(tester, find.byKey(TestKeys.recipesAdd));
    expect(find.text('stub:/recipes/new'), findsOneWidget);
  });
}
