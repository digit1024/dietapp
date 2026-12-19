import 'dart:convert';

import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/domain/models/food_meta.dart';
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

  // P2 additive fields: nullable, tolerant, never throws on a pre-P2 payload.
  group('Food P2 additive fields', () {
    test('parses a full enriched OFF product', () {
      final food = Food.fromJson({
        'id': 7,
        'description': 'Fruit musli',
        'fdc_id': null,
        'language': 'pl',
        'source': 'off',
        'source_id': '5901234500001',
        'brands': 'Kofita',
        'quantity_g': 900.0,
        'quantity_raw': '900 g',
        'nutriscore_grade': 'A',
        'nova_group': 4,
        'vegan': true,
        'vegetarian': null,
        'allergens': ['en:gluten', 'en:nuts'],
        'portion_options': [
          {'key': '100g', 'label': null, 'grams': 100.0},
          {'key': 'serving', 'label': '1 bowl', 'grams': 30.0},
          {'key': 'package', 'label': '900 g', 'grams': null, 'raw': '900 g'},
        ],
        'image_base': 'https://images.openfoodfacts.org/images/products/x/',
        'image_keys': ['front_pl'],
        'image_urls': {
          'front_400': 'https://x/front_pl.231.400.jpg',
          'front_200': null,
          'nutrition_400': null,
          'ingredients_400': null,
        },
        'provenance': {
          'source': 'off',
          'source_updated_at': '2026-03-14T03:50:09',
          'import_batch': 'off-7ab18f2f-20261216',
        },
        'markets': ['PL', 'DE'],
      });

      expect(food.fdcId, isNull);
      expect(food.language, 'pl');
      expect(food.source, 'off');
      expect(food.sourceId, '5901234500001');
      expect(food.brands, 'Kofita');
      expect(food.quantityG, 900);
      expect(food.quantityLabel, '900 g');
      expect(food.nutriscoreGrade, 'a'); // lower-cased for uniform matching
      expect(food.novaGroup, 4);
      expect(food.vegan, isTrue);
      expect(food.vegetarian, isNull); // unknown stays unknown
      expect(food.allergens, ['en:gluten', 'en:nuts']);
      expect(food.markets, ['PL', 'DE']);

      expect(food.portionOptions, hasLength(3));
      expect(food.portionOptions[1].chipLabel, 'Serving (30 g)');
      expect(food.portionOptions[2].hasGrams, isFalse);
      expect(food.portionOptions[0].chipLabel, '100 g');

      expect(food.imageUrls['front_400'], 'https://x/front_pl.231.400.jpg');
      expect(food.imageUrls['front_200'], isNull);
      // front_200 absent → front_400 is the best render offered.
      expect(food.frontImageUrl, 'https://x/front_pl.231.400.jpg');

      expect(food.provenance?.importBatch, 'off-7ab18f2f-20261216');
      expect(food.provenance?.sourceUpdatedAt, '2026-03-14T03:50:09');
      expect(food.offProductUrl, contains('5901234500001'));
    });

    test('pre-P2 payloads degrade to nulls and empties', () {
      final food = Food.fromJson({'id': 1, 'description': 'Chicken'});
      expect(food.language, isNull);
      expect(food.source, isNull);
      expect(food.brands, isNull);
      expect(food.quantityG, isNull);
      expect(food.nutriscoreGrade, isNull);
      expect(food.novaGroup, isNull);
      expect(food.vegan, isNull);
      expect(food.allergens, isEmpty);
      expect(food.portionOptions, isEmpty);
      expect(food.imageUrls, isEmpty);
      expect(food.frontImageUrl, isNull);
      expect(food.provenance, isNull);
      expect(food.markets, isEmpty);
      expect(food.offProductUrl, isNull);
      expect(food.quantityLabel, isNull);
    });

    test('junk in the additive block never throws', () {
      final food = Food.fromJson({
        'id': 1,
        'description': 'Weird',
        'quantity_g': 'not a number',
        'nova_group': 'four',
        'vegan': 'yes',
        'allergens': '"en:gluten"',
        'portion_options': {'key': '100g'},
        'image_urls': [1, 2],
        'provenance': 'off',
        'markets': null,
        'brands': '   ',
      });
      expect(food.quantityG, isNull);
      expect(food.novaGroup, isNull);
      expect(food.vegan, isNull);
      expect(food.allergens, isEmpty);
      expect(food.portionOptions, isEmpty);
      expect(food.imageUrls, isEmpty);
      expect(food.provenance, isNull);
      expect(food.markets, isEmpty);
      expect(food.brands, isNull); // whitespace-only cleans to null
    });

    test('empty-string quantity_raw degrades to the grams fallback', () {
      final food = Food.fromJson({'quantity_raw': '  ', 'quantity_g': 250});
      expect(food.quantityLabel, '250 g');
    });

    test(
      'F-4: non-string entries in allergens/markets drop, never stringify',
      () {
        final food = Food.fromJson({
          'allergens': ['en:gluten', 42, null, '   ', true],
          'markets': ['PL', 7, false],
        });
        expect(food.allergens, ['en:gluten']);
        expect(food.markets, ['PL']);
      },
    );

    test('F-5: stringified legacy numeric columns degrade, never throw', () {
      final food = Food.fromJson({
        'id': '12',
        'description': 'Hand-edited row',
        'fdc_id': '170245',
        'calories': '184.0',
        'protein': '29.1',
        'carbs': '0',
        'fat': '7.35',
      });
      expect(food.id, 0); // wrong type is no id, not a crashed list row
      expect(food.fdcId, isNull);
      expect(food.calories, isNull);
      expect(food.protein, isNull);
      expect(food.carbs, isNull);
      expect(food.fat, isNull);
      // Proper numerals still parse, ints included.
      final real = Food.fromJson({'id': 12, 'carbs': 0});
      expect(real.id, 12);
      expect(real.carbs, 0.0);
    });

    test('N9: the OFF product URL is segment-built, junk cannot escape', () {
      final ok = Food.fromJson({'source': 'off', 'source_id': '5901234500001'});
      expect(
        ok.offProductUrl,
        'https://world.openfoodfacts.org/product/5901234500001',
      );
      final junk = Food.fromJson({'source': 'off', 'source_id': 'a/b?x=1#y'});
      // Exactly ONE path segment: slash, question mark and hash are encoded,
      // so a bad import can neither change the path nor graft a fragment.
      expect(junk.offProductUrl, isNotNull);
      final parsed = Uri.parse(junk.offProductUrl!);
      expect(parsed.host, 'world.openfoodfacts.org');
      expect(parsed.fragment, isEmpty);
      expect(parsed.query, isEmpty);
      expect(parsed.pathSegments, ['product', 'a/b?x=1#y']);
    });
  });

  group('FoodMeta.fromJson', () {
    test('parses the vintage triple and detects the empty answer', () {
      final meta = FoodMeta.fromJson({
        'import_batch': 'off-7ab18f2f-20261216',
        'product_count': 1204,
        'loaded_at': '2026-12-16T03:30:00',
      });
      expect(meta.importBatch, 'off-7ab18f2f-20261216');
      expect(meta.productCount, 1204);
      expect(meta.loadedAt, '2026-12-16T03:30:00');
      expect(meta.isEmpty, isFalse);
      expect(FoodMeta.fromJson({}).isEmpty, isTrue);
      expect(FoodMeta.fromJson({'product_count': 'x'}).isEmpty, isTrue);
    });
  });
}
