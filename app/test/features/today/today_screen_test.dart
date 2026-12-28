import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/core/utils/date_format.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/food_history.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:dietapp/features/today/today_screen.dart';
import 'package:dietapp/theme.dart';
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
  late MockFoodRepository foods;
  final selected = DateTime(2026, 12, 9);

  setUp(() {
    meals = MockMealRepository();
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => threeMeals());
    foods = MockFoodRepository();
    when(() => foods.fetchHistory())
        .thenAnswer((_) async => FoodHistory.fromJson({}));
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer((_) async => FoodSearchPage.fromJson({}));
  });

  Future<void> pumpToday(WidgetTester tester, {Goals? goals}) => pumpScreen(
    tester,
    const TodayScreen(),
    meals: meals,
    foods: foods,
    goals: goals,
    selectedDate: selected,
  );

  testWidgets('shows the ring, the macro totals and the new fiber/sugar', (
    tester,
  ) async {
    await pumpToday(tester);

    expect(find.byKey(TestKeys.todayCalorieRing), findsOneWidget);
    // P7b: the headline is what is LEFT (2000 − 1550), macros as deficits.
    expect(find.text('450'), findsOneWidget);
    expect(find.text('kcal left'), findsOneWidget);
    expect(find.text('of 2000 goal'), findsOneWidget);
    expect(find.byKey(TestKeys.todayMacroBars), findsOneWidget);
    expect(find.text('50g left'), findsNWidgets(2)); // P 150−100, C 200−150
    expect(find.text('15g left'), findsOneWidget); // F 65−50
    // P7c-revision: fiber/sugar tiles are OFF the hero card (owner ask)
    expect(find.text('Fiber'), findsNothing);
    expect(find.text('Sugar'), findsNothing);
    expect(find.text('3 meals logged'), findsOneWidget);
  });

  testWidgets('respects custom goals', (tester) async {
    await pumpToday(tester, goals: const Goals(calorieGoal: 3100));

    expect(find.text('1550'), findsOneWidget);
    expect(find.text('of 3100 goal'), findsOneWidget);
  });

  testWidgets('P7 UI pass: at phone width the macro tracks render as real '
      'bars, not ticks (the hero-card starvation bug)', (tester) async {
    await pumpScreen(
      tester,
      const TodayScreen(),
      meals: meals,
      foods: foods,
      selectedDate: selected,
      surface: const Size(360, 690),
    );

    // Each row's ClipRRect IS the track: at 360dp it must carry real width.
    // The old ring-beside-bars ROW starved the Expanded track to ~0px (the
    // owner's screenshot). Stacked, it cannot starve — and a RenderFlex
    // overflow at this width would fail the pump itself.
    final tracks = find.descendant(
      of: find.byKey(TestKeys.todayMacroBars),
      matching: find.byType(ClipRRect),
    );
    expect(tracks, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      final size = tester.getSize(tracks.at(i));
      expect(size.height, 6, reason: 'track $i must stretch to the bar height');
      expect(
        size.width,
        greaterThan(100),
        reason: 'track $i must be a bar, not a tick',
      );
    }
  });

  testWidgets('P7c: the day is a checklist — every slot renders, logged '
      'ones carry their total, in band order', (tester) async {
    await pumpToday(tester);

    expect(find.text('Breakfast · 300 kcal'), findsOneWidget);
    expect(find.text('Lunch · 550 kcal'), findsOneWidget);
    expect(find.text('Dinner · 700 kcal'), findsOneWidget);
    // the empty slot is still there — an open task, not a missing row
    expect(find.byKey(TestKeys.slotHeader('snack')), findsOneWidget);
    expect(find.text('Snack'), findsOneWidget);
    // 'other' only appears once used
    expect(find.byKey(TestKeys.slotHeader('other')), findsNothing);

    // slot order: breakfast < lunch < snack < dinner
    final positions = [
      'breakfast',
      'lunch',
      'snack',
      'dinner',
    ].map((t) => tester.getTopLeft(find.byKey(TestKeys.slotCard(t))).dy);
    expect(positions, orderedEquals(positions.toList()..sort()));

    expect(find.text('Oats'), findsOneWidget);
    expect(find.text('Chicken wrap'), findsOneWidget);
    expect(find.text('Steak'), findsOneWidget);
    expect(find.byKey(TestKeys.mealTile(2)), findsOneWidget);
    expect(find.textContaining('12:30'), findsOneWidget);
  });

  testWidgets('P7c: an empty day shows the four slots, no meals, no void', (
    tester,
  ) async {
    when(() => meals.getDailySummary(any())).thenAnswer(
      (_) async =>
          DailySummary.fromJson({'date': '2026-12-09', 'meal_count': 0}),
    );
    await pumpToday(tester);

    for (final slot in ['breakfast', 'lunch', 'snack', 'dinner']) {
      expect(find.byKey(TestKeys.slotHeader(slot)), findsOneWidget);
    }
    expect(find.byKey(TestKeys.slotHeader('other')), findsNothing);
    expect(find.text('0 meals logged'), findsOneWidget);
    // the fits hint is TODAY-only (2026-12-09 is not the wall clock's day)
    expect(find.textContaining('kcal fits'), findsNothing);
  });

  testWidgets('the week strip selects a day and refetches that date', (
    tester,
  ) async {
    await pumpToday(tester);

    await tapFinder(tester, find.byKey(TestKeys.weekDay('2026-12-08')));

    verify(() => meals.getDailySummary('2026-12-09')).called(1);
    verify(() => meals.getDailySummary('2026-12-08')).called(1);
  });

  testWidgets('P7b: logged days carry goal dots (green within, amber over), '
      'empty days none', (tester) async {
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer(
      (_) async => WeeklySummary.fromJson({
        'end_date': '2026-12-13',
        'days': 7,
        'summaries': [
          {'date': '2026-12-07', 'meal_count': 1, 'total_calories': 2400},
          {'date': '2026-12-08', 'meal_count': 2, 'total_calories': 1900},
          {'date': '2026-12-09', 'meal_count': 0, 'total_calories': 0},
        ],
      }),
    );
    await pumpToday(tester);

    final scheme = Theme.of(tester.element(find.byKey(TestKeys.weekStrip)))
        .colorScheme;
    Color dotColor(String iso) {
      final box = tester.widget<DecoratedBox>(
        find.byKey(TestKeys.weekDayDot(iso)),
      );
      return (box.decoration as BoxDecoration).color!;
    }

    expect(dotColor('2026-12-08'), scheme.withinGoal); // 1900 ≤ 2000
    expect(dotColor('2026-12-07'), scheme.overGoal); // 2400 > 2000
    expect(find.byKey(TestKeys.weekDayDot('2026-12-09')), findsNothing);
  });

  testWidgets('P7b: a left swipe steps the selected day a week forward', (
    tester,
  ) async {
    await pumpToday(tester);

    await tester.fling(
      find.byKey(TestKeys.weekStrip),
      const Offset(-300, 0),
      1200,
    );
    await tester.pumpAndSettle();

    verify(() => meals.getDailySummary('2026-12-16')).called(1);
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

  testWidgets('the header names the selected day and carries no account or '
      'scan chrome (UI pass: one door per action)', (tester) async {
    await pumpToday(tester);

    // The title tracks the SELECTED day, not a hardcoded "Today".
    expect(find.text(dayTitle(selected)), findsOneWidget);
    // Logout lives in Settings; the badge that duplicated it is gone.
    expect(find.text('admin'), findsNothing);
    // Scan lives in the composer; the app-bar entry point is gone.
    expect(find.byIcon(Icons.qr_code_scanner), findsNothing);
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

  group('P6b card expand / edit / re-log', () {
    DailySummary composite() => DailySummary.fromJson({
      'date': '2026-12-09',
      'meal_count': 1,
      'total_calories': 660,
      'meals': [
        {
          'id': 9,
          'date': '2026-12-09',
          'time': '12:30',
          'meal_name': 'Wrap night',
          'name': 'Wrap night',
          'quantity': 1,
          'unit': 'serving',
          'calories': 660,
          'meal_type': 'lunch',
          'items': [
            {
              'id': 1,
              'position': 1,
              'label': 'Tortilla',
              'grams': 120,
              'unit': 'g',
              'food_id': 4,
              'macro_snapshot': {'calories': 300.0},
              'macros': {'calories': 360},
            },
            {
              'id': 2,
              'position': 2,
              'label': 'Sztuka legacy',
              'grams': 2,
              'unit': 'sztuka',
              'macro_snapshot': {'calories': 15000.0},
              'macros': {'calories': 300},
            },
          ],
          'totals': {'calories': 660},
        },
      ],
    });

    Future<void> pumpComposite(WidgetTester tester) async {
      when(() => meals.getDailySummary(any()))
          .thenAnswer((_) async => composite());
      await pumpScreen(
        tester,
        const TodayScreen(),
        meals: meals,
        selectedDate: selected,
      );
    }

    testWidgets('a tile tap expands the READ-ONLY items panel with Edit + '
        'Re-log; legacy units render verbatim', (tester) async {
      await pumpComposite(tester);
      expect(find.byKey(TestKeys.mealItemsPanel(9)), findsNothing);
      await tapFinder(tester, find.byKey(TestKeys.mealTile(9)));
      expect(find.byKey(TestKeys.mealItemsPanel(9)), findsOneWidget);
      expect(
        find.textContaining('Tortilla · 120 g · 360 kcal'),
        findsOneWidget,
      );
      // the frozen legacy line keeps its stored unit, un-converted
      expect(
        find.textContaining('Sztuka legacy · 2 sztuka · 300 kcal'),
        findsOneWidget,
      );
      expect(find.byKey(TestKeys.mealEdit(9)), findsOneWidget);
      expect(find.byKey(TestKeys.mealRelog(9)), findsOneWidget);
    });

    testWidgets('Edit opens the composer seeded from the meal items', (
      tester,
    ) async {
      await pumpComposite(tester);
      await tapFinder(tester, find.byKey(TestKeys.mealTile(9)));
      await tapFinder(tester, find.byKey(TestKeys.mealEdit(9)));
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      expect(find.text('2 items ·'), findsOneWidget);
      expect(find.text('Edit meal'), findsOneWidget);
      // H2: opening a LOGGED meal shows the wire totals at once — the line
      // previews seed from macro_snapshot, not 0 kcal. (Scoped: the tile and
      // group header legitimately render the same number.)
      expect(
        find.descendant(
          of: find.byKey(TestKeys.composerSheet),
          matching: find.text('660 kcal'),
        ),
        findsOneWidget,
      );
      // (the P/C/F strip only knows what the snapshots carry; this fixture's
      // legacy line has calories-only snapshots, which is honest)
      // cancel semantics: back over an UNCHANGED composer exits with no draft
      await tester.binding.handlePopRoute(); // collapse none → focus none →
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsNothing);
      verifyNever(() => meals.createMealV2(any()));
    });

    testWidgets('Re-log POSTs the copy and offers undo (server carries '
        'snapshots)', (tester) async {
      when(() => meals.relogMeal(any(), date: any(named: 'date'))).thenAnswer(
        (_) async => Meal.fromJson({
          'id': 10,
          'date': '2026-12-09',
          'time': '20:15',
          'meal_name': 'Wrap night',
        }),
      );
      when(() => meals.deleteMeal(any())).thenAnswer((_) async {});
      await pumpComposite(tester);
      await tapFinder(tester, find.byKey(TestKeys.mealTile(9)));
      await tapFinder(tester, find.byKey(TestKeys.mealRelog(9)));
      await tester.pumpAndSettle();
      verify(() => meals.relogMeal(9, date: null)).called(1);
      expect(find.textContaining('Re-logged Wrap night'), findsOneWidget);
      await tapFinder(tester, find.text('Undo'));
      await tester.pumpAndSettle();
      verify(() => meals.deleteMeal(10)).called(1);
    });

    testWidgets('every slot "+" opens the composer sheet primed for that '
        'slot (owner: a SCREEN, not an inline panel)', (tester) async {
      await pumpToday(tester);
      for (final type in ['breakfast', 'lunch', 'snack', 'dinner']) {
        expect(find.byKey(TestKeys.groupAddSlot(type)), findsOneWidget);
      }
      await tapFinder(tester, find.byKey(TestKeys.groupAddSlot('lunch')));
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
      // the slot primes the band's default time and the sheet's own flow
      // (P9: the time rides INSIDE the merged day·time·type chip)
      expect(find.textContaining('12:30'), findsWidgets);
      expect(find.text('Log meal'), findsWidgets);
    });
  });
}
