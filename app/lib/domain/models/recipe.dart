import 'recipe_macros.dart';

/// A reusable meal template: a named set of ingredients whose macros are
/// computed from the linked foods and scale with the grams.
///
/// Mirrors the `Recipe` wire shape of `/api/v1/templates` (docs/STACK.md §4):
/// `{id, name, description, servings, is_global, ingredients, totals,
/// per_serving, created_at, updated_at}`. It is deliberately distinct from a
/// diary [Meal]; a recipe is only ever a template until it is logged.
///
/// Parsing is defensive — `fromJson` never throws — and imports only `dart:`.
class Recipe {
  const Recipe({
    required this.id,
    required this.name,
    this.description,
    required this.servings,
    this.isGlobal = false,
    this.ingredients = const [],
    this.totals = RecipeMacros.zero,
    this.perServing = RecipeMacros.zero,
    this.createdAt,
    this.updatedAt,
  });

  final int id;
  final String name;

  /// Genuinely optional on the wire → nullable, not `''`.
  final String? description;

  /// A positive serving count the totals are divided by (server default 1).
  final double servings;

  /// True for a shared library recipe (no owner). Read-only for a normal user;
  /// it can be logged but not edited or deleted through `/recipes`.
  final bool isGlobal;

  final List<RecipeIngredient> ingredients;
  final RecipeMacros totals;
  final RecipeMacros perServing;
  final String? createdAt;
  final String? updatedAt;

  factory Recipe.fromJson(Map<String, dynamic> j) => Recipe(
    id: _toInt(j['id']),
    name: j['name']?.toString() ?? '',
    description: j['description']?.toString(),
    servings: _toDouble(j['servings'], fallback: 1),
    isGlobal: j['is_global'] == true,
    ingredients: ((j['ingredients'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => RecipeIngredient.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    totals: RecipeMacros.fromJsonOrZero(j['totals']),
    perServing: RecipeMacros.fromJsonOrZero(j['per_serving']),
    createdAt: j['created_at']?.toString(),
    updatedAt: j['updated_at']?.toString(),
  );

  /// POST /api/v1/templates body. The server assigns ids/positions/macros, so
  /// only the editable fields are sent. `description` is omitted when absent.
  Map<String, dynamic> toCreateJson() => {
    'name': name,
    if (description != null) 'description': description,
    'servings': servings,
    'ingredients': [for (final ingredient in ingredients) ingredient.toJson()],
  };

  /// PUT /api/v1/templates/{id} body. `description` is always included so an
  /// explicit null can clear it; `ingredients` replaces the whole list.
  Map<String, dynamic> toUpdateJson() => {
    'name': name,
    'description': description,
    'servings': servings,
    'ingredients': [for (final ingredient in ingredients) ingredient.toJson()],
  };
}

/// One ingredient line of a [Recipe].
///
/// Carries the food's [`per100g`] macros and this line's [`macros`]
/// contribution so an editor can render macros without a second food lookup.
/// Only `food_id` and `grams` are ever posted back.
class RecipeIngredient {
  const RecipeIngredient({
    this.id = 0,
    required this.foodId,
    this.foodDescription = '',
    required this.grams,
    this.position = 0,
    this.per100g = RecipeMacros.zero,
    this.macros = RecipeMacros.zero,
  });

  final int id;
  final int foodId;
  final String foodDescription;
  final double grams;
  final int position;
  final RecipeMacros per100g;
  final RecipeMacros macros;

  factory RecipeIngredient.fromJson(Map<String, dynamic> j) => RecipeIngredient(
    id: _toInt(j['id']),
    foodId: _toInt(j['food_id']),
    foodDescription: j['food_description']?.toString() ?? '',
    grams: _toDouble(j['grams']),
    position: _toInt(j['position']),
    per100g: RecipeMacros.fromJsonOrZero(j['per_100g']),
    macros: RecipeMacros.fromJsonOrZero(j['macros']),
  );

  /// POST/PUT ingredient body: the food reference and the grams only.
  Map<String, dynamic> toJson() => {'food_id': foodId, 'grams': grams};
}

/// POST /api/v1/templates/{id}/log body: which day/time to log and how many
/// servings to snapshot into the diary.
class RecipeLogRequest {
  const RecipeLogRequest({
    required this.date,
    required this.time,
    required this.servings,
  });

  /// `YYYY-MM-DD`.
  final String date;

  /// `HH:MM`.
  final String time;
  final double servings;

  Map<String, dynamic> toJson() => {
    'date': date,
    'time': time,
    'servings': servings,
  };
}

/// A JSON integer, or 0 for a missing/null/wrong-typed value.
int _toInt(Object? value) => value is num ? value.toInt() : 0;

/// A JSON number, or [fallback] for a missing/null/wrong-typed value.
double _toDouble(Object? value, {double fallback = 0}) =>
    value is num ? value.toDouble() : fallback;
