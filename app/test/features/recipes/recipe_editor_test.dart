import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/features/recipes/recipe_editor_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/recipes_fakes.dart';

Food _rice() => Food.fromJson({
  'id': 43,
  'description': 'White rice',
  'calories': 130,
  'protein': 2.7,
  'carbs': 28,
  'fat': 0.3,
});

void main() {
  late MockFoodRepository foods;
  late CountingMealRepository meals;

  setUpAll(registerFallbacks);

  setUp(() {
    foods = MockFoodRepository();
    meals = CountingMealRepository();
    when(() => foods.search(any()))
        .thenAnswer((_) async => (total: 1, items: [_rice()]));
  });

  /// Drives the "add ingredient" flow: open the food sheet, pick the only
  /// result, then enter the grams in the dialog.
  Future<void> addIngredient(
    WidgetTester tester, {
    String grams = '200',
  }) async {
    await tapFinder(tester, find.byKey(TestKeys.recipeAddIngredient));
    await tester.enterText(find.byKey(TestKeys.recipeFoodSearch), 'rice');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.recipeFoodResult(0)));
    await tester.enterText(find.byKey(TestKeys.recipeGrams), grams);
    await tapFinder(tester, find.byKey(TestKeys.recipeGramsSave));
  }

  Future<void> pumpEditor(
    WidgetTester tester,
    FakeRecipesRepository recipes, {
    int? id,
  }) => pumpScreen(
    tester,
    RecipeEditorScreen(recipeId: id),
    recipes: recipes,
    foods: foods,
    meals: meals,
  );

  testWidgets('the ingredient picker shares the P5 min-3 gate', (tester) async {
    // One controller, both surfaces: below three letters the picker sheet
    // must not fire and must show the inline hint (no fake "Nothing found").
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 1, name: 'Oat bowl', servings: 2)],
    );
    await pumpEditor(tester, recipes, id: 1);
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

  testWidgets(
    'edits a private recipe: adds and removes lines with live per-serving math',
    (tester) async {
      final recipes = FakeRecipesRepository(
        privateRecipes: [sampleRecipe(id: 1, name: 'Oat bowl', servings: 2)],
      );
      await pumpEditor(tester, recipes, id: 1);

      // Loaded from the detail provider: one oats line of 100 g.
      expect(fieldValue(tester, TestKeys.recipeName), 'Oat bowl');
      expect(find.byKey(TestKeys.recipeIngredient(0)), findsOneWidget);

      await addIngredient(tester, grams: '200');

      // The line's own live contribution (not just the totals): 200 g of rice
      // at 130 kcal / 2.7 P / 28 C / 0.3 F per 100 g.
      expect(
        find.textContaining('200 g · 260.00 kcal · P 5.40 · C 56.00 · F 0.60'),
        findsOneWidget,
      );

      // Live totals: oats (300 kcal) + 200 g rice (260 kcal) = 560; per
      // serving at 2 servings = 280.
      expect(find.byKey(TestKeys.recipeIngredient(1)), findsOneWidget);
      expect(
        find.text('560.00 kcal · P 15.40 g · C 106.00 g · F 5.60 g'),
        findsOneWidget,
      );
      expect(
        find.text('280.00 kcal · P 7.70 g · C 53.00 g · F 2.80 g'),
        findsOneWidget,
      );

      // Remove the oats line (index 0): only the 200 g rice remains.
      await tapFinder(tester, find.byKey(TestKeys.recipeIngredientRemove(0)));
      expect(find.byKey(TestKeys.recipeIngredient(1)), findsNothing);
      expect(find.byKey(TestKeys.recipeIngredient(0)), findsOneWidget);

      await tapFinder(tester, find.byKey(TestKeys.recipeSave));

      // update (not create) was called, with the remaining ingredient only.
      expect(recipes.updatedId, 1);
      expect(recipes.created, isNull);
      final saved = recipes.updated!;
      expect(saved.ingredients, hasLength(1));
      expect(saved.ingredients.single.foodId, 43);
      expect(saved.ingredients.single.grams, 200);
      expect(saved.toUpdateJson()['ingredients'], [
        {'food_id': 43, 'grams': 200.0},
      ]);
    },
  );

  testWidgets('creates a new recipe and posts the create payload', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository();
    await pumpEditor(tester, recipes);

    await enterTextAt(tester, TestKeys.recipeName, 'Rice bowl');
    await enterTextAt(tester, TestKeys.recipeServings, '2');
    await addIngredient(tester, grams: '100');

    await tapFinder(tester, find.byKey(TestKeys.recipeSave));

    expect(recipes.created, isNotNull);
    expect(recipes.updatedId, isNull);
    final draft = recipes.created!;
    expect(draft.name, 'Rice bowl');
    expect(draft.servings, 2);
    expect(draft.toCreateJson()['ingredients'], [
      {'food_id': 43, 'grams': 100.0},
    ]);
    // A new recipe with no description omits the field entirely.
    expect(draft.toCreateJson().containsKey('description'), isFalse);
  });

  testWidgets('delete asks for confirmation before removing the recipe', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 1)],
    );
    await pumpEditor(tester, recipes, id: 1);

    await tapFinder(tester, find.byKey(TestKeys.recipeDelete));
    expect(recipes.deleteCalls, 0);
    expect(find.byKey(TestKeys.deleteConfirm), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.deleteConfirm));
    expect(recipes.deleteCalls, 1);
  });

  testWidgets('a shared recipe is read-only but still loggable', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      globalRecipes: [sampleRecipe(id: 2, isGlobal: true, name: 'Shared stew')],
    );
    await pumpEditor(tester, recipes, id: 2);

    expect(find.byKey(TestKeys.recipeReadOnly), findsOneWidget);
    expect(find.byKey(TestKeys.recipeSave), findsNothing);
    expect(find.byKey(TestKeys.recipeDelete), findsNothing);
    expect(find.byKey(TestKeys.recipeAddIngredient), findsNothing);
    expect(find.byKey(TestKeys.recipeIngredientRemove(0)), findsNothing);
    expect(find.byKey(TestKeys.recipeLog), findsOneWidget);

    expect(
      tester.widget<TextField>(find.byKey(TestKeys.recipeName)).readOnly,
      isTrue,
    );
  });

  testWidgets('a quota 409 on create shows a friendly limit message', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository()
      ..createError = ApiException(
        'Private recipe limit reached',
        code: 'quota_exceeded',
        statusCode: 409,
        details: const {'limit': 3},
      );
    await pumpEditor(tester, recipes);

    await enterTextAt(tester, TestKeys.recipeName, 'Rice bowl');
    await addIngredient(tester, grams: '100');
    await tapFinder(tester, find.byKey(TestKeys.recipeSave));

    final error = tester.widget<Text>(find.byKey(TestKeys.recipeError));
    expect(error.data, contains('Recipe limit reached'));
    expect(error.data, contains('3'));
    expect(recipes.created, isNull);
  });

  testWidgets('a validation 422 on save surfaces the server message', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(privateRecipes: [sampleRecipe(id: 1)])
      ..updateError = ApiException(
        'a recipe needs 1 to 100 ingredients',
        code: 'validation_error',
        statusCode: 422,
      );
    await pumpEditor(tester, recipes, id: 1);

    await tapFinder(tester, find.byKey(TestKeys.recipeSave));

    final error = tester.widget<Text>(find.byKey(TestKeys.recipeError));
    expect(error.data, 'a recipe needs 1 to 100 ingredients');
    expect(recipes.updated, isNull);
  });

  testWidgets('logging opens a dialog defaulting to 1 serving and posts it', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 1, name: 'Oat bowl')],
    );
    await pumpEditor(tester, recipes, id: 1);

    await tapFinder(tester, find.byKey(TestKeys.recipeLog));

    // Defaults: one serving.
    expect(fieldValue(tester, TestKeys.recipeLogServings), '1');

    await enterTextAt(tester, TestKeys.recipeLogServings, '2');
    await tapFinder(tester, find.byKey(TestKeys.recipeLogConfirm));

    expect(recipes.logCalls, 1);
    expect(recipes.logServings, 2);
    expect(recipes.logDate, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    expect(recipes.logTime, matches(RegExp(r'^\d{2}:\d{2}$')));
    expect(find.text('Logged Oat bowl'), findsOneWidget);
  });

  testWidgets('loading a foreign/missing recipe surfaces the error', (
    tester,
  ) async {
    final recipes = FakeRecipesRepository(privateRecipes: [sampleRecipe(id: 1)])
      ..getError = ApiException(
        'Recipe not found',
        code: 'not_found',
        statusCode: 404,
      );

    await pumpEditor(tester, recipes, id: 99);

    expect(find.text('Cannot load this recipe'), findsOneWidget);
    expect(find.text('Recipe not found'), findsOneWidget);
  });

  testWidgets('a malformed recipe id shows a load error, not a new form', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      const RecipeEditorScreen(invalidId: true),
      recipes: FakeRecipesRepository(),
      foods: foods,
      meals: meals,
    );

    expect(find.text('This recipe link is invalid.'), findsOneWidget);
    expect(find.byKey(TestKeys.recipeName), findsNothing);
    expect(find.text('New recipe'), findsNothing);
  });

  testWidgets('opening another recipe clears a stale save error', (
    tester,
  ) async {
    final recipes =
        FakeRecipesRepository(
            privateRecipes: [
              sampleRecipe(id: 1, name: 'Recipe A'),
              sampleRecipe(id: 2, name: 'Recipe B'),
            ],
          )
          ..updateError = ApiException(
            'a recipe needs 1 to 100 ingredients',
            code: 'validation_error',
            statusCode: 422,
          );

    SharedPreferences.setMockInitialValues({});
    registerFallbacks();
    setSurface(tester, const Size(460, 1200));
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      wrapWithProviders(
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
        recipes: recipes,
        foods: foods,
        meals: meals,
      ),
    );
    await tester.pumpAndSettle();

    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const RecipeEditorScreen(recipeId: 1),
      ),
    );
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.recipeSave));
    expect(find.byKey(TestKeys.recipeError), findsOneWidget);

    // Close A and open B: B must start clean, not inherit A's failure.
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const RecipeEditorScreen(recipeId: 2),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.recipeError), findsNothing);
  });
}
