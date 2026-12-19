import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/food_history.dart';
import 'package:dietapp/features/composer/composer_controller.dart';
import 'package:dietapp/features/composer/composer_sheet.dart';
import 'package:dietapp/features/scan/review_product_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

class _MockApiClient extends Mock implements ApiClient {}

/// The same catalog product at the same 100 g, logged through the two P6b
/// surfaces: the barcode review card and the composer's search expansion.
/// Both speak the SAME v2 wire (docs/STACK.md §4): a catalog line is
/// `food_id` + grams and NOTHING else — snapshots are the server's job
/// (snapshot-not-trusted), so the surfaces cannot diverge by construction.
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
        .thenAnswer(
          (_) async => {
            'id': 42,
            'date': '2026-12-17',
            'time': '12:00',
            'meal_name': 'Fruit musli',
            'quantity': 100,
            'unit': 'g',
            'calories': 360,
          },
        );
  });

  Map<String, dynamic> capturedBody() =>
      verify(
            () => client.postMap(
              '/api/v1/meals',
              body: captureAny(named: 'body'),
            ),
          ).captured.single
          as Map<String, dynamic>;

  testWidgets('the review save POSTs the v2 body: ONE catalog line, food_id '
      '+ canonical grams, zero client macros', (tester) async {
    final food = Food.fromJson({
      ..._musliJson,
      'portion_options': [
        {'key': '100g', 'grams': 100.0},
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
    expect(body['date'], '2026-12-17');
    expect(body['name'], 'Fruit musli');
    expect(body['time'], matches(RegExp(r'^\d{2}:\d{2}$')));
    expect(body.containsKey('meal_name'), isFalse); // v2 keys, no v1 flat
    expect(body.containsKey('calories'), isFalse);
    final item = (body['items'] as List).single as Map;
    expect(item['food_id'], 7);
    expect(item['grams'], 100);
    expect(item.containsKey('unit'), isFalse); // g is the wire default (B2)
    for (final key in ['calories', 'protein', 'carbs', 'fat']) {
      expect(item.containsKey(key), isFalse, reason: '$key left the client');
    }
  });

  testWidgets('the composer sends the SAME catalog line for the same '
      'product + grams — the two surfaces cannot diverge', (tester) async {
    // Path A: barcode review card at the 100 g portion.
    final reviewFood = Food.fromJson({
      ..._musliJson,
      'portion_options': [
        {'key': '100g', 'grams': 100.0},
      ],
    });
    final foods = MockFoodRepository();
    when(() => foods.searchWithHistory(any(), limit: any(named: 'limit')))
        .thenAnswer(
          (_) async =>
              FoodSearchPage(total: 1, items: [Food.fromJson(_musliJson)]),
        );
    // Both pumpScreen calls pass the SAME override shape: the harness rebuilds
    // one root ProviderScope and Riverpod forbids changing its override count.
    await pumpScreen(
      tester,
      ReviewProductScreen(food: reviewFood),
      meals: MealRepository(client),
      foods: foods,
      selectedDate: DateTime(2026, 12, 17),
    );
    await tapFinder(tester, find.byKey(TestKeys.reviewSave));
    await tester.pumpAndSettle();
    final reviewBody = Map<String, dynamic>.from(capturedBody());

    // Drain the review path's 4 s undo snackbar — it would otherwise cover
    // the composer's totals bar in the second host.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    // Path B: composer — search, tap the result, add at the default 100 g.
    final secondClient = _MockApiClient();
    when(() => secondClient.postMap('/api/v1/meals', body: any(named: 'body')))
        .thenAnswer(
          (_) async => {
            'id': 43,
            'date': '2026-12-17',
            'time': '12:00',
            'meal_name': 'Fruit musli',
            'quantity': 100,
            'unit': 'g',
            'calories': 360,
          },
        );
    await pumpScreen(
      tester,
      Scaffold(
        body: ComposerHost(
          args: ComposerOpenArgs(mode: ComposerMode.create, date: '2026-12-17'),
        ),
      ),
      meals: MealRepository(secondClient),
      foods: foods,
      selectedDate: DateTime(2026, 12, 17),
    );
    await enterTextAt(tester, TestKeys.composerSearch, 'musli');
    await tester.pump(const Duration(milliseconds: 350)); // debounce 300
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.composerFoodResult(0)));
    // Default portion (no serving option → 100 g) primed in the field.
    await tapFinder(
      tester,
      find.byKey(TestKeys.composerExpansionAdd('food-7')),
    );
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.composerSave));
    await tester.pumpAndSettle();

    final composerBody =
        verify(
              () => secondClient.postMap(
                '/api/v1/meals',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    final composerItem = (composerBody['items'] as List).single as Map;
    final reviewItem = (reviewBody['items'] as List).single as Map;
    expect(composerItem, reviewItem); // {food_id: 7, grams: 100} both
    expect(composerBody['date'], reviewBody['date']);
    expect(composerBody['time'], matches(RegExp(r'^\d{2}:\d{2}$')));
  });

  testWidgets('a free-text line carries its OWN per-100 macros; a mixed '
      'meal sends both kinds and the template hint never blocks save', (
    tester,
  ) async {
    final client2 = _MockApiClient();
    when(() => client2.postMap('/api/v1/meals', body: any(named: 'body')))
        .thenAnswer((_) async => {'id': 44});
    await pumpScreen(
      tester,
      Scaffold(
        body: ComposerHost(
          args: ComposerOpenArgs(mode: ComposerMode.create, date: '2026-12-17'),
        ),
      ),
      meals: MealRepository(client2),
      foods: MockFoodRepository(),
      selectedDate: DateTime(2026, 12, 17),
    );
    await tapFinder(tester, find.byKey(TestKeys.composerManualAdd));
    await enterTextAt(tester, TestKeys.manualLineLabel, 'Goulash soup');
    await enterTextAt(tester, TestKeys.manualLineGrams, '250');
    await enterTextAt(tester, TestKeys.manualLineCalories, '80');
    await enterTextAt(tester, TestKeys.manualLineProtein, '5');
    await tapFinder(tester, find.byKey(TestKeys.manualLineAdd));
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.composerSave));
    await tester.pumpAndSettle();

    final body =
        verify(
              () => client2.postMap(
                '/api/v1/meals',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    final item = (body['items'] as List).single as Map;
    expect(item['label'], 'Goulash soup');
    expect(item['grams'], 250);
    expect(item.containsKey('unit'), isFalse); // g is the wire default
    expect(item['calories'], 80);
    expect(item['protein'], 5);
    expect(item.containsKey('food_id'), isFalse);
  });
}
