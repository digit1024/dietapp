import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WeeklySummary.fromJson', () {
    test('reads the range, the days and the averages', () {
      final week = WeeklySummary.fromJson({
        'end_date': '2026-12-09',
        'days': 7,
        'summaries': [
          {
            'date': '2026-12-03',
            'meal_count': 2,
            'total_calories': 1900.5,
            'total_protein': 110,
            'total_carbs': 200,
            'total_fat': 60,
            'total_fiber': 22,
            'total_sugar': 55,
          },
          {
            'date': '2026-12-04',
            'meal_count': 0,
            'total_calories': 0,
            'total_protein': 0,
            'total_carbs': 0,
            'total_fat': 0,
            'total_fiber': 0,
            'total_sugar': 0,
          },
        ],
        'averages': {
          'calories': 271.5,
          'protein': 15.71,
          'carbs': 28.57,
          'fat': 8.57,
          'fiber': 3.14,
          'sugar': 7.86,
        },
      });

      expect(week.endDate, '2026-12-09');
      expect(week.days, 7);
      expect(week.summaries, hasLength(2));
      expect(week.summaries.first.date, '2026-12-03');
      expect(week.summaries.first.totalCalories, 1900.5);
      expect(week.summaries.first.totalFiber, 22.0);
      expect(week.summaries.first.totalSugar, 55.0);
      expect(week.summaries.last.mealCount, 0);
      expect(week.averageCalories, 271.5);
      expect(week.averages['fiber'], 3.14);
      expect(week.averages['sugar'], 7.86);
    });

    test('always exposes the six average keys, defaulting to zero', () {
      final week = WeeklySummary.fromJson({});
      expect(week.endDate, '');
      expect(week.days, 7);
      expect(week.summaries, isEmpty);
      expect(week.averages.keys, [
        'calories',
        'protein',
        'carbs',
        'fat',
        'fiber',
        'sugar',
      ]);
      expect(week.averages.values.every((value) => value == 0), isTrue);
      expect(week.averageCalories, 0);
    });

    test('survives a non-map averages value', () {
      final week = WeeklySummary.fromJson({'averages': 'none', 'days': 14});
      expect(week.days, 14);
      expect(week.averages['calories'], 0);
    });
  });
}
