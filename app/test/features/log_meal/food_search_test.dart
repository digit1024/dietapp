import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/features/log_meal/log_meal_screen.dart';
import 'package:dietapp/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

Food _chicken() => Food.fromJson({
  'id': 5,
  'description': 'Chicken, broiled',
  'food_category': 'Poultry Products',
  'calories': 200,
  'protein': 30,
  'carbs': 0,
  'fat': 8,
  'food_portions': [
    {
      'amount': 1,
      'gramWeight': 100,
      'measureUnit': {'abbreviation': 'serving'},
    },
    {'amount': 0.5, 'gramWeight': 50, 'modifier': 'half'},
  ],
});

void main() {
  late MockMealRepository meals;
  late MockFoodRepository foods;
  final logged = DateTime(2026, 12, 9);

  setUpAll(registerFallbacks);

  setUp(() {
    meals = MockMealRepository();
    foods = MockFoodRepository();
    when(() => foods.search(any()))
        .thenAnswer((_) async => (total: 1, items: [_chicken()]));
    when(() => foods.getById(any())).thenAnswer((_) async => _chicken());
    when(
      () => meals.createMeal(any()),
    ).thenAnswer((_) async => Meal.fromJson({'id': 9, 'date': '2026-12-09'}));
  });

  Future<void> pumpLog(WidgetTester tester) => pumpScreen(
    tester,
    const LogMealScreen(),
    meals: meals,
    foods: foods,
    selectedDate: logged,
  );

  testWidgets('waits for the 400ms debounce and needs three letters '
      '(P5 min-3 gate, no server round trip below)', (tester) async {
    await pumpLog(tester);

    await tester.enterText(find.byKey(TestKeys.logSearch), 'c');
    await tester.pump(const Duration(seconds: 1));
    verifyNever(() => foods.search(any()));
    // …and the inline hint explains instead (English copy, no l10n yet).
    expect(find.byKey(TestKeys.searchMinLengthHint), findsOneWidget);
    expect(find.text(SearchMinLengthNotice.text), findsOneWidget);

    await tester.enterText(find.byKey(TestKeys.logSearch), 'ch');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 399));
    verifyNever(() => foods.search(any()));

    // The gate is 3: even after the full debounce window, two letters fire
    // NOTHING (the server would answer ([], 0) — wasted round trip + a
    // misleading "Nothing found").
    await tester.pump(const Duration(milliseconds: 2));
    await tester.pumpAndSettle();
    verifyNever(() => foods.search(any()));

    await tester.enterText(find.byKey(TestKeys.logSearch), 'chi');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    verify(() => foods.search('chi')).called(1);
    expect(find.byKey(TestKeys.searchMinLengthHint), findsNothing);
  });

  testWidgets('restarts the debounce on every keystroke', (tester) async {
    await pumpLog(tester);

    await tester.enterText(find.byKey(TestKeys.logSearch), 'chi');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.byKey(TestKeys.logSearch), 'chic');
    await tester.pump(const Duration(milliseconds: 200));
    verifyNever(() => foods.search(any()));

    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    verify(() => foods.search('chic')).called(1);
    verifyNever(() => foods.search('chi'));
  });

  testWidgets('lists the matches with their relevance order and total', (
    tester,
  ) async {
    await pumpLog(tester);

    await tester.enterText(find.byKey(TestKeys.logSearch), 'chicken');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.foodResult(0)), findsOneWidget);
    expect(find.text('Chicken, broiled'), findsOneWidget);
    expect(find.text('200 kcal / 100g'), findsOneWidget);
    // SectionTitle uppercases its label.
    expect(find.text('1 MATCH'), findsOneWidget);
  });

  testWidgets('logs the selected portion scaled by the quantity', (
    tester,
  ) async {
    await pumpLog(tester);

    await tester.enterText(find.byKey(TestKeys.logSearch), 'chicken');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.foodResult(0)));

    // The first portion is the default, at quantity 1 → 100g → the per-100g values.
    expect(find.byKey(TestKeys.logPortion), findsOneWidget);
    expect(find.text('1 serving (100g)'), findsOneWidget);
    expect(find.text('200 kcal'), findsOneWidget);
    expect(find.byKey(TestKeys.logPreview), findsOneWidget);

    // Move the quantity slider and read back where it landed: one serving is
    // exactly 100 g, so the macros scale by the quantity directly.
    final slider = find.byKey(TestKeys.logQuantity);
    await tester.drag(slider, const Offset(-100, 0));
    await tester.pumpAndSettle();
    final quantity = tester.widget<Slider>(slider).value;
    expect(quantity, isNot(1.0));
    expect(find.text('${(200 * quantity).round()} kcal'), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.logSaveMeal));

    final sent =
        verify(() => meals.createMeal(captureAny())).captured.single as Meal;
    expect(sent.mealName, 'Chicken, broiled');
    expect(sent.date, '2026-12-09');
    expect(sent.time, matches(RegExp(r'^\d{2}:\d{2}$')));
    expect(sent.unit, 'serving');
    expect(sent.quantity, quantity);
    expect(sent.calories, closeTo(200 * quantity, 1));
    expect(sent.protein, closeTo(30 * quantity, 0.5));
    expect(sent.fat, closeTo(8 * quantity, 0.5));
    expect(sent.carbs, 0);
    expect(sent.toCreateJson()['meal_name'], 'Chicken, broiled');
  });
}
