class DaySummary {
  DaySummary({
    required this.date,
    required this.totalCalories,
    required this.totalProtein,
    required this.totalCarbs,
    required this.totalFat,
    required this.mealCount,
  });

  final String date;
  final int totalCalories;
  final double totalProtein;
  final double totalCarbs;
  final double totalFat;
  final int mealCount;

  factory DaySummary.fromJson(Map<String, dynamic> json) {
    return DaySummary(
      date: json['date'] as String,
      totalCalories: (json['totalCalories'] as num?)?.toInt() ?? 0,
      totalProtein: (json['totalProtein'] as num?)?.toDouble() ?? 0,
      totalCarbs: (json['totalCarbs'] as num?)?.toDouble() ?? 0,
      totalFat: (json['totalFat'] as num?)?.toDouble() ?? 0,
      mealCount: (json['mealCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class WeeklySummary {
  WeeklySummary({
    required this.endDate,
    required this.days,
    required this.summaries,
    required this.averages,
  });

  final String endDate;
  final int days;
  final List<DaySummary> summaries;
  final Map<String, double> averages;

  factory WeeklySummary.fromJson(Map<String, dynamic> json) {
    final summariesJson = json['summaries'] as List<dynamic>? ?? [];
    final avg = json['averages'] as Map<String, dynamic>? ?? {};
    return WeeklySummary(
      endDate: json['endDate'] as String,
      days: (json['days'] as num?)?.toInt() ?? 7,
      summaries: summariesJson
          .map((e) => DaySummary.fromJson(e as Map<String, dynamic>))
          .toList(),
      averages: {
        'calories': (avg['calories'] as num?)?.toDouble() ?? 0,
        'protein': (avg['protein'] as num?)?.toDouble() ?? 0,
        'carbs': (avg['carbs'] as num?)?.toDouble() ?? 0,
        'fat': (avg['fat'] as num?)?.toDouble() ?? 0,
      },
    );
  }
}
