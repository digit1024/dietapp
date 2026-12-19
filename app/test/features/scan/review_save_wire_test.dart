import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/features/log_meal/log_meal_screen.dart';
import 'package:dietapp/features/scan/review_product_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

class _MockApiClient extends Mock implements ApiClient {}

/// Same product, same 100 g logging amount, reached through the two logging
/// paths. The review card offers it as a 100 g chip choice; the search panel
/// models it as the implicit 100 g portion at quantity 1. The record carries
/// the full macro quartet so the two wire bodies can be compared field by
/// field; the missing-nutrient case is pinned by its own test below.
const _musliJson = {
  'id': 7,
  'description': 'Fruit musli',
  'calories': 360.0,
  'protein': 9.0,
  'carbs': 66.0,
  'fat': 6.0,
};

void main() {
  late _MockApiClient client;

  setUpAll(() {
    registerFallbacks();
    registerFallbackValue(<String, dynamic>{});
  });

  setUp(() {
    client = _MockApiClient();
    when(() => client.postMap('/api/v1/meals', body: any(named: 'body')))
        .thenAnswer((_) async => {'id': 42});
  });

  Map<String, dynamic> capturedBody() =>
      verify(
            () => client.postMap(
              '/api/v1/meals',
              body: captureAny(named: 'body'),
            ),
          ).captured.single
          as Map<String, dynamic>;

  testWidgets('the review save POSTs the canonical wire body: unit g, gram '
      'quantity, scaled macros (P3a item 9)', (tester) async {
    final food = Food.fromJson({
      ..._musliJson,
      'portion_options': [
        {'key': 'serving', 'grams': 100.0},
      ],
    });
    await pumpScreen(
      tester,
      ReviewProductScreen(food: food),
      meals: MealRepository(client),
      selectedDate: DateTime(2026, 12, 17),
    );

    await tapFinder(tester, find.byKey(TestKeys.reviewSave));
    await tester.pumpAndSettle();

    final body = capturedBody();
    expect(body['unit'], 'g');
    expect(body['quantity'], 100);
    expect(body['meal_name'], 'Fruit musli');
    expect(body['date'], '2026-12-17');
    expect(body['time'], matches(RegExp(r'^\d{2}:\d{2}$')));
    // 100 g of 360/9/66/6 per 100 g — the scaled macros, on the WIRE.
    expect(body['calories'], closeTo(360, 0.01));
    expect(body['protein'], closeTo(9, 0.01));
    expect(body['carbs'], closeTo(66, 0.01));
    expect(body['fat'], closeTo(6, 0.01));
    expect(body.containsKey('mealName'), isFalse); // canonical keys only
  });

  testWidgets('a nutrient the record does not carry stays ABSENT from the '
      'wire body instead of turning into a zero', (tester) async {
    final food = Food.fromJson({
      'id': 7,
      'description': 'Rice cakes',
      'calories': 400.0,
      'protein': 8.0,
      'fat': 1.0, // carbs missing
      'portion_options': [
        {'key': 'serving', 'grams': 50.0},
      ],
    });
    await pumpScreen(
      tester,
      ReviewProductScreen(food: food),
      meals: MealRepository(client),
      selectedDate: DateTime(2026, 12, 17),
    );

    await tapFinder(tester, find.byKey(TestKeys.reviewSave));
    await tester.pumpAndSettle();

    final body = capturedBody();
    expect(body['quantity'], 50);
    expect(body['calories'], closeTo(200, 0.01));
    expect(body.containsKey('carbs'), isFalse); // null never becomes 0
    expect(body['protein'], closeTo(4, 0.01));
    expect(body['fat'], closeTo(0.5, 0.01));
  });

  testWidgets('N1 parity: the search panel sends the SAME macro body for the '
      'same grams — the two logging paths cannot diverge', (tester) async {
    // Path A: barcode review card, 100 g chosen directly.
    final reviewFood = Food.fromJson({
      ..._musliJson,
      'portion_options': [
        {'key': '100g', 'grams': 100.0},
      ],
    });
    final foods = MockFoodRepository();
    when(
      () => foods.search(any()),
    ).thenAnswer((_) async => (total: 1, items: [Food.fromJson(_musliJson)]));
    when(() => foods.getById(any()))
        .thenAnswer((_) async => Food.fromJson(_musliJson));
    final reviewMeals = MealRepository(client);
    await pumpScreen(
      tester,
      ReviewProductScreen(food: reviewFood),
      meals: reviewMeals,
      foods: foods, // same override shape for both pumpScreens
      selectedDate: DateTime(2026, 12, 17),
    );
    await tapFinder(tester, find.byKey(TestKeys.reviewSave));
    await tester.pumpAndSettle();
    final reviewBody = Map<String, dynamic>.from(capturedBody());

    // Path B: food search panel, 100 g portion × quantity 1.
    await pumpScreen(
      tester,
      const LogMealScreen(),
      meals: MealRepository(client),
      foods: foods,
      selectedDate: DateTime(2026, 12, 17),
    );
    await tester.enterText(find.byKey(TestKeys.logSearch), 'musli');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.foodResult(0)));
    // Default: the first portion (100 g) at quantity 1 — same total grams.
    await tapFinder(tester, find.byKey(TestKeys.logSaveMeal));
    await tester.pumpAndSettle();
    final panelBody = capturedBody();

    for (final key in ['calories', 'protein', 'carbs', 'fat']) {
      expect(panelBody[key], reviewBody[key], reason: '$key diverged');
    }
    expect(panelBody['meal_name'], reviewBody['meal_name']);
    // The units DIFFER by design (portion modifier vs canonical g) — the
    // macro math is what must never diverge.
    expect(reviewBody['unit'], 'g');
  });
}
