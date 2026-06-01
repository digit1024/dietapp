import 'meal.dart';

class DailySummary {
  DailySummary({
    required this.date,
    required this.totalCalories,
    required this.totalProtein,
    required this.totalCarbs,
    required this.totalFat,
    required this.mealCount,
    required this.meals,
  });

  final String date;
  final int totalCalories;
  final double totalProtein;
  final double totalCarbs;
  final double totalFat;
  final int mealCount;
  final List<Meal> meals;

  factory DailySummary.fromJson(Map<String, dynamic> json) {
    final mealsJson = json['meals'] as List<dynamic>? ?? [];
    return DailySummary(
      date: json['date'] as String,
      totalCalories: (json['totalCalories'] as num?)?.toInt() ?? 0,
      totalProtein: (json['totalProtein'] as num?)?.toDouble() ?? 0,
      totalCarbs: (json['totalCarbs'] as num?)?.toDouble() ?? 0,
      totalFat: (json['totalFat'] as num?)?.toDouble() ?? 0,
      mealCount: (json['mealCount'] as num?)?.toInt() ?? 0,
      meals: mealsJson
          .map((e) => Meal.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, List<Meal>> mealsByType() {
    const order = ['breakfast', 'lunch', 'snack', 'dinner', 'other'];
    final grouped = <String, List<Meal>>{};
    for (final meal in meals) {
      final type = meal.mealType ?? 'other';
      grouped.putIfAbsent(type, () => []).add(meal);
    }
    final sorted = <String, List<Meal>>{};
    for (final type in order) {
      if (grouped.containsKey(type)) sorted[type] = grouped[type]!;
    }
    for (final entry in grouped.entries) {
      sorted.putIfAbsent(entry.key, () => entry.value);
    }
    return sorted;
  }
}
