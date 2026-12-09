import 'meal.dart';

/// One day of meals plus its totals, as returned by
/// `GET /api/v1/meals/summary/{date}`.
class DailySummary {
  const DailySummary({
    required this.date,
    required this.mealCount,
    required this.totalCalories,
    required this.totalProtein,
    required this.totalCarbs,
    required this.totalFat,
    required this.totalFiber,
    required this.totalSugar,
    required this.meals,
  });

  /// Meal types in the order the UI lists them. `meal_type` is derived from
  /// `time` by the server (docs/STACK.md §6) — the client never recomputes it.
  static const mealTypeOrder = [
    'breakfast',
    'lunch',
    'snack',
    'dinner',
    'other',
  ];

  final String date;
  final int mealCount;
  final double totalCalories;
  final double totalProtein;
  final double totalCarbs;
  final double totalFat;
  final double totalFiber;
  final double totalSugar;
  final List<Meal> meals;

  factory DailySummary.fromJson(Map<String, dynamic> j) => DailySummary(
    date: j['date']?.toString() ?? '',
    mealCount: (j['meal_count'] as num?)?.toInt() ?? 0,
    totalCalories: (j['total_calories'] as num?)?.toDouble() ?? 0,
    totalProtein: (j['total_protein'] as num?)?.toDouble() ?? 0,
    totalCarbs: (j['total_carbs'] as num?)?.toDouble() ?? 0,
    totalFat: (j['total_fat'] as num?)?.toDouble() ?? 0,
    totalFiber: (j['total_fiber'] as num?)?.toDouble() ?? 0,
    totalSugar: (j['total_sugar'] as num?)?.toDouble() ?? 0,
    meals: ((j['meals'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Meal.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
  );

  /// Meals grouped by the server-provided `meal_type`, ordered
  /// breakfast → lunch → snack → dinner → other. An unknown type is kept and
  /// sorted last rather than dropped.
  Map<String, List<Meal>> mealsByType() {
    final grouped = <String, List<Meal>>{};
    for (final meal in meals) {
      grouped.putIfAbsent(meal.mealType ?? 'other', () => []).add(meal);
    }
    final ordered = <String, List<Meal>>{};
    for (final type in mealTypeOrder) {
      final bucket = grouped.remove(type);
      if (bucket != null) ordered[type] = bucket;
    }
    ordered.addAll(grouped);
    return ordered;
  }
}
