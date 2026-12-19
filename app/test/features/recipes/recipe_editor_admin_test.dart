import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/domain/models/recipe_macros.dart';
import 'package:dietapp/features/recipes/recipe_editor_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/admin_fakes.dart';
import '../../helpers/app_harness.dart';

Food _rice() => Food.fromJson({
  'id': 43,
  'description': 'White rice',
  'calories': 130,
  'protein': 2.7,
  'carbs': 28,
  'fat': 0.3,
});

void main() {
  late FakeAdminRepository admin;
  late MockFoodRepository foods;

  setUpAll(registerFallbacks);

  setUp(() {
    admin = FakeAdminRepository();
    foods = MockFoodRepository();
    when(() => foods.search(any()))
        .thenAnswer((_) async => (total: 1, items: [_rice()]));
  });

  Future<void> addIngredient(WidgetTester tester) async {
    await tapFinder(tester, find.byKey(TestKeys.recipeAddIngredient));
    await tester.enterText(find.byKey(TestKeys.recipeFoodSearch), 'rice');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.recipeFoodResult(0)));
    await enterTextAt(tester, TestKeys.recipeGrams, '150');
    await tapFinder(tester, find.byKey(TestKeys.recipeGramsSave));
  }

  Future<void> pumpAdminEditor(
    WidgetTester tester, {
    int? id,
    Recipe? recipe,
  }) => pumpScreen(
    tester,
    RecipeEditorScreen(
      initialRecipe: recipe ?? (id == null ? null : sampleGlobalRecipe(id: id)),
    ),
    admin: admin,
    foods: foods,
  );

  testWidgets('creates a shared recipe through the admin endpoints', (
    tester,
  ) async {
    await pumpAdminEditor(tester);

    expect(find.text('New shared meal'), findsOneWidget);
    await enterTextAt(tester, TestKeys.recipeName, 'Shared stew');
    await enterTextAt(tester, TestKeys.recipeServings, '2');
    await addIngredient(tester);
    await tapFinder(tester, find.byKey(TestKeys.recipeSave));

    expect(admin.createdRecipe, isNotNull);
    expect(admin.createdRecipe!.name, 'Shared stew');
    expect(admin.createdRecipe!.toCreateJson()['ingredients'], [
      {'food_id': 43, 'grams': 150.0},
    ]);
  });

  testWidgets('edits a global recipe (editable in admin mode)', (tester) async {
    await pumpAdminEditor(tester, id: 1);

    // (P6c) the user-mode read-only branch is gone; admin edits directly.
    expect(
      tester.widget<TextField>(find.byKey(TestKeys.recipeName)).readOnly,
      isFalse,
    );
    expect(find.text('Edit shared meal'), findsOneWidget);

    await enterTextAt(tester, TestKeys.recipeName, 'Renamed stew');
    await tapFinder(tester, find.byKey(TestKeys.recipeSave));

    expect(admin.updatedRecipeId, 1);
    expect(admin.updatedRecipe!.name, 'Renamed stew');
    // P6c: the Log affordance was a USER-mode remnant — deleted; logging
    // shared meals goes through the My Meals tab / composer.
  });

  testWidgets('the ingredient picker shares the P5 min-3 gate', (tester) async {
    // One controller, both surfaces: below three letters the picker sheet
    // must not fire and must show the inline hint (no fake "Nothing found").
    await pumpAdminEditor(tester, id: 1);
    await tapFinder(tester, find.byKey(TestKeys.recipeAddIngredient));
    await tester.enterText(find.byKey(TestKeys.recipeFoodSearch), 'ri');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    verifyNever(() => foods.search(any()));
    expect(find.byKey(TestKeys.searchMinLengthHint), findsOneWidget);

    await tester.enterText(find.byKey(TestKeys.recipeFoodSearch), 'rice');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    verify(() => foods.search('rice')).called(1);
    expect(find.byKey(TestKeys.searchMinLengthHint), findsNothing);
    expect(find.byKey(TestKeys.recipeFoodResult(0)), findsOneWidget);
  });

  testWidgets('live per-line and per-serving math on the shared form', (
    tester,
  ) async {
    // one 100 g oats line at 300 kcal / P10 / C50 / F5 per 100
    await pumpAdminEditor(
      tester,
      recipe: Recipe(
        id: 1,
        name: 'Stew base',
        servings: 2,
        isGlobal: true,
        ingredients: const [
          RecipeIngredient(
            foodId: 10,
            grams: 100,
            foodDescription: 'Oats',
            per100g: RecipeMacros(
              calories: 300,
              protein: 10,
              carbs: 50,
              fat: 5,
            ),
            macros: RecipeMacros(calories: 300, protein: 10, carbs: 50, fat: 5),
          ),
        ],
      ),
    );
    expect(find.byKey(TestKeys.recipeIngredient(0)), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.recipeAddIngredient));
    await tester.enterText(find.byKey(TestKeys.recipeFoodSearch), 'rice');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.recipeFoodResult(0)));
    await enterTextAt(tester, TestKeys.recipeGrams, '200');
    await tapFinder(tester, find.byKey(TestKeys.recipeGramsSave));

    expect(
      find.textContaining('200 g · 260.00 kcal · P 5.40 · C 56.00 · F 0.60'),
      findsOneWidget,
    );
    // totals 300 + 260 = 560; servings 2 → 280 per serving
    expect(
      find.text('560.00 kcal · P 15.40 g · C 106.00 g · F 5.60 g'),
      findsOneWidget,
    );
    expect(
      find.text('280.00 kcal · P 7.70 g · C 53.00 g · F 2.80 g'),
      findsOneWidget,
    );

    // remove the oats line → only the rice remains, PUT carries that
    await tapFinder(tester, find.byKey(TestKeys.recipeIngredientRemove(0)));
    await tapFinder(tester, find.byKey(TestKeys.recipeSave));
    expect(admin.updatedRecipeId, 1);
    final saved = admin.updatedRecipe!;
    expect(saved.ingredients, hasLength(1));
    expect(saved.ingredients.single.foodId, 43);
    expect(saved.ingredients.single.grams, 200);
  });

  testWidgets('a deep link with no extra loads and edits the shared recipe', (
    tester,
  ) async {
    admin.recipes = [sampleGlobalRecipe(id: 5, name: 'Stew five')];

    // Navigating from the list passes `extra`; a reload/bookmark does not. The
    // editor must resolve the id from the list instead of creating a new row.
    await pumpScreen(
      tester,
      const RecipeEditorScreen(recipeId: 5),
      admin: admin,
      foods: foods,
    );

    expect(fieldValue(tester, TestKeys.recipeName), 'Stew five');
    expect(find.text('New shared meal'), findsNothing);

    await enterTextAt(tester, TestKeys.recipeName, 'Renamed five');
    await tapFinder(tester, find.byKey(TestKeys.recipeSave));

    expect(admin.updatedRecipeId, 5);
    expect(admin.createdRecipe, isNull);
  });

  Future<void> pumpAppAtDeepLink(
    WidgetTester tester, {
    required int id,
    Recipe? extra,
  }) async {
    final meals = MockMealRepository();
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-09'}));
    await pumpApp(tester, meals: meals, admin: admin);
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/admin/recipes/$id', extra: extra);
    await tester.pumpAndSettle();
  }

  testWidgets('the real router resolves /admin/recipes/:id with no extra', (
    tester,
  ) async {
    admin.recipes = [sampleGlobalRecipe(id: 5, name: 'Stew five')];

    await pumpAppAtDeepLink(tester, id: 5);

    expect(fieldValue(tester, TestKeys.recipeName), 'Stew five');
    expect(find.text('Edit shared meal'), findsOneWidget);
    expect(find.text('New shared meal'), findsNothing);
  });

  testWidgets('the real router rejects a stale extra with a mismatched id', (
    tester,
  ) async {
    admin.recipes = [sampleGlobalRecipe(id: 5, name: 'Stew five')];

    await pumpAppAtDeepLink(
      tester,
      id: 5,
      extra: sampleGlobalRecipe(id: 9, name: 'Wrong recipe'),
    );

    // The path id wins; the stale extra is not rendered.
    expect(fieldValue(tester, TestKeys.recipeName), 'Stew five');
    expect(find.text('Wrong recipe'), findsNothing);
  });

  testWidgets('an unknown shared-recipe id shows an error, never create', (
    tester,
  ) async {
    admin.recipes = [sampleGlobalRecipe(id: 1)];

    await pumpScreen(
      tester,
      const RecipeEditorScreen(recipeId: 99),
      admin: admin,
      foods: foods,
    );

    expect(find.text('Cannot load this shared meal'), findsOneWidget);
    expect(
      find.textContaining('Open it from the shared library'),
      findsOneWidget,
    );
    expect(find.byKey(TestKeys.recipeName), findsNothing);
    expect(find.text('New shared meal'), findsNothing);
  });

  testWidgets('a malformed shared-recipe id is an error, not a create form', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      const RecipeEditorScreen(invalidId: true),
      admin: admin,
      foods: foods,
    );

    expect(find.text('This shared-meal link is invalid.'), findsOneWidget);
    expect(find.text('New shared meal'), findsNothing);
    expect(find.byKey(TestKeys.recipeSave), findsNothing);
  });

  testWidgets('deletes a global recipe after confirmation', (tester) async {
    await pumpAdminEditor(tester, id: 1);

    await tapFinder(tester, find.byKey(TestKeys.recipeDelete));
    expect(admin.deletedRecipeId, isNull);
    await tapFinder(tester, find.byKey(TestKeys.deleteConfirm));

    expect(admin.deletedRecipeId, 1);
  });

  testWidgets('a 403 from the admin endpoint is shown on the form', (
    tester,
  ) async {
    admin.actionError = ApiException(
      'Administrator access required',
      code: 'forbidden',
      statusCode: 403,
    );
    await pumpAdminEditor(tester, id: 1);

    await tapFinder(tester, find.byKey(TestKeys.recipeSave));

    final error = tester.widget<Text>(find.byKey(TestKeys.recipeError));
    expect(error.data, 'Administrator access required');
  });
}
