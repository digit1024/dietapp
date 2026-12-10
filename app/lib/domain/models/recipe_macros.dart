/// Computed macros for a recipe, an ingredient line, or a recipe total.
///
/// `calories` is kcal; `protein`/`carbs`/`fat` are grams. The server computes
/// these from the linked foods (macros are never stored on the recipe); this
/// type also powers the client-side live preview, so it carries small helpers
/// for summing and scaling ingredient contributions. Parsing is defensive
/// (docs/STACK.md §4): a missing, null or wrong-typed number becomes 0, never
/// a thrown exception. Imports only `dart:`.
class RecipeMacros {
  const RecipeMacros({
    this.calories = 0,
    this.protein = 0,
    this.carbs = 0,
    this.fat = 0,
  });

  final double calories;
  final double protein;
  final double carbs;
  final double fat;

  /// An all-zero set, handy as an accumulator seed.
  static const zero = RecipeMacros();

  factory RecipeMacros.fromJson(Map<String, dynamic> j) => RecipeMacros(
    calories: _toDouble(j['calories']),
    protein: _toDouble(j['protein']),
    carbs: _toDouble(j['carbs']),
    fat: _toDouble(j['fat']),
  );

  /// Parses a nested macro object, degrading a non-object to [zero].
  static RecipeMacros fromJsonOrZero(Object? raw) => raw is Map
      ? RecipeMacros.fromJson(Map<String, dynamic>.from(raw))
      : RecipeMacros.zero;

  /// Element-wise sum, used to total the ingredient contributions.
  RecipeMacros operator +(RecipeMacros other) => RecipeMacros(
    calories: calories + other.calories,
    protein: protein + other.protein,
    carbs: carbs + other.carbs,
    fat: fat + other.fat,
  );

  /// Every macro multiplied by [factor] (e.g. `grams / 100` or `1 / servings`).
  RecipeMacros scaled(double factor) => RecipeMacros(
    calories: calories * factor,
    protein: protein * factor,
    carbs: carbs * factor,
    fat: fat * factor,
  );

  Map<String, dynamic> toJson() => {
    'calories': calories,
    'protein': protein,
    'carbs': carbs,
    'fat': fat,
  };
}

/// A JSON number (int or double), or 0 for a missing/null/wrong-typed value.
double _toDouble(Object? value) => value is num ? value.toDouble() : 0;
