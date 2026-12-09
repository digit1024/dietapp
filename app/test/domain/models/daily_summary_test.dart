import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> meal(String name, String time, {String? type}) => {
  'id': name.hashCode,
  'date': '2026-12-09',
  'time': time,
  'meal_name': name,
  'quantity': 1,
  'unit': 'serving',
  'calories': 100,
  'meal_type': ?type,
};

void main() {
  group('DailySummary.fromJson', () {
    test('reads every total, including the new fiber and sugar', () {
      final summary = DailySummary.fromJson({
        'date': '2026-12-09',
        'meal_count': 3,
        'total_calories': 1850.0,
        'total_protein': 120.5,
        'total_carbs': 210,
        'total_fat': 58.25,
        'total_fiber': 24.75,
        'total_sugar': 61.5,
        'meals': [meal('Oats', '08:00', type: 'breakfast')],
      });

      expect(summary.date, '2026-12-09');
      expect(summary.mealCount, 3);
      expect(summary.totalCalories, 1850.0);
      expect(summary.totalProtein, 120.5);
      expect(summary.totalCarbs, 210.0);
      expect(summary.totalFat, 58.25);
      expect(summary.totalFiber, 24.75);
      expect(summary.totalSugar, 61.5);
      expect(summary.meals.single.mealName, 'Oats');
    });

    test('survives an empty body', () {
      final summary = DailySummary.fromJson({});
      expect(summary.date, '');
      expect(summary.mealCount, 0);
      expect(summary.totalCalories, 0);
      expect(summary.totalFiber, 0);
      expect(summary.totalSugar, 0);
      expect(summary.meals, isEmpty);
      expect(summary.mealsByType(), isEmpty);
    });

    test('ignores non-object entries in the meals list', () {
      final summary = DailySummary.fromJson({
        'meals': [meal('Oats', '08:00'), 'junk', 42, null],
      });
      expect(summary.meals.map((m) => m.mealName), ['Oats']);
    });
  });

  group('DailySummary.mealsByType', () {
    test('groups by the server-provided meal_type in canonical order', () {
      final summary = DailySummary.fromJson({
        'meals': [
          meal('Steak', '19:30', type: 'dinner'),
          meal('Oats', '08:00', type: 'breakfast'),
          meal('Wrap', '12:15', type: 'lunch'),
          meal('Apple', '15:00', type: 'snack'),
          meal('Tea', '22:00', type: 'other'),
          meal('Eggs', '09:00', type: 'breakfast'),
        ],
      });

      final grouped = summary.mealsByType();
      expect(grouped.keys, ['breakfast', 'lunch', 'snack', 'dinner', 'other']);
      expect(grouped['breakfast']!.map((m) => m.mealName), ['Oats', 'Eggs']);
      expect(grouped['dinner']!.single.mealName, 'Steak');
    });

    test('treats a missing meal_type as other', () {
      final summary = DailySummary.fromJson({
        'meals': [meal('Mystery', '12:00')],
      });
      expect(summary.mealsByType().keys, ['other']);
    });

    test('keeps an unknown type last instead of dropping it', () {
      final summary = DailySummary.fromJson({
        'meals': [
          meal('Late night', '01:00', type: 'midnight'),
          meal('Oats', '08:00', type: 'breakfast'),
        ],
      });
      expect(summary.mealsByType().keys, ['breakfast', 'midnight']);
    });
  });
}
