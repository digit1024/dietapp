import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/features/log_meal/widgets/food_search_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

void main() {
  late MockMealRepository meals;
  late MockFoodRepository foods;

  setUpAll(registerFallbacks);

  setUp(() {
    meals = MockMealRepository();
    foods = MockFoodRepository();
    when(() => meals.createMeal(any()))
        .thenAnswer((_) async => Meal.fromJson({'id': 1}));
  });

  Future<void> pump(WidgetTester tester) => pumpScreen(
    tester,
    const FoodSearchPanel(),
    meals: meals,
    foods: foods,
    selectedDate: DateTime(2026, 12, 17),
  );

  /// Types a query and lets the 400 ms debounce fire.
  Future<void> search(WidgetTester tester, String q) async {
    await tester.enterText(find.byKey(TestKeys.logSearch), q);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  testWidgets('P3 rows show brand + weight secondary line', (tester) async {
    when(() => foods.search(any())).thenAnswer(
      (_) async => (
        total: 1,
        items: [
          Food.fromJson({
            'id': 1,
            'description': 'Mleko',
            'calories': 57,
            'brands': 'Mlekpol',
            'quantity_raw': '1 l',
          }),
        ],
      ),
    );
    await pump(tester);
    await search(tester, 'mleko');

    expect(find.text('Mlekpol · 1 l'), findsOneWidget);
    expect(find.text('57 kcal / 100g'), findsOneWidget);
  });

  testWidgets('legacy FDC rows keep the plain kcal subtitle and a '
      'placeholder thumb', (tester) async {
    when(() => foods.search(any())).thenAnswer(
      (_) async => (
        total: 1,
        items: [
          Food.fromJson({
            'id': 2,
            'description': 'Chicken',
            'calories': 200,
            'food_portions': [
              {'amount': 1, 'gramWeight': 100},
            ],
          }),
        ],
      ),
    );
    await pump(tester);
    await search(tester, 'chicken');

    expect(find.text('200 kcal / 100g'), findsOneWidget);
    // No image_urls → the placeholder glyph, never a broken frame.
    expect(find.byKey(TestKeys.foodResultImagePlaceholder(0)), findsOneWidget);
  });

  testWidgets('enriched empty state offers the scan shortcut instead of a '
      'dead end', (tester) async {
    when(() => foods.search(any()))
        .thenAnswer((_) async => (total: 0, items: <Food>[]));
    await pump(tester);
    await search(tester, 'zzzqqq');

    expect(find.byKey(TestKeys.searchEmpty), findsOneWidget);
    expect(find.textContaining('Nothing found'), findsOneWidget);
    expect(find.textContaining('Try scanning'), findsOneWidget);
    expect(find.byKey(TestKeys.searchEmptyScan), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.searchEmptyScan));
    await tester.pumpAndSettle();
    expect(find.text('stub:/scan'), findsOneWidget);
  });

  testWidgets('the empty state does not flash while typing or on errors', (
    tester,
  ) async {
    await pump(tester);
    // Too short to search → no empty-state (it would lie about the search);
    // the P5 min-3 gate explains itself instead.
    await tester.enterText(find.byKey(TestKeys.logSearch), 'a');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.searchEmpty), findsNothing);
    expect(find.byKey(TestKeys.searchMinLengthHint), findsOneWidget);
    verifyNever(() => foods.search(any()));

    when(() => foods.search(any()))
        .thenThrow(ApiException('boom', statusCode: 500));
    await search(tester, 'abc');
    expect(find.byKey(TestKeys.searchEmpty), findsNothing);
    expect(find.text('Search failed'), findsOneWidget);
  });

  testWidgets('trigram-less input never hits the network and the hint wins', (
    tester,
  ) async {
    // Server contract (STACK §4): '---' answers ([], 0) short-circuited —
    // the client must not fire it AND must not render a false "Nothing
    // found"; the gate hint covers both sub-3 and trigram-less shapes.
    when(() => foods.search(any()))
        .thenAnswer((_) async => (total: 0, items: <Food>[]));
    await pump(tester);
    await search(tester, '---');
    verifyNever(() => foods.search(any()));
    expect(find.byKey(TestKeys.searchEmpty), findsNothing);
    expect(find.byKey(TestKeys.searchMinLengthHint), findsOneWidget);
  });
}
