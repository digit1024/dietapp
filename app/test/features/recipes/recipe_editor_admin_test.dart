import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/recipe.dart';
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

  Future<void> pumpAdminEditor(WidgetTester tester, {int? id}) => pumpScreen(
    tester,
    RecipeEditorScreen(
      adminGlobal: true,
      initialRecipe: id == null ? null : sampleGlobalRecipe(id: id),
    ),
    admin: admin,
    foods: foods,
  );

  testWidgets('creates a shared recipe through the admin endpoints', (
    tester,
  ) async {
    await pumpAdminEditor(tester);

    expect(find.text('New shared recipe'), findsOneWidget);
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

    // A shared recipe is read-only for a normal user, but editable here.
    expect(find.byKey(TestKeys.recipeReadOnly), findsNothing);
    expect(
      tester.widget<TextField>(find.byKey(TestKeys.recipeName)).readOnly,
      isFalse,
    );
    expect(find.text('Edit shared recipe'), findsOneWidget);

    await enterTextAt(tester, TestKeys.recipeName, 'Renamed stew');
    await tapFinder(tester, find.byKey(TestKeys.recipeSave));

    expect(admin.updatedRecipeId, 1);
    expect(admin.updatedRecipe!.name, 'Renamed stew');
    // No private log action in admin mode.
    expect(find.byKey(TestKeys.recipeLog), findsNothing);
  });

  testWidgets('a deep link with no extra loads and edits the shared recipe', (
    tester,
  ) async {
    admin.recipes = [sampleGlobalRecipe(id: 5, name: 'Stew five')];

    // Navigating from the list passes `extra`; a reload/bookmark does not. The
    // editor must resolve the id from the list instead of creating a new row.
    await pumpScreen(
      tester,
      const RecipeEditorScreen(adminGlobal: true, recipeId: 5),
      admin: admin,
      foods: foods,
    );

    expect(fieldValue(tester, TestKeys.recipeName), 'Stew five');
    expect(find.text('New shared recipe'), findsNothing);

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
    expect(find.text('Edit shared recipe'), findsOneWidget);
    expect(find.text('New shared recipe'), findsNothing);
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
      const RecipeEditorScreen(adminGlobal: true, recipeId: 99),
      admin: admin,
      foods: foods,
    );

    expect(find.text('Cannot load this shared recipe'), findsOneWidget);
    expect(
      find.textContaining('Open it from the shared library'),
      findsOneWidget,
    );
    expect(find.byKey(TestKeys.recipeName), findsNothing);
    expect(find.text('New shared recipe'), findsNothing);
  });

  testWidgets('a malformed shared-recipe id is an error, not a create form', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      const RecipeEditorScreen(adminGlobal: true, invalidId: true),
      admin: admin,
      foods: foods,
    );

    expect(find.text('This recipe link is invalid.'), findsOneWidget);
    expect(find.text('New shared recipe'), findsNothing);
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
