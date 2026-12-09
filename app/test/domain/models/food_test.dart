import 'dart:convert';

import 'package:dietapp/domain/models/food.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Food.fromJson', () {
    test('reads the snake_case keys of a search hit', () {
      final food = FoodSearchItem.fromJson({
        'id': 12,
        'fdc_id': 170245,
        'ndb_number': '05011',
        'description': 'Chicken, broiler, rotisserie',
        'food_class': 'FinalFood',
        'food_category': 'Poultry Products',
        'scientific_name': null,
        'calories': 184.0,
        'protein': 29.1,
        'carbs': 0,
        'fat': 7.35,
        'data_type': 'Foundation',
        'publication_date': '2015-01-01',
        'is_historical_reference': false,
      });

      expect(food.id, 12);
      expect(food.fdcId, 170245);
      expect(food.ndbNumber, '05011');
      expect(food.description, 'Chicken, broiler, rotisserie');
      expect(food.foodClass, 'FinalFood');
      expect(food.foodCategory, 'Poultry Products');
      expect(food.scientificName, isNull);
      expect(food.calories, 184.0);
      expect(food.protein, 29.1);
      expect(food.carbs, 0.0);
      expect(food.fat, 7.35);
      expect(food.dataType, 'Foundation');
      expect(food.isHistoricalReference, isFalse);
      expect(food.subtitle, '184 kcal / 100g');
    });

    test('is_historical_reference is a real bool, and degrades to false', () {
      expect(
        Food.fromJson({'is_historical_reference': true}).isHistoricalReference,
        isTrue,
      );
      expect(
        Food.fromJson({'is_historical_reference': false}).isHistoricalReference,
        isFalse,
      );
      // Per docs/STACK.md section 4 anything that is not `true` is false.
      expect(
        Food.fromJson({'is_historical_reference': 1}).isHistoricalReference,
        isFalse,
      );
      expect(
        Food.fromJson({'is_historical_reference': 'yes'}).isHistoricalReference,
        isFalse,
      );
      expect(Food.fromJson({}).isHistoricalReference, isFalse);
    });

    test('falls back to the category when the calories are unknown', () {
      final food = Food.fromJson({
        'description': 'Unknown',
        'food_category': 'Spices',
      });
      expect(food.calories, isNull);
      expect(food.subtitle, 'Spices');
      expect(Food.fromJson({}).subtitle, '');
    });
  });

  group('FoodPortion', () {
    test('formats a labelled portion as "<amount> <modifier> (<g>g)"', () {
      final portion = FoodPortion.fromJson({
        'id': 302535,
        'amount': 1.0,
        'gramWeight': 91.0,
        'measureUnit': {'id': 328, 'name': 'cup', 'abbreviation': 'cup'},
      });
      expect(portion.label, '1 cup (91g)');
      expect(portion.id, 302535);
      expect(portion.gramWeight, 91.0);
      expect(portion.modifier, 'cup');
    });

    test('falls back to grams when there is no modifier', () {
      expect(FoodPortion.fromJson({'gramWeight': 100}).label, '100g');
      expect(
        FoodPortion.fromJson({'amount': 2, 'modifier': '', 'gramWeight': 50.4})
            .label,
        '50g',
      );
      expect(FoodPortion.fromJson({}).label, '100g');
    });

    test('accepts a fractional amount and a plain-string measure unit', () {
      expect(
        FoodPortion.fromJson({
          'amount': 0.5,
          'measureUnit': 'slice',
          'gramWeight': 28,
        }).label,
        '0.5 slice (28g)',
      );
    });
  });

  group('FoodDetail JSON columns', () {
    test('parses portions the server already decoded', () {
      final food = FoodDetail.fromJson({
        'id': 1,
        'description': 'Rice',
        'food_portions': [
          {
            'amount': 1,
            'gramWeight': 45,
            'measureUnit': {'abbreviation': 'oz'},
          },
        ],
      });
      expect(food.portions.single.label, '1 oz (45g)');
    });

    test('tolerates a double-encoded JSON column', () {
      final doubleEncoded = jsonEncode(
        jsonEncode([
          {'amount': 2, 'gramWeight': 60, 'modifier': 'piece'},
        ]),
      );
      final food = FoodDetail.fromJson({
        'id': 2,
        'description': 'Bread',
        'food_portions': doubleEncoded,
      });
      expect(food.portions.single.label, '2 piece (60g)');
    });

    test('yields nothing for malformed or missing JSON', () {
      expect(
        FoodDetail.fromJson({'food_portions': '{not json'}).portions,
        isEmpty,
      );
      expect(FoodDetail.fromJson({'food_portions': ''}).portions, isEmpty);
      expect(FoodDetail.fromJson({'food_portions': null}).portions, isEmpty);
      expect(FoodDetail.fromJson({}).portions, isEmpty);
      expect(
        FoodDetail.fromJson({
          'food_portions': {'amount': 1},
        }).portions,
        isEmpty,
      );
    });

    test('parses all_nutrients and nutrient_conversion_factors', () {
      final food = FoodDetail.fromJson({
        'id': 3,
        'description': 'Egg',
        'all_nutrients': [
          {'nutrientName': 'Protein', 'amount': 12.6, 'unitName': 'g'},
        ],
        'nutrient_conversion_factors': {'proteinValue': 6.25, 'fatValue': 8.79},
      });
      expect(food.allNutrients.single['nutrientName'], 'Protein');
      expect(food.nutrientConversionFactors['proteinValue'], 6.25);
    });

    test('accepts an empty conversion-factor list (the importer default)', () {
      final food = FoodDetail.fromJson({
        'id': 4,
        'description': 'Water',
        'nutrient_conversion_factors': [],
        'all_nutrients': jsonEncode([]),
      });
      expect(food.nutrientConversionFactors, isEmpty);
      expect(food.allNutrients, isEmpty);
    });
  });
}
