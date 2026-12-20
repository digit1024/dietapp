import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:dietapp/features/today/today_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

/// P7c (revised): the slot card's VISIBLE delete affordances.
/// The inline quick-log panel was removed after the owner's device session
/// ("+" must go to a screen) — the sheet covers adding; what stays on the
/// day are the ✕ affordances and their undo paths.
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
          WeeklySummary.fromJson({'end_date': '2026-12-13', 'days': 7}),
    );
    when(() => meals.createMealV2(any())).thenAnswer((inv) async {
      capturedMeals.add(inv.positionalArguments.first as Map<String, dynamic>);
      return Meal.fromJson({'id': 77, 'date': '2026-12-09', 'time': '12:30'});
    });
    when(() => meals.patchMeal(any(), any())).thenAnswer((inv) async {
      capturedPatches.add({
        'id': inv.positionalArguments.first as int,
        'body': inv.positionalArguments[1] as Map<String, dynamic>,
      });
      return Meal.fromJson({'id': 9, 'date': '2026-12-09', 'time': '12:30'});
    });
    when(() => meals.deleteMeal(any())).thenAnswer((_) async {});
  });

  Future<void> pumpToday(WidgetTester tester) => pumpScreen(
    tester,
    const TodayScreen(),
    meals: meals,
    selectedDate: DateTime(2026, 12, 9),
  );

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
}
