import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/features/log_meal/log_meal_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

void main() {
  late MockMealRepository meals;
  final logged = DateTime(2026, 12, 9);

  setUpAll(registerFallbacks);

  setUp(() {
    meals = MockMealRepository();
    when(
      () => meals.createMeal(any()),
    ).thenAnswer((_) async => Meal.fromJson({'id': 1, 'date': '2026-12-09'}));
  });

  Future<void> openManualForm(WidgetTester tester) async {
    await pumpScreen(
      tester,
      const LogMealScreen(),
      meals: meals,
      selectedDate: logged,
    );
    // The search flow is the default; manual entry sits behind the second tab.
    expect(find.byKey(TestKeys.logSearch), findsOneWidget);
    await tapFinder(tester, find.text('Log manually'));
    expect(find.byKey(TestKeys.manualForm), findsOneWidget);
  }

  testWidgets('defaults to now, one serving, no type chosen', (tester) async {
    await openManualForm(tester);

    expect(fieldValue(tester, TestKeys.manualQuantity), '1');
    expect(fieldValue(tester, TestKeys.manualName), '');
    expect(fieldValue(tester, TestKeys.manualCalories), '');
    expect(
      fieldValue(tester, TestKeys.manualTime),
      matches(RegExp(r'^\d{2}:\d{2}$')),
    );
    expect(find.text('Logging to 2026-12-09'), findsOneWidget);
  });

  testWidgets('validates before it submits anything', (tester) async {
    await openManualForm(tester);

    await tapFinder(tester, find.byKey(TestKeys.manualSubmit));
    expect(find.byKey(TestKeys.manualError), findsOneWidget);
    expect(find.text('Enter a meal name'), findsOneWidget);
    verifyNever(() => meals.createMeal(any()));

    await enterTextAt(tester, TestKeys.manualName, 'Homemade soup');
    await tapFinder(tester, find.byKey(TestKeys.manualSubmit));
    expect(find.text('Enter the calories'), findsOneWidget);
    verifyNever(() => meals.createMeal(any()));

    await enterTextAt(tester, TestKeys.manualCalories, '-5');
    await tapFinder(tester, find.byKey(TestKeys.manualSubmit));
    expect(find.text('Enter the calories'), findsOneWidget);

    await enterTextAt(tester, TestKeys.manualCalories, '400');
    await enterTextAt(tester, TestKeys.manualQuantity, '0');
    await tapFinder(tester, find.byKey(TestKeys.manualSubmit));
    expect(find.text('Quantity must be greater than 0'), findsOneWidget);
    verifyNever(() => meals.createMeal(any()));
  });

  testWidgets('rejects a malformed time', (tester) async {
    await openManualForm(tester);

    await enterTextAt(tester, TestKeys.manualName, 'Soup');
    await enterTextAt(tester, TestKeys.manualCalories, '400');
    await enterTextAt(tester, TestKeys.manualTime, '25:99');
    await tapFinder(tester, find.byKey(TestKeys.manualSubmit));

    expect(find.text('Time must be 24-hour HH:MM'), findsOneWidget);
    verifyNever(() => meals.createMeal(any()));
  });

  testWidgets('posts a snake_case payload on the selected date', (
    tester,
  ) async {
    await openManualForm(tester);

    await enterTextAt(tester, TestKeys.manualName, 'Grandma\'s soup');
    await enterTextAt(tester, TestKeys.manualCalories, '430');
    await enterTextAt(tester, TestKeys.manualProtein, '22.5');
    await enterTextAt(tester, TestKeys.manualCarbs, '48');
    await enterTextAt(tester, TestKeys.manualFat, '12');
    await enterTextAt(tester, TestKeys.manualQuantity, '2');
    await tapFinder(tester, find.byKey(TestKeys.mealType('dinner')));
    await tapFinder(tester, find.byKey(TestKeys.manualSubmit));

    final sent =
        verify(() => meals.createMeal(captureAny())).captured.single as Meal;
    final body = sent.toCreateJson();
    expect(body, {
      'date': '2026-12-09',
      'time': Meal.defaultTimeForType['dinner'],
      'meal_name': "Grandma's soup",
      'quantity': 2.0,
      'unit': 'serving',
      'calories': 430.0,
      'protein': 22.5,
      'carbs': 48.0,
      'fat': 12.0,
    });
    expect(body.containsKey('mealName'), isFalse);

    // Success is confirmed with a toast and the form is cleared for the next one.
    expect(find.text('Logged Grandma\'s soup'), findsOneWidget);
    expect(fieldValue(tester, TestKeys.manualName), '');
    expect(fieldValue(tester, TestKeys.manualCalories), '');
    expect(fieldValue(tester, TestKeys.manualQuantity), '1');
  });

  testWidgets('leaves unset macros out of the payload', (tester) async {
    await openManualForm(tester);

    await enterTextAt(tester, TestKeys.manualName, 'Black coffee');
    await enterTextAt(tester, TestKeys.manualCalories, '2');
    await tapFinder(tester, find.byKey(TestKeys.manualSubmit));

    final body =
        (verify(() => meals.createMeal(captureAny())).captured.single as Meal)
            .toCreateJson();
    expect(body.containsKey('protein'), isFalse);
    expect(body.containsKey('carbs'), isFalse);
    expect(body.containsKey('fat'), isFalse);
    expect(body.containsKey('notes'), isFalse);
  });

  testWidgets('reports a server failure without clearing the form', (
    tester,
  ) async {
    when(() => meals.createMeal(any())).thenThrow(
      ApiException(
        'time must be in HH:MM 24-hour format',
        code: 'validation_error',
        statusCode: 422,
      ),
    );
    await openManualForm(tester);

    await enterTextAt(tester, TestKeys.manualName, 'Soup');
    await enterTextAt(tester, TestKeys.manualCalories, '400');
    await tapFinder(tester, find.byKey(TestKeys.manualSubmit));

    expect(find.text('time must be in HH:MM 24-hour format'), findsOneWidget);
    expect(fieldValue(tester, TestKeys.manualName), 'Soup');
  });
}
