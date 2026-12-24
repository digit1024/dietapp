import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/food_history.dart';
import 'package:dietapp/domain/models/meal_item.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/features/recipes/template_composer_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/recipes_fakes.dart';

/// The date-less composer variant behind My Meals → New / Edit (P6b). The
/// item machinery is the sheet's; what is pinned here is the TEMPLATE wire:
/// no date surface, servings/description fields, catalog-only lines, and the
/// templates repository (NOT meals) as the sink.
Food _musli() => Food.fromJson({
  'id': 7,
  'description': 'Fruit musli',
  'calories': 360.0,
  'protein': 9.0,
  'carbs': 66.0,
  'fat': 6.0,
});

void main() {
  late MockFoodRepository foods;
  late MockMealRepository meals;
  late FakeRecipesRepository recipes;

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(<String, dynamic>{});
  });

  setUp(() {
    foods = MockFoodRepository();
    when(() => foods.fetchHistory())
        .thenAnswer((_) async => const FoodHistory());
    meals = MockMealRepository();
    recipes = FakeRecipesRepository();
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer(
          (_) async => FoodSearchPage(
            total: 1,
            items: [_musli()],
            // a FULL history payload: template mode must drop the re-log
            // sections (they need a date) while keeping Recent
            recentItems: const [
              RecentItem(
                label: 'Oats',
                unit: 'g',
                grams: 80,
                uses: 4,
                foodId: 10,
                per100: {'calories': 380},
              ),
            ],
            pastMeals: const [
              PastMeal(
                mealId: 3,
                name: 'Old lunch',
                uses: 2,
                itemCount: 2,
                totals: MealTotals(calories: 500),
              ),
            ],
            templates: const [
              HistoryTemplate(
                id: 8,
                name: 'Bowl',
                servings: 1,
                isGlobal: false,
                itemCount: 2,
                totals: MealTotals(calories: 700),
              ),
            ],
            hasHistory: true,
          ),
        );
  });

  Future<void> pumpCreate(WidgetTester tester) => pumpScreen(
    tester,
    const TemplateComposerScreen(),
    meals: meals,
    foods: foods,
    recipes: recipes,
  );

  Future<void> stageMusli(WidgetTester tester, {String grams = '100'}) async {
    await enterTextAt(tester, TestKeys.composerSearch, 'musli');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
    await enterTextAt(tester, TestKeys.composerExpansionGrams('food-7'), grams);
    await tapFinder(
      tester,
      find.byKey(TestKeys.composerExpansionAdd('food-7')),
    );
    await tester.pumpAndSettle();
  }

  group('create', () {
    testWidgets('date-less chrome: servings + description, no time chip', (
      tester,
    ) async {
      await pumpCreate(tester);
      expect(find.byKey(TestKeys.composerServings), findsOneWidget);
      expect(find.byKey(TestKeys.composerDescription), findsOneWidget);
      expect(find.byKey(TestKeys.composerTimeChip), findsNothing);
      // P9: template mode keeps the REQUIRED name visible (no disclosure),
      // and an embedded host carries no close X — the page's own back
      // chevron is its chrome.
      expect(find.byKey(TestKeys.composerName), findsOneWidget);
      expect(find.byKey(TestKeys.composerDetailsToggle), findsNothing);
      expect(find.byKey(TestKeys.composerClose), findsNothing);
      // P7a: exactly one title — the composer header, not an AppBar twin.
      expect(find.text('New My Meal'), findsOneWidget);
    });

    testWidgets('saves through the templates repository — never the diary', (
      tester,
    ) async {
      await pumpCreate(tester);
      await enterTextAt(tester, TestKeys.composerName, 'Big breakfast');
      await enterTextAt(tester, TestKeys.composerServings, '2');
      await stageMusli(tester, grams: '150');
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();

      verifyNever(() => meals.createMealV2(any()));
      final created = recipes.created!;
      expect(created.name, 'Big breakfast');
      expect(created.servings, 2);
      expect(created.ingredients.single.foodId, 7);
      expect(created.ingredients.single.grams, 150);
      expect(find.text('My Meal saved'), findsOneWidget);
    });

    testWidgets('an unnamed template refuses and explains', (tester) async {
      await pumpCreate(tester);
      await stageMusli(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      expect(recipes.created, isNull);
      expect(find.byKey(TestKeys.composerError), findsOneWidget);
    });

    testWidgets('free-text lines hint the drop and never reach the wire', (
      tester,
    ) async {
      await pumpCreate(tester);
      await enterTextAt(tester, TestKeys.composerName, 'Mixed bowl');
      await stageMusli(tester);
      await tapFinder(tester, find.byKey(TestKeys.composerManualAdd));
      await enterTextAt(tester, TestKeys.manualLineLabel, 'Home sauce');
      await enterTextAt(tester, TestKeys.manualLineCalories, '50');
      await tapFinder(tester, find.byKey(TestKeys.manualLineAdd));
      await tester.pumpAndSettle();
      // the hint sits under the item list the moment a manual line exists
      expect(find.byKey(TestKeys.templateHint), findsOneWidget);

      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();
      final created = recipes.created!;
      expect(created.ingredients, hasLength(1));
      expect(created.ingredients.single.foodId, 7);
    });
  });

  testWidgets('H4: template mode keeps Recent but drops the guaranteed-422 '
      'sections (no date to log into)', (tester) async {
    await pumpCreate(tester);
    await enterTextAt(tester, TestKeys.composerSearch, 'musli');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('RECENT'), findsOneWidget);
    expect(find.text('YOUR MEALS'), findsNothing);
    expect(find.text('MY MEALS'), findsNothing);
    expect(find.byKey(TestKeys.composerPastMealRow(0)), findsNothing);
    expect(find.byKey(TestKeys.composerTemplateRow(0)), findsNothing);
    expect(find.byKey(TestKeys.composerRecentRow(0)), findsOneWidget);
  });

  group('edit', () {
    testWidgets('seeds from the template and PUTs the replacement lines', (
      tester,
    ) async {
      recipes.privateRecipes = [
        sampleRecipe(
          id: 4,
          name: 'Bowl',
          servings: 2,
          ingredients: [
            const RecipeIngredient(
              foodId: 11,
              grams: 60,
              position: 1,
              foodDescription: 'Rye',
            ),
            const RecipeIngredient(
              foodId: 12,
              grams: 40,
              position: 2,
              foodDescription: 'Yogurt',
            ),
          ],
        ),
      ];
      await pumpScreen(
        tester,
        const TemplateComposerScreen(templateId: 4),
        meals: meals,
        foods: foods,
        recipes: recipes,
      );
      expect(find.text('Edit My Meal'), findsOneWidget);
      expect(find.text('2 items ·'), findsOneWidget);
      expect(fieldValue(tester, TestKeys.composerName), 'Bowl');

      await tapFinder(tester, find.byKey(TestKeys.composerLine('l1')));
      await enterTextAt(
        tester,
        TestKeys.composerExpansionGrams('line-l1'),
        '90',
      );
      await tapFinder(
        tester,
        find.byKey(TestKeys.composerExpansionAdd('line-l1')),
      );
      await tester.pumpAndSettle();
      await tapFinder(tester, find.byKey(TestKeys.composerSave));
      await tester.pumpAndSettle();

      expect(recipes.updatedId, 4);
      expect(recipes.updated!.ingredients.first.grams, 90);
      expect(recipes.updated!.ingredients.last.foodId, 12);
    });

    testWidgets('a foreign/deleted id shows the honest error view', (
      tester,
    ) async {
      recipes.getError = ApiException('gone');
      await pumpScreen(
        tester,
        const TemplateComposerScreen(templateId: 77),
        meals: meals,
        foods: foods,
        recipes: recipes,
      );
      expect(find.text('Cannot load this My Meal'), findsOneWidget);
    });

    testWidgets('a non-numeric id never renders a form', (tester) async {
      await pumpScreen(
        tester,
        const TemplateComposerScreen(invalidId: true),
        meals: meals,
        foods: foods,
        recipes: recipes,
      );
      expect(find.byKey(TestKeys.templateComposer), findsOneWidget);
      expect(find.byKey(TestKeys.composerSearch), findsNothing);
    });
  });
}
