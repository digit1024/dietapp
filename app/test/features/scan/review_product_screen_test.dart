import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/features/scan/review_product_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

/// An enriched P2 barcode payload (the shape `/foods/barcode` answers).
Food _musli({
  String language = 'en',
  Map<String, Object?>? imageUrls,
  List<Object?>? portions,
}) => Food.fromJson({
  'id': 7,
  'description': 'Fruit musli',
  'calories': 360.0,
  'protein': 9.0,
  'carbs': 66.0,
  'fat': 6.0,
  'language': language,
  'source': 'off',
  'source_id': '5901234500001',
  'brands': 'Kofita',
  'quantity_g': 900.0,
  'quantity_raw': '900 g',
  'nutriscore_grade': 'c',
  'nova_group': 4,
  'allergens': ['en:gluten'],
  'portion_options':
      portions ??
      [
        {'key': '100g', 'grams': 100.0},
        {'key': 'serving', 'label': '1 bowl', 'grams': 40.0},
        {'key': 'package', 'label': '900 g', 'grams': 900.0},
        {'key': 'usda', 'grams': null}, // must NEVER become a chip
      ],
  'image_urls': imageUrls,
  'provenance': {
    'source': 'off',
    'source_updated_at': '2026-03-14T03:50:09',
    'import_batch': 'off-7ab18f2f-20261216',
  },
  'markets': ['PL'],
});

void main() {
  late MockMealRepository meals;

  setUpAll(registerFallbacks);

  setUp(() {
    meals = MockMealRepository();
    when(() => meals.createMeal(any()))
        .thenAnswer((_) async => Meal.fromJson({'id': 9}));
  });

  Future<void> pumpReview(
    WidgetTester tester,
    Food food, {
    String language = 'en',
  }) => pumpScreen(
    tester,
    ReviewProductScreen(food: food),
    meals: meals,
    preferences: UserPreferences(language: language),
    selectedDate: DateTime(2026, 12, 17),
  );

  testWidgets('shows name, brand, weight and the per-100 macro line', (
    tester,
  ) async {
    await pumpReview(tester, _musli());
    expect(find.byKey(TestKeys.reviewName), findsOneWidget);
    expect(find.text('Fruit musli'), findsOneWidget);
    expect(find.text('Kofita · 900 g'), findsOneWidget);
    expect(find.textContaining('/ 100 g'), findsOneWidget);
  });

  testWidgets('the amount card renders chips ONLY for grammed portions', (
    tester,
  ) async {
    await pumpReview(tester, _musli());
    expect(find.byKey(TestKeys.reviewPortionChip('100g')), findsOneWidget);
    expect(find.byKey(TestKeys.reviewPortionChip('serving')), findsOneWidget);
    expect(find.byKey(TestKeys.reviewPortionChip('package')), findsOneWidget);
    // grams null → no chip, no fabricated weight (server gated plausibility).
    expect(find.byKey(TestKeys.reviewPortionChip('usda')), findsNothing);
  });

  testWidgets('default selection is the serving; the grams field mirrors it', (
    tester,
  ) async {
    await pumpReview(tester, _musli());
    final serving = find.byKey(TestKeys.reviewPortionChip('serving'));
    final chip = tester.widget<ChoiceChip>(serving);
    expect(chip.selected, isTrue);
    expect(fieldValue(tester, TestKeys.reviewGramsField), '40');
  });

  testWidgets('tapping a chip sets the grams canonically', (tester) async {
    await pumpReview(tester, _musli());
    await tapFinder(tester, find.byKey(TestKeys.reviewPortionChip('package')));
    expect(fieldValue(tester, TestKeys.reviewGramsField), '900');
    expect(find.text('for 900 g'), findsOneWidget);
    // kcal preview follows the choice: 360 * 9 = 3240
    expect(find.text('3240 kcal'), findsOneWidget);
  });

  testWidgets('typed grams win; junk types change nothing', (tester) async {
    await pumpReview(tester, _musli());
    await enterTextAt(tester, TestKeys.reviewGramsField, '250');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(fieldValue(tester, TestKeys.reviewGramsField), '250');

    await enterTextAt(tester, TestKeys.reviewGramsField, 'abc');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    // Rejected back to the last valid canonical value, never zeroed.
    expect(fieldValue(tester, TestKeys.reviewGramsField), '250');
  });

  testWidgets('save logs unit g with grams quantity and scaled macros', (
    tester,
  ) async {
    await pumpReview(tester, _musli());
    // serving = 40 g → kcal 360 * 0.4 = 144, protein 3.6, carbs 26.4, fat 2.4
    await tapFinder(tester, find.byKey(TestKeys.reviewSave));
    await tester.pumpAndSettle();

    final meal =
        verify(() => meals.createMeal(captureAny())).captured.single as Meal;
    expect(meal.unit, 'g'); // flaw #4 fix: canonical gram unit, always
    expect(meal.quantity, 40);
    expect(
      meal.mealName,
      'Fruit musli',
    ); // display name (the server resolved it)
    expect(meal.date, '2026-12-17');
    expect(meal.calories, closeTo(144, 0.01));
    expect(meal.protein, closeTo(3.6, 0.01));
    expect(meal.carbs, closeTo(26.4, 0.01));
    expect(meal.fat, closeTo(2.4, 0.01));
    // The journey ends in the logged day, not a dangling screen.
    expect(find.text('stub:/today'), findsOneWidget);
  });

  testWidgets('a failed save shows the error, keeps the card, and re-arms '
      'the button (no silent loss, no navigation)', (tester) async {
    when(() => meals.createMeal(any())).thenThrow(
      ApiException('The server rejected the meal', code: 'validation_error'),
    );
    await pumpReview(tester, _musli());

    await tapFinder(tester, find.byKey(TestKeys.reviewSave));
    await tester.pumpAndSettle();

    // The reason reaches the user…
    expect(find.textContaining('The server rejected the meal'), findsOneWidget);
    // …the journey stays unfinished on the review card…
    expect(find.byKey(TestKeys.reviewScreen), findsOneWidget);
    expect(find.text('stub:/today'), findsNothing);
    // …and the button is pressable again (busy was cleared).
    final button = tester.widget<FilledButton>(find.byKey(TestKeys.reviewSave));
    expect(button.onPressed, isNotNull);

    // A corrected retry lands the meal.
    when(() => meals.createMeal(any()))
        .thenAnswer((_) async => Meal.fromJson({'id': 10}));
    await tapFinder(tester, find.byKey(TestKeys.reviewSave));
    await tester.pumpAndSettle();
    expect(find.text('stub:/today'), findsOneWidget);
  });

  testWidgets('Nutri-Score shows letter + word + shape, never colour alone', (
    tester,
  ) async {
    await pumpReview(tester, _musli());
    final badge = find.byKey(TestKeys.reviewNutri);
    expect(badge, findsOneWidget);
    expect(
      find.descendant(of: badge, matching: find.text('C')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: badge, matching: find.text('Average')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: badge,
        matching: find.byIcon(Icons.remove_circle_outline),
      ),
      findsOneWidget,
    );
  });

  testWidgets('NOVA is present as neutral info; allergen chip renders', (
    tester,
  ) async {
    await pumpReview(tester, _musli());
    expect(find.text('NOVA 4 · Ultra-processed food'), findsOneWidget);
    expect(find.text('gluten'), findsOneWidget);
  });

  testWidgets('language-fallback chip shows when the row differs from the '
      'user language', (tester) async {
    await pumpReview(tester, _musli(language: 'de'), language: 'en');
    expect(find.byKey(TestKeys.reviewLangFallback), findsOneWidget);
    expect(find.text('shown in Deutsch'), findsOneWidget);
  });

  testWidgets('no fallback chip when the row matches the user language', (
    tester,
  ) async {
    await pumpReview(tester, _musli(language: 'pl'), language: 'pl');
    expect(find.byKey(TestKeys.reviewLangFallback), findsNothing);
  });

  testWidgets('xx (unknown) is never offered as a locale', (tester) async {
    await pumpReview(tester, _musli(language: 'xx'), language: 'en');
    expect(find.byKey(TestKeys.reviewLangFallback), findsNothing);
  });

  testWidgets('attribution block carries ODbL, the vintage and the OFF link '
      '(legal requirement)', (tester) async {
    await pumpReview(tester, _musli());
    expect(find.byKey(TestKeys.reviewProvenance), findsOneWidget);
    expect(
      find.textContaining('Contains data from Open Food Facts (ODbL)'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Open Food Facts · updated 14 Mar 2026'),
      findsOneWidget,
    );
    expect(
      find.textContaining('data vintage off-7ab18f2f-20261216'),
      findsOneWidget,
    );
    expect(find.byKey(TestKeys.reviewOffLink), findsOneWidget);
  });

  testWidgets('null image_urls renders the graceful placeholder, no broken '
      'frame', (tester) async {
    await pumpReview(tester, _musli());
    expect(find.byKey(TestKeys.reviewImage), findsNothing);
    expect(find.byKey(TestKeys.reviewImagePlaceholder), findsOneWidget);
  });

  testWidgets('non-OFF rows never offer an OFF product link', (tester) async {
    final fdc = Food.fromJson({
      'id': 8,
      'description': 'Chicken, broiled',
      'source': 'fdc',
      'calories': 200,
    });
    await pumpReview(tester, fdc);
    expect(find.byKey(TestKeys.reviewOffLink), findsNothing);
    // Attribution still states the data source honestly (no fabricated date).
    expect(find.text('Food data'), findsOneWidget);
  });
}
