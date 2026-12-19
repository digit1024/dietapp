import 'dart:async';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/recipes_repository.dart';
import 'package:dietapp/features/recipes/recipes_provider.dart';
import 'package:dietapp/features/recipes/recipes_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
    expect(find.text('No My Meals yet'), findsOneWidget);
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

  testWidgets('a failed refresh hides the pager beneath the error view', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [
        for (var i = 1; i <= 25; i++) sampleRecipe(id: i, name: 'Recipe $i'),
      ],
    );
    await pumpRecipes(tester, recipes);
    expect(find.byKey(TestKeys.recipesPageNext), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(RecipesScreen)),
    );
    recipes.listError = ApiException('Network down');
    container.invalidate(
      recipesListProvider((scope: 'private', query: '', page: 1)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cannot load recipes'), findsOneWidget);
    expect(find.byKey(TestKeys.recipesPageNext), findsNothing);
  });

  testWidgets('P6b: a card TAP expands Log/Edit in place; Edit then opens '
      'the composer editor route', (tester) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 5)],
    );
    await pumpRecipes(tester, recipes);

    await tapFinder(tester, find.byKey(TestKeys.recipeCard(5)));
    // expansion — not navigation
    expect(find.text('stub:/recipes/5'), findsNothing);
    expect(find.byKey(TestKeys.recipeLogButton(5)), findsOneWidget);
    expect(find.byKey(TestKeys.recipeEditButton(5)), findsOneWidget);
    expect(find.byKey(TestKeys.recipeDeleteButton(5)), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.recipeEditButton(5)));
    expect(find.text('stub:/recipes/5'), findsOneWidget);
  });

  testWidgets('Log opens the date/time dialog and logs through the repo', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 5, name: 'Oat bowl')],
    );
    await pumpRecipes(tester, recipes);

    await tapFinder(tester, find.byKey(TestKeys.recipeCard(5)));
    await tapFinder(tester, find.byKey(TestKeys.recipeLogButton(5)));
    expect(find.textContaining('Oat bowl'), findsWidgets); // dialog titles it
    await tapFinder(tester, find.byKey(TestKeys.recipeLogConfirm));
    await tester.pumpAndSettle();
    expect(recipes.logCalls, 1);
  });

  testWidgets('the New recipe action opens the editor route', (tester) async {
    await pumpRecipes(tester, FakeRecipesRepository());

    await tapFinder(tester, find.byKey(TestKeys.recipesAdd));
    expect(find.text('stub:/recipes/new'), findsOneWidget);
  });

  testWidgets('pages past the first 20 and reflects the total', (tester) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [
        for (var i = 1; i <= 25; i++) sampleRecipe(id: i, name: 'Recipe $i'),
      ],
    );
    await pumpRecipes(tester, recipes);

    // Page 1: the first twenty only, with the full total shown.
    expect(find.byKey(TestKeys.recipeCard(1)), findsOneWidget);
    expect(find.byKey(TestKeys.recipeCard(21)), findsNothing);
    expect(find.text('Page 1 · 25 total'), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.recipesPageNext));

    expect(recipes.lastPage, 2);
    expect(find.byKey(TestKeys.recipeCard(21)), findsOneWidget);
    expect(find.byKey(TestKeys.recipeCard(1)), findsNothing);
    expect(find.text('Page 2 · 25 total'), findsOneWidget);
  });

  testWidgets('a filtered search spanning more than one page is reachable', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [
        for (var i = 1; i <= 23; i++) sampleRecipe(id: i, name: 'Bowl $i'),
        for (var i = 24; i <= 26; i++) sampleRecipe(id: i, name: 'Other $i'),
      ],
    );
    await pumpRecipes(tester, recipes);

    await tester.enterText(find.byKey(TestKeys.recipesSearch), 'bowl');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    // 23 matches, but only the first 20 fit on page 1.
    expect(find.text('Page 1 · 23 total'), findsOneWidget);
    expect(find.byKey(TestKeys.recipeCard(21)), findsNothing);

    await tapFinder(tester, find.byKey(TestKeys.recipesPageNext));

    expect(recipes.lastQ, 'bowl');
    expect(recipes.lastPage, 2);
    expect(find.text('Page 2 · 23 total'), findsOneWidget);
    expect(find.byKey(TestKeys.recipeCard(21)), findsOneWidget);
  });

  testWidgets('switching the scope returns to page 1', (tester) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [
        for (var i = 1; i <= 25; i++) sampleRecipe(id: i, name: 'Recipe $i'),
      ],
      globalRecipes: [sampleRecipe(id: 99, isGlobal: true, name: 'Shared')],
    );
    await pumpRecipes(tester, recipes);

    await tapFinder(tester, find.byKey(TestKeys.recipesPageNext));
    expect(find.text('Page 2 · 25 total'), findsOneWidget);

    await tapFinder(tester, find.text('Shared'));

    expect(recipes.lastScope, 'global');
    expect(recipes.lastPage, 1);
    expect(find.text('Page 1 · 1 total'), findsOneWidget);
  });
}
