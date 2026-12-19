import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/meal_item.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pins the CLIENT side of the frozen P6a meal wire (docs/STACK.md §4). The
/// server's own suite pins what it emits; this pins how the composer reads it.
void main() {
  group('Meal v2 additions', () {
    final meal = Meal.fromJson({
      'id': 9,
      'date': '2026-12-09',
      'time': '12:30',
      'meal_name': 'Fallback name',
      'name': 'Composed lunch',
      'quantity': 1,
      'unit': 'serving',
      'calories': 660,
      'items': [
        {
          'id': 1,
          'position': 1,
          'label': 'Tortilla',
          'grams': 120,
          'unit': 'g',
          'food_id': 4,
          'macro_snapshot': {
            'calories': 300.0,
            'protein': 9.0,
            'carbs': 55.0,
            'fat': 4.0,
            'fiber': null,
            'sugar': 2.0,
            'source': 'off',
            'origin': 'catalog',
            'image_base': 'abc123',
          },
          'macros': {'calories': 360, 'protein': 10.8, 'carbs': 66, 'fat': 4.8},
        },
        {
          // A legacy backfilled line: no catalog id, stored unit verbatim.
          'id': 2,
          'position': 2,
          'label': 'Bread',
          'grams': 2,
          'unit': 'sztuka',
          'macro_snapshot': {'calories': 265, 'source': 'food'},
          'macros': {'calories': 530},
        },
      ],
      'totals': {
        'calories': 890,
        'protein': 10.8,
        'carbs': 66,
        'fat': 4.8,
        'fiber': 0,
        'sugar': 2.4,
      },
    });

    test('name/items/totals parse; displayName prefers the composite name', () {
      expect(meal.displayName, 'Composed lunch');
      expect(meal.items.length, 2);
      expect(meal.totals?.calories, 890);
    });

    test('catalog lines expose food_id + snapshot macros per 100 unit', () {
      final tortilla = meal.items.first;
      expect(tortilla.foodId, 4);
      expect(tortilla.isCatalog, isTrue);
      expect(tortilla.per100['calories'], 300);
      expect(tortilla.per100['sugar'], 2);
      expect(tortilla.per100['fiber'], isNull); // unknown ≠ zero
      expect(tortilla.imageBase, 'abc123');
      expect(tortilla.lineMacros.calories, 360);
    });

    test(
      'legacy lines keep grams+unit VERBATIM (no silent gram conversion)',
      () {
        final bread = meal.items.last;
        expect(bread.foodId, isNull);
        expect(bread.unit, 'sztuka');
        expect(bread.grams, 2); // 2 sztuka — NOT 2 grams
        expect(bread.hasImage, isFalse);
      },
    );

    test('a v1-shaped row still parses: items empty, name falls back', () {
      final legacy = Meal.fromJson({
        'id': 1,
        'date': '2026-12-01',
        'time': '08:00',
        'meal_name': 'Oats',
        'quantity': 1,
        'unit': 'bowl',
        'calories': 300,
      });
      expect(legacy.items, isEmpty);
      expect(legacy.totals, isNull);
      expect(legacy.displayName, 'Oats');
    });

    test('copyWith keeps the composite payload intact', () {
      final changed = meal.copyWith(date: '2026-12-10');
      expect(changed.items.length, 2);
      expect(changed.name, 'Composed lunch');
      expect(changed.totals?.calories, 890);
    });
  });

  group('ComposerLineBody (send side)', () {
    test('catalog: food_id+grams; ml is the ONLY unit ever sent', () {
      expect(ComposerLineBody.catalog(foodId: 7, grams: 100), {
        'food_id': 7,
        'grams': 100,
      });
      expect(ComposerLineBody.catalog(foodId: 7, grams: 250, unit: 'ml'), {
        'food_id': 7,
        'grams': 250,
        'unit': 'ml',
      });
    });

    test('free-text: label/grams/per-100 macros; unknown nutrients absent, '
        'non-g unit rides along', () {
      final body = ComposerLineBody.freeText(
        label: 'Soup',
        grams: 250,
        unit: 'ml',
        calories: 80,
        carbs: null,
      );
      expect(body['label'], 'Soup');
      expect(body['unit'], 'ml');
      expect(body['calories'], 80);
      expect(body.containsKey('carbs'), isFalse);
      expect(body.containsKey('protein'), isFalse);
      expect(
        ComposerLineBody.freeText(
          label: 'X',
          grams: 1,
          unit: 'g',
          calories: 1,
        ).containsKey('unit'),
        isFalse,
      );
    });
  });

  group('MealTotals', () {
    test('missing block maps to zeros without throwing', () {
      final totals = MealTotals.fromJson(null);
      expect(totals.calories, 0);
      expect(MealTotals.keys, containsAll(['calories', 'fiber', 'sugar']));
    });
  });
}
