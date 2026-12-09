import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/features/today/today_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

const _oats = {
  'id': 11,
  'date': '2026-12-09',
  'time': '08:15',
  'meal_name': 'Oats',
  'quantity': 1.5,
  'unit': 'bowl',
  'calories': 300,
  'protein': 12.5,
  'carbs': 50,
  'fat': 6,
  'fiber': 4,
  'sugar': 9,
  'notes': 'with berries',
  'meal_type': 'breakfast',
};

DailySummary _day() => DailySummary.fromJson({
  'date': '2026-12-09',
  'meal_count': 1,
  'total_calories': 300,
  'meals': [_oats],
});

void main() {
  late MockMealRepository meals;

  setUpAll(registerFallbacks);

  setUp(() {
    meals = MockMealRepository();
    when(() => meals.getDailySummary(any())).thenAnswer((_) async => _day());
    when(() => meals.updateMeal(any())).thenAnswer(
      (_) async => Meal.fromJson({..._oats, 'meal_name': 'Oats v2'}),
    );
    when(() => meals.deleteMeal(any())).thenAnswer((_) async {});
  });

  Future<void> openSheet(WidgetTester tester) async {
    await pumpScreen(
      tester,
      const TodayScreen(),
      meals: meals,
      selectedDate: DateTime(2026, 12, 9),
    );
    await tapFinder(tester, find.text('Oats'));
    expect(find.byKey(TestKeys.editMealSheet), findsOneWidget);
  }

  testWidgets('prefills every field, macros included', (tester) async {
    await openSheet(tester);

    expect(fieldValue(tester, TestKeys.manualName), 'Oats');
    expect(fieldValue(tester, TestKeys.manualTime), '08:15');
    expect(fieldValue(tester, TestKeys.manualQuantity), '1.5');
    expect(fieldValue(tester, TestKeys.manualCalories), '300');
    expect(fieldValue(tester, TestKeys.manualProtein), '12.5');
    expect(fieldValue(tester, TestKeys.manualCarbs), '50');
    expect(fieldValue(tester, TestKeys.manualFat), '6');
    // The server-derived type comes back selected...
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(TestKeys.mealType('breakfast')))
          .selected,
      isTrue,
    );
    // ...and the notes survive too.
    expect(find.text('with berries'), findsOneWidget);
  });

  testWidgets('round-trips edited macros to PUT /api/v1/meals/{id}', (
    tester,
  ) async {
    await openSheet(tester);

    await enterTextAt(tester, TestKeys.manualName, 'Oats v2');
    await enterTextAt(tester, TestKeys.manualCalories, '350');
    await enterTextAt(tester, TestKeys.manualProtein, '20');
    await enterTextAt(tester, TestKeys.manualCarbs, '45.5');
    await enterTextAt(tester, TestKeys.manualFat, '8');
    await tapFinder(tester, find.byKey(TestKeys.editMealSave));

    final sent =
        verify(() => meals.updateMeal(captureAny())).captured.single as Meal;
    expect(sent.id, 11);
    expect(sent.mealName, 'Oats v2');
    expect(sent.calories, 350);
    expect(sent.protein, 20);
    expect(sent.carbs, 45.5);
    expect(sent.fat, 8);
    // Untouched fields are preserved, and the payload is snake_case.
    expect(sent.date, '2026-12-09');
    expect(sent.time, '08:15');
    expect(sent.quantity, 1.5);
    expect(sent.fiber, 4);
    expect(sent.notes, 'with berries');
    expect(sent.toUpdateJson()['meal_name'], 'Oats v2');
    expect(sent.toUpdateJson().containsKey('mealName'), isFalse);

    // The sheet closes and the day is refetched.
    expect(find.byKey(TestKeys.editMealSheet), findsNothing);
    verify(() => meals.getDailySummary('2026-12-09')).called(2);
  });

  testWidgets('changing the meal type moves the time into that band', (
    tester,
  ) async {
    await openSheet(tester);
    expect(fieldValue(tester, TestKeys.manualTime), '08:15');

    await tapFinder(tester, find.byKey(TestKeys.mealType('dinner')));

    expect(
      fieldValue(tester, TestKeys.manualTime),
      Meal.defaultTimeForType['dinner'],
    );
  });

  testWidgets('clearing a macro sends an explicit null', (tester) async {
    await openSheet(tester);

    await enterTextAt(tester, TestKeys.manualProtein, '');
    await enterTextAt(tester, TestKeys.manualFat, '');
    await tapFinder(tester, find.byKey(TestKeys.editMealSave));

    final sent =
        verify(() => meals.updateMeal(captureAny())).captured.single as Meal;
    expect(sent.protein, isNull);
    expect(sent.fat, isNull);
    final body = sent.toUpdateJson();
    expect(body.containsKey('protein'), isTrue);
    expect(body['protein'], isNull);
    expect(body['carbs'], 50);
  });

  testWidgets('rejects an invalid form without calling the API', (
    tester,
  ) async {
    await openSheet(tester);

    await enterTextAt(tester, TestKeys.manualName, '');
    await tapFinder(tester, find.byKey(TestKeys.editMealSave));

    expect(find.byKey(TestKeys.editMealError), findsOneWidget);
    expect(find.text('Enter a meal name'), findsOneWidget);
    verifyNever(() => meals.updateMeal(any()));

    await enterTextAt(tester, TestKeys.manualName, 'Oats');
    await enterTextAt(tester, TestKeys.manualCalories, 'abc');
    await tapFinder(tester, find.byKey(TestKeys.editMealSave));
    expect(find.text('Enter the calories'), findsOneWidget);
    verifyNever(() => meals.updateMeal(any()));
  });
}
