import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/features/scan/widgets/review_logic.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ReviewQuantity', () {
    const options = [
      FoodPortionOption(key: '100g', grams: 100),
      FoodPortionOption(key: 'serving', label: '1 bowl', grams: 30),
      FoodPortionOption(key: 'package', label: '900 g', grams: null),
      FoodPortionOption(key: 'usda', grams: 227),
    ];

    test('chips render only entries with non-null grams', () {
      final keys = ReviewQuantity.renderableChips(options)
          .map((o) => o.key)
          .toList();
      expect(keys, ['100g', 'serving', 'usda']);
    });

    test('default is serving when present, else 100 g', () {
      final withServing = ReviewQuantity.initial(options);
      expect(withServing.activeKey, 'serving');
      expect(withServing.grams, 30);

      final noServing = ReviewQuantity.initial(const [
        FoodPortionOption(key: '100g', grams: 100),
        FoodPortionOption(key: 'package', grams: null), // ungrammed: skipped
      ]);
      expect(noServing.activeKey, isNull);
      expect(noServing.grams, ReviewQuantity.defaultGrams);
    });

    test('serving without grams never becomes the default weight', () {
      final q = ReviewQuantity.initial(const [
        FoodPortionOption(key: 'serving', grams: null),
      ]);
      expect(q.grams, ReviewQuantity.defaultGrams);
      expect(q.activeKey, isNull);
    });

    test('tapping a chip sets grams; typed grams must parse to a positive '
        'number or change nothing', () {
      const package = FoodPortionOption(key: 'package', grams: 900);
      var q = const ReviewQuantity();
      q = q.selected(package);
      expect(q.grams, 900);
      expect(q.activeKey, 'package');

      expect(q.typed('150').grams, 150);
      expect(q.typed(' 75 ').grams, 75);
      expect(q.typed('7,5').grams, 7.5); // comma decimal (pl locale typing)
      expect(q.typed('abc'), same(q)); // untouched, not zeroed
      expect(q.typed('0'), same(q));
      expect(q.typed('-5'), same(q));
    });
  });

  group('scaledMacros (N1: one shared implementation)', () {
    test('scales per-100g values by grams/100 and keeps missing null', () {
      const food = Food(
        id: 1,
        description: 'x',
        calories: 250,
        protein: 10,
        carbs: null, // not carried
        fat: 2,
      );
      final m = food.scaledMacros(900);
      expect(m.calories, 2250);
      expect(m.protein, 90);
      expect(m.carbs, isNull); // never a fake zero
      expect(m.fat, 18);
      expect(
        const Food(id: 1, description: 'x').scaledMacros(100).calories,
        isNull,
      );
    });

    test('the two logging-call shapes agree at identical total grams', () {
      // The review card picks grams directly; the food-search panel passes
      // portion.gramWeight * quantity. Both route through Food.scaledMacros,
      // so this parity is structural — this test pins the invariant the
      // call sites must keep (40 g x 2.5 == 100 g), not a private copy.
      const food = Food(
        id: 2,
        description: 'y',
        calories: 360,
        protein: 9,
        carbs: 66,
        fat: 6,
      );
      expect(food.scaledMacros(40 * 2.5), food.scaledMacros(100));
      expect(food.scaledMacros(0).calories, 0); // scales, does not null out
      expect(emptyScaledMacros.calories, isNull);
    });
  });

  group('NutriScoreView', () {
    test('every grade has a word AND a distinct icon — never colour-only', () {
      final views = [
        for (final g in ['a', 'b', 'c', 'd', 'e']) NutriScoreView.from(g)!,
      ];
      for (final v in views) {
        expect(v.word, isNotEmpty);
        expect(v.icon.codePoint, isNotNull);
      }
      final icons = views.map((v) => v.icon).toSet();
      expect(icons.length, 5); // all five shapes differ
      final letters = views.map((v) => v.grade).toList();
      expect(letters, ['A', 'B', 'C', 'D', 'E']);
    });

    test('null grade is no badge; unknown grade degrades to neutral text', () {
      expect(NutriScoreView.from(null), isNull);
      expect(NutriScoreView.from(''), isNull);
      final x = NutriScoreView.from('x')!;
      expect(x.isNeutral, isTrue);
      expect(x.word, 'Not rated');
    });
  });

  group('novaInfo', () {
    test('the four groups map to neutral facts; unknown/absent -> nothing', () {
      expect(novaInfo(1)!.label, 'NOVA 1');
      expect(novaInfo(4)!.explanation, contains('Ultra-processed'));
      expect(novaInfo(null), isNull);
      expect(novaInfo(9), isNull);
    });
  });

  group('languageFallback', () {
    test('the chip appears only when the row language differs from the '
        'user language', () {
      expect(languageFallback('de', 'en')!.label, 'shown in Deutsch');
      expect(languageFallback('en', 'en'), isNull);
      expect(languageFallback('pl', 'pl'), isNull);
      // OFF's unknown-language placeholder never claims a locale.
      expect(languageFallback('xx', 'en'), isNull);
      expect(languageFallback(null, 'en'), isNull);
      // Unknown language codes are not asserted as facts either.
      expect(languageFallback('zz', 'en'), isNull);
    });

    test('a missing user preference behaves as en', () {
      expect(languageFallback('de', null)!.code, 'de');
    });
  });
}
