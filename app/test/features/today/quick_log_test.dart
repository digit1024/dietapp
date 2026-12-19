import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/food_history.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:dietapp/features/today/quick_log.dart';
import 'package:dietapp/features/today/today_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

/// P7c: the inline slot quick-log — instant single-line logging with the
/// honest time rule (R5), undo, and the VISIBLE delete affordances (plan
/// fix B): meal ✕ (delete + recreate-undo) and per-item ✕ (PATCH minus the
/// line; the last line deletes the meal).
DailySummary compositeLunch() => DailySummary.fromJson({
  'date': '2026-12-09',
  'meal_count': 1,
  'total_calories': 660,
  'meals': [
    {
      'id': 9,
      'date': '2026-12-09',
      'time': '12:30',
      'meal_name': 'Wrap night',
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

void main() {
  late MockMealRepository meals;
  late MockFoodRepository foods;
  final selected = DateTime(2026, 12, 9);
  final capturedMeals = <Map<String, dynamic>>[];
  final capturedPatches = <Map<String, dynamic>>[];

  setUp(() {
    capturedMeals.clear();
    capturedPatches.clear();
    meals = MockMealRepository();
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => compositeLunch());
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer(
      (_) async =>
          WeeklySummary.fromJson({'summaries': <Map<String, dynamic>>[]}),
    );
    when(() => meals.createMealV2(any())).thenAnswer((inv) async {
      final body = inv.positionalArguments.first as Map<String, dynamic>;
      capturedMeals.add(body);
      final first = (body['items'] as List).first as Map<String, dynamic>;
      return Meal.fromJson({
        'id': 77,
        'date': body['date'],
        'time': body['time'],
        'meal_name': first['label'] ?? 'Oats',
      });
    });
    when(() => meals.patchMeal(any(), any())).thenAnswer((inv) async {
      capturedPatches.add({
        'id': inv.positionalArguments.first as int,
        'body': inv.positionalArguments[1] as Map<String, dynamic>,
      });
      return Meal.fromJson({'id': 9, 'date': '2026-12-09', 'time': '12:30'});
    });
    when(() => meals.deleteMeal(any())).thenAnswer((_) async {});
    when(() => meals.relogMeal(any(), date: any(named: 'date')))
        .thenAnswer((_) async => Meal.fromJson({'id': 10}));

    foods = MockFoodRepository();
    when(() => foods.fetchHistory()).thenAnswer(
      (_) async => FoodHistory.fromJson({
        'recent_items': [
          {
            'label': 'Oats',
            'grams': 80,
            'uses': 4,
            'unit': 'g',
            'food_id': 4,
            'snapshot': {'calories': 380.0},
          },
          {
            'label': 'Homemade broth',
            'grams': 250,
            'uses': 2,
            'unit': 'ml',
            'snapshot': {'calories': 40.0, 'protein': 2.0},
          },
        ],
      }),
    );
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer(
          (_) async => FoodSearchPage.fromJson({
            'total': 1,
            'items': [
              {
                'id': 42,
                'description': 'Muscli',
                'calories': 360,
                'portion_options': [
                  {'key': 'serving', 'label': 'bag', 'grams': 55},
                ],
              },
            ],
          }),
        );
  });

  // 15:00 — snack is the LIVE band; lunch keeps its canonical time.
  Future<void> pumpToday(WidgetTester tester) => pumpScreen(
    tester,
    const TodayScreen(),
    meals: meals,
    foods: foods,
    selectedDate: selected,
    overrides: [
      quickLogProvider.overrideWith(
        () => QuickLogController(now: () => DateTime(2026, 12, 9, 15, 0)),
      ),
    ],
  );

  Future<void> openPanel(WidgetTester tester, String slot) async {
    await tapFinder(tester, find.byKey(TestKeys.groupAddSlot(slot)));
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.quickPanel(slot)), findsOneWidget);
  }

  testWidgets('a recent chip logs INSTANTLY at the slot time — no sheet, '
      'no name, no notes', (tester) async {
    await pumpToday(tester);
    await openPanel(tester, 'lunch');

    expect(find.byKey(TestKeys.quickRecentChip(0)), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.quickRecentChip(0)));
    await tester.pumpAndSettle();

    expect(capturedMeals, hasLength(1));
    final body = capturedMeals.single;
    expect(body['date'], '2026-12-09');
    expect(body['time'], '12:30'); // R5: not the live band → canonical
    expect(body['name'], isNull);
    expect(body['notes'], isNull);
    expect(body['items'], [
      {'food_id': 4, 'grams': 80.0},
    ]);
    expect(find.textContaining('Logged Oats'), findsOneWidget);
    expect(find.byKey(TestKeys.composerSheet), findsNothing);
  });

  testWidgets('the snack slot is LIVE at 15:00 — quick-log stamps NOW', (
    tester,
  ) async {
    await pumpToday(tester);
    await openPanel(tester, 'snack');
    await tapFinder(tester, find.byKey(TestKeys.quickRecentChip(0)));
    await tester.pumpAndSettle();

    expect(capturedMeals.single['time'], '15:00');
  });

  testWidgets('undo on the snack deletes the just-logged meal', (tester) async {
    await pumpToday(tester);
    await openPanel(tester, 'lunch');
    await tapFinder(tester, find.byKey(TestKeys.quickRecentChip(0)));
    await tester.pumpAndSettle();

    await tapFinder(tester, find.text('Undo'));
    await tester.pumpAndSettle();
    verify(() => meals.deleteMeal(77)).called(1);
  });

  testWidgets('a manual recent quick-adds as a free-text line (macros ride '
      'the wire, ml unit preserved)', (tester) async {
    await pumpToday(tester);
    await openPanel(tester, 'lunch');
    await tapFinder(tester, find.byKey(TestKeys.quickRecentChip(1)));
    await tester.pumpAndSettle();

    final line =
        (capturedMeals.single['items'] as List).single as Map<String, dynamic>;
    expect(line['label'], 'Homemade broth');
    expect(line['grams'], 250.0);
    expect(line['unit'], 'ml');
    expect(line['calories'], 40.0);
    expect(line['protein'], 2.0);
    expect(line.containsKey('food_id'), isFalse);
  });

  testWidgets('a search result adds at the DEFAULT portion (serving 55 g)', (
    tester,
  ) async {
    await pumpToday(tester);
    await openPanel(tester, 'lunch');
    await tester.enterText(find.byKey(TestKeys.quickSearchField), 'musc');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.quickResult(0)), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.quickResult(0)));
    await tester.pumpAndSettle();

    expect(capturedMeals.single['items'], [
      {'food_id': 42, 'grams': 55.0},
    ]);
  });

  testWidgets('the meal ✕ deletes with a RECREATE undo — catalog and legacy '
      'free-text lines round-trip exactly', (tester) async {
    await pumpToday(tester);

    await tapFinder(tester, find.byKey(TestKeys.mealRemove(9)));
    await tester.pumpAndSettle();
    verify(() => meals.deleteMeal(9)).called(1);
    expect(find.textContaining('Deleted Wrap night'), findsOneWidget);

    await tapFinder(tester, find.text('Undo'));
    await tester.pumpAndSettle();
    expect(capturedMeals, hasLength(1));
    final body = capturedMeals.single;
    expect(body['name'], 'Wrap night');
    expect(body['time'], '12:30');
    final items = body['items'] as List;
    expect(items[0], {'food_id': 4, 'grams': 120.0});
    // the frozen legacy line keeps its stored unit and per-100-of-unit
    // snapshot verbatim (no 100× rescale — STACK §4 trap honored)
    expect(items[1], {
      'label': 'Sztuka legacy',
      'grams': 2.0,
      'unit': 'sztuka',
      'calories': 15000.0,
    });
  });

  testWidgets('an item ✕ PATCHES the remainder; the LAST item deletes the '
      'meal instead (a meal without lines is not a meal)', (tester) async {
    // The day data must MOVE like the server's would: after the first PATCH
    // the refetched meal carries only the sztuka line, so its ✕ is the last.
    var remaining = compositeLunch();
    when(() => meals.getDailySummary(any())).thenAnswer((_) async => remaining);
    when(() => meals.patchMeal(any(), any())).thenAnswer((inv) async {
      final body = inv.positionalArguments[1] as Map<String, dynamic>;
      capturedPatches.add({
        'id': inv.positionalArguments.first as int,
        'body': body,
      });
      final items = (body['items'] as List).cast<Map<String, dynamic>>();
      if (items.length == 1 && items.single['label'] == 'Sztuka legacy') {
        remaining = DailySummary.fromJson({
          'date': '2026-12-09',
          'meal_count': 1,
          'total_calories': 300,
          'meals': [
            {
              'id': 9,
              'date': '2026-12-09',
              'time': '12:30',
              'meal_name': 'Wrap night',
              'calories': 300,
              'meal_type': 'lunch',
              'items': [
                {
                  'id': 2,
                  'position': 1,
                  'label': 'Sztuka legacy',
                  'grams': 2,
                  'unit': 'sztuka',
                  'macro_snapshot': {'calories': 15000.0},
                  'macros': {'calories': 300},
                },
              ],
            },
          ],
        });
      }
      return Meal.fromJson({'id': 9, 'date': '2026-12-09', 'time': '12:30'});
    });

    await pumpToday(tester);
    await tapFinder(tester, find.byKey(TestKeys.mealTile(9)));
    await tester.pumpAndSettle();

    await tapFinder(tester, find.byKey(TestKeys.itemRemove(9, 1)));
    await tester.pumpAndSettle();
    expect(capturedPatches, hasLength(1));
    expect(capturedPatches.single['id'], 9);
    final items = (capturedPatches.single['body'] as Map)['items'] as List;
    expect(items, [
      {
        'label': 'Sztuka legacy',
        'grams': 2.0,
        'unit': 'sztuka',
        'calories': 15000.0,
      },
    ]);
    expect(find.textContaining('Removed Tortilla'), findsOneWidget);

    // second removal empties the meal → delete path, worded snack
    await tapFinder(tester, find.byKey(TestKeys.itemRemove(9, 2)));
    await tester.pumpAndSettle();
    verify(() => meals.deleteMeal(9)).called(1);
    expect(find.text('Last item — meal deleted'), findsOneWidget);
  });

  testWidgets('the panel search error surfaces inline, never as a dialog', (
    tester,
  ) async {
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenThrow(ApiException('Cannot reach the server'));
    await pumpToday(tester);
    await openPanel(tester, 'lunch');
    await tester.enterText(find.byKey(TestKeys.quickSearchField), 'musc');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.quickError), findsOneWidget);
    expect(find.textContaining('Cannot reach the server'), findsOneWidget);
  });
}
