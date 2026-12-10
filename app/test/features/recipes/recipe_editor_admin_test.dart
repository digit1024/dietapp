import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/features/recipes/recipe_editor_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
    await tester.enterText(find.byKey(TestKeys.recipeFoodSearch), 'ri');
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
