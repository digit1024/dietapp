/// One day inside a [WeeklySummary], as returned by
/// `GET /api/v1/meals/summary/weekly`.
class DaySummary {
  const DaySummary({
    required this.date,
    required this.mealCount,
    required this.totalCalories,
    required this.totalProtein,
    required this.totalCarbs,
    required this.totalFat,
    required this.totalFiber,
    required this.totalSugar,
  });

  final String date;
  final int mealCount;
  final double totalCalories;
  final double totalProtein;
  final double totalCarbs;
  final double totalFat;
  final double totalFiber;
  final double totalSugar;

  factory DaySummary.fromJson(Map<String, dynamic> j) => DaySummary(
    date: j['date']?.toString() ?? '',
    mealCount: (j['meal_count'] as num?)?.toInt() ?? 0,
    totalCalories: (j['total_calories'] as num?)?.toDouble() ?? 0,
    totalProtein: (j['total_protein'] as num?)?.toDouble() ?? 0,
    totalCarbs: (j['total_carbs'] as num?)?.toDouble() ?? 0,
    totalFat: (j['total_fat'] as num?)?.toDouble() ?? 0,
    totalFiber: (j['total_fiber'] as num?)?.toDouble() ?? 0,
    totalSugar: (j['total_sugar'] as num?)?.toDouble() ?? 0,
  );
}

/// The `days` ending on [endDate], plus their per-nutrient averages. Days with
/// no meals are present with zeroed totals — the server fills the range.
class WeeklySummary {
  const WeeklySummary({
    required this.endDate,
    required this.days,
    required this.summaries,
    required this.averages,
  });

  final String endDate;
  final int days;
  final List<DaySummary> summaries;

  /// Keys are bare nutrient names (`calories`, `protein`, …), not `total_*`.
  final Map<String, double> averages;

  static const _averageKeys = [
    'calories',
    'protein',
    'carbs',
    'fat',
    'fiber',
    'sugar',
  ];

  factory WeeklySummary.fromJson(Map<String, dynamic> j) {
    final rawAverages = j['averages'];
    final averages = rawAverages is Map ? rawAverages : const {};
    return WeeklySummary(
      endDate: j['end_date']?.toString() ?? '',
      days: (j['days'] as num?)?.toInt() ?? 7,
      summaries: ((j['summaries'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => DaySummary.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      averages: {
        for (final key in _averageKeys)
          key: (averages[key] as num?)?.toDouble() ?? 0,
      },
    );
  }

  double get averageCalories => averages['calories'] ?? 0;
}
