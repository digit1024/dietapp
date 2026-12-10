import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/domain/models/recipe_macros.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> fullRecipeJson() => {
  'id': 12,
  'name': 'Chicken rice bowl',
  'description': 'High protein',
  'servings': 3,
  'is_global': true,
  'ingredients': [
    {
      'id': 5,
      'food_id': 42,
      'food_description': 'Chicken breast',
      'grams': 150,
      'position': 0,
      'per_100g': {'calories': 165, 'protein': 31, 'carbs': 0, 'fat': 3.6},
      'macros': {'calories': 247.5, 'protein': 46.5, 'carbs': 0, 'fat': 5.4},
    },
    {
      'id': 6,
      'food_id': 43,
      'food_description': 'White rice',
      'grams': 200,
      'position': 1,
      'per_100g': {'calories': 130, 'protein': 2.7, 'carbs': 28, 'fat': 0.3},
      'macros': {'calories': 260, 'protein': 5.4, 'carbs': 56, 'fat': 0.6},
    },
  ],
  'totals': {'calories': 507.5, 'protein': 51.9, 'carbs': 56, 'fat': 6},
  'per_serving': {
    'calories': 169.17,
    'protein': 17.3,
    'carbs': 18.67,
    'fat': 2,
  },
  'created_at': '2026-12-01T09:00:00',
  'updated_at': '2026-12-02T10:30:00',
};

void main() {
  group('Recipe.fromJson', () {
    test('reads the snake_case wire shape, including nested macros', () {
      final recipe = Recipe.fromJson(fullRecipeJson());

      expect(recipe.id, 12);
      expect(recipe.name, 'Chicken rice bowl');
      expect(recipe.description, 'High protein');
      expect(recipe.servings, 3);
      expect(recipe.isGlobal, isTrue);
      expect(recipe.createdAt, '2026-12-01T09:00:00');
      expect(recipe.updatedAt, '2026-12-02T10:30:00');

      expect(recipe.ingredients, hasLength(2));
      final chicken = recipe.ingredients.first;
      expect(chicken.foodId, 42);
      expect(chicken.foodDescription, 'Chicken breast');
      expect(chicken.grams, 150);
      expect(chicken.position, 0);
      expect(chicken.per100g.calories, 165);
      expect(chicken.per100g.protein, 31);
      expect(chicken.per100g.carbs, 0);
      expect(chicken.per100g.fat, 3.6);
      expect(chicken.macros.calories, 247.5);
      expect(chicken.macros.fat, 5.4);

      expect(recipe.totals.calories, 507.5);
      expect(recipe.perServing.calories, 169.17);
      expect(recipe.perServing.protein, 17.3);
    });

    test('keeps a null description null and tolerates missing numerics', () {
      final recipe = Recipe.fromJson({
        'id': 3,
        'name': null,
        'description': null,
        'servings': null,
        'is_global': null,
        'ingredients': null,
        'totals': null,
        'per_serving': 'not-an-object',
      });

      expect(recipe.id, 3);
      expect(recipe.name, '');
      expect(recipe.description, isNull);
      expect(recipe.servings, 1); // safe default, never divides by zero
      expect(recipe.isGlobal, isFalse); // null bool degrades to false
      expect(recipe.ingredients, isEmpty);
      expect(recipe.totals.calories, 0);
      expect(recipe.perServing.fat, 0);
    });

    test('an empty body never throws', () {
      final recipe = Recipe.fromJson({});
      expect(recipe.id, 0);
      expect(recipe.name, '');
      expect(recipe.servings, 1);
      expect(recipe.ingredients, isEmpty);
    });

    test('an ingredient with missing macros degrades every number to 0', () {
      final recipe = Recipe.fromJson({
        'ingredients': [
          {'food_id': 7, 'grams': null, 'per_100g': null, 'macros': null},
        ],
      });
      final line = recipe.ingredients.single;
      expect(line.foodId, 7);
      expect(line.grams, 0);
      expect(line.per100g.calories, 0);
      expect(line.macros.calories, 0);
    });
  });

  group('RecipeMacros', () {
    test('parses and defensively defaults missing/null values to 0', () {
      const parsed = RecipeMacros(calories: 1, protein: 2, carbs: 3, fat: 4);
      expect(parsed.toJson(), {
        'calories': 1.0,
        'protein': 2.0,
        'carbs': 3.0,
        'fat': 4.0,
      });

      final empty = RecipeMacros.fromJson({});
      expect(empty.calories, 0);
      expect(empty.protein, 0);

      final nulls = RecipeMacros.fromJson({
        'calories': null,
        'protein': 'nope',
        'carbs': 5,
      });
      expect(nulls.calories, 0);
      expect(nulls.protein, 0);
      expect(nulls.carbs, 5);
    });

    test('sums and scales contributions', () {
      const a = RecipeMacros(calories: 100, protein: 10, carbs: 5, fat: 2);
      const b = RecipeMacros(calories: 200, protein: 20, carbs: 10, fat: 4);
      final total = a + b;
      expect(total.calories, 300);
      expect(total.protein, 30);

      final perServing = total.scaled(0.25);
      expect(perServing.calories, 75);
      expect(perServing.fat, 1.5);
    });
  });

  group('request payloads', () {
    Recipe draft() => Recipe(
      id: 0,
      name: 'Oats',
      description: null,
      servings: 4,
      ingredients: [
        const RecipeIngredient(foodId: 11, grams: 80),
        const RecipeIngredient(foodId: 12, grams: 20),
      ],
    );

    test('create emits snake_case food_id/grams and omits server fields', () {
      final body = draft().toCreateJson();
      expect(body['name'], 'Oats');
      expect(body['servings'], 4);
      expect(body.containsKey('description'), isFalse);
      expect(body['ingredients'], [
        {'food_id': 11, 'grams': 80.0},
        {'food_id': 12, 'grams': 20.0},
      ]);
      expect(body.containsKey('id'), isFalse);
      expect(body.containsKey('totals'), isFalse);
      expect(body.containsKey('created_at'), isFalse);
    });

    test('update always includes description so it can be cleared', () {
      final body = draft().toUpdateJson();
      expect(body.containsKey('description'), isTrue);
      expect(body['description'], isNull);
      expect(body['ingredients'], hasLength(2));
    });

    test('an ingredient encodes only food_id and grams', () {
      const ingredient = RecipeIngredient(
        foodId: 9,
        foodDescription: 'ignored',
        grams: 55,
        per100g: RecipeMacros(calories: 100),
        macros: RecipeMacros(calories: 55),
      );
      expect(ingredient.toJson(), {'food_id': 9, 'grams': 55.0});
    });

    test('the log request emits date/time/servings', () {
      final body = const RecipeLogRequest(
        date: '2026-12-10',
        time: '12:30',
        servings: 2,
      ).toJson();
      expect(body, {'date': '2026-12-10', 'time': '12:30', 'servings': 2.0});
    });
  });
}
