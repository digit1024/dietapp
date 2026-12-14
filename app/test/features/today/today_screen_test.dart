import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/features/today/today_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

/// Three meals spread over the day's bands: 1550 kcal in total.
DailySummary threeMeals() => DailySummary.fromJson({
  'date': '2026-12-09',
  'meal_count': 3,
  'total_calories': 1550,
  'total_protein': 100,
  'total_carbs': 150,
  'total_fat': 50,
  'total_fiber': 20,
  'total_sugar': 40,
  'meals': [
    {
      'id': 1,
      'date': '2026-12-09',
      'time': '08:00',
      'meal_name': 'Oats',
      'quantity': 1,
      'unit': 'bowl',
      'calories': 300,
      'protein': 12,
      'carbs': 50,
      'fat': 6,
      'meal_type': 'breakfast',
    },
    {
      'id': 2,
      'date': '2026-12-09',
      'time': '12:30',
      'meal_name': 'Chicken wrap',
      'quantity': 1,
      'unit': 'wrap',
      'calories': 550,
      'protein': 40,
      'carbs': 60,
      'fat': 18,
      'meal_type': 'lunch',
    },
    {
      'id': 3,
      'date': '2026-12-09',
      'time': '19:00',
      'meal_name': 'Steak',
      'quantity': 1,
      'unit': 'plate',
      'calories': 700,
      'protein': 48,
      'carbs': 40,
      'fat': 26,
      'meal_type': 'dinner',
    },
  ],
});

void main() {
  late MockMealRepository meals;
  final selected = DateTime(2026, 12, 9);

  setUp(() {
    meals = MockMealRepository();
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => threeMeals());
  });

  Future<void> pumpToday(WidgetTester tester, {Goals? goals}) => pumpScreen(
    tester,
    const TodayScreen(),
    meals: meals,
    goals: goals,
    selectedDate: selected,
  );

  testWidgets('shows the ring, the macro totals and the new fiber/sugar', (
    tester,
  ) async {
    await pumpToday(tester);

    expect(find.byKey(TestKeys.todayCalorieRing), findsOneWidget);
    expect(find.text('78%'), findsOneWidget); // 1550 of the default 2000
    expect(find.text('of 2000 kcal'), findsOneWidget);
    expect(find.byKey(TestKeys.todayMacroChips), findsOneWidget);
    expect(find.text('100 / 150g'), findsOneWidget); // protein vs goal
    expect(find.text('150 / 200g'), findsOneWidget); // carbs vs goal
    expect(find.text('50 / 65g'), findsOneWidget); // fat vs goal
    expect(find.text('20g'), findsOneWidget); // fiber
    expect(find.text('40g'), findsOneWidget); // sugar
    expect(find.text('3 meals logged'), findsOneWidget);
  });

  testWidgets('respects custom goals', (tester) async {
    await pumpToday(tester, goals: const Goals(calorieGoal: 3100));

    expect(find.text('50%'), findsOneWidget);
    expect(find.text('of 3100 kcal'), findsOneWidget);
  });

  testWidgets('groups meals by the server-provided type, in order', (
    tester,
  ) async {
    await pumpToday(tester);

    final headers = find.byType(ExpansionTile).evaluate().map((element) {
      final tile = element.widget as ExpansionTile;
      return (tile.title as Text).data;
    }).toList();
    expect(headers, [
      'Breakfast · 300 kcal',
      'Lunch · 550 kcal',
      'Dinner · 700 kcal',
    ]);

    expect(find.text('Oats'), findsOneWidget);
    expect(find.text('Chicken wrap'), findsOneWidget);
    expect(find.text('Steak'), findsOneWidget);
    expect(find.byKey(TestKeys.mealTile(2)), findsOneWidget);
    expect(find.textContaining('12:30'), findsOneWidget);
    expect(find.byKey(TestKeys.todayEmpty), findsNothing);
  });

  testWidgets('shows the empty state when nothing is logged', (tester) async {
    when(() => meals.getDailySummary(any())).thenAnswer(
      (_) async =>
          DailySummary.fromJson({'date': '2026-12-09', 'meal_count': 0}),
    );
    await pumpToday(tester);

    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);
    expect(find.text('No meals logged yet'), findsOneWidget);
    expect(find.text('0 meals logged'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
  });

  testWidgets('steps back a day and refetches that date', (tester) async {
    await pumpToday(tester);

    await tapFinder(tester, find.byKey(TestKeys.todayPrevDay));

    verify(() => meals.getDailySummary('2026-12-09')).called(1);
    verify(() => meals.getDailySummary('2026-12-08')).called(1);
  });

  testWidgets('shows the error view with a retry', (tester) async {
    when(() => meals.getDailySummary(any())).thenThrow(
      ApiException('Server timed out — is it running and reachable?'),
    );
    await pumpToday(tester);

    expect(find.text('Cannot load this day'), findsOneWidget);
    expect(
      find.text('Server timed out — is it running and reachable?'),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
    // Not an auth failure, so no "sign in again".
    expect(find.text('Sign in again'), findsNothing);

    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => threeMeals());
    await tapFinder(tester, find.text('Retry'));
    expect(find.text('3 meals logged'), findsOneWidget);
  });

  testWidgets('offers to sign in again when the token expired', (tester) async {
    when(() => meals.getDailySummary(any())).thenThrow(
      ApiException(
        'Invalid or expired token',
        code: 'unauthorized',
        statusCode: 401,
      ),
    );
    await pumpToday(tester);

    expect(find.text('Invalid or expired token'), findsOneWidget);
    expect(find.text('Sign in again'), findsOneWidget);

    await tapFinder(tester, find.text('Sign in again'));
    expectRoutedToLogin(tester);
  });

  testWidgets('shows the signed-in user in the header', (tester) async {
    await pumpToday(tester);

    expect(find.byKey(TestKeys.todayUserBadge), findsOneWidget);
    expect(find.text('admin'), findsOneWidget);
  });

  testWidgets('a legacy account sees a dismissible personalize prompt', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      const TodayScreen(),
      meals: meals,
      selectedDate: selected,
      profile: FakeProfileRepository(bundle: sampleLegacyBundle()),
    );

    expect(find.byKey(TestKeys.todayPersonalizeCard), findsOneWidget);
    expect(find.text('Personalize your targets'), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.todayPersonalizeDismiss));

    expect(find.byKey(TestKeys.todayPersonalizeCard), findsNothing);
  });

  testWidgets('a completed account sees no personalize prompt', (tester) async {
    await pumpScreen(
      tester,
      const TodayScreen(),
      meals: meals,
      selectedDate: selected,
      profile: FakeProfileRepository(),
    );

    expect(find.byKey(TestKeys.todayPersonalizeCard), findsNothing);
  });
}
