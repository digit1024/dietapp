import 'package:dietapp/domain/models/goals.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Goals', () {
    test('defaults to 2000 kcal / 150 P / 200 C / 65 F', () {
      const goals = Goals();
      expect(goals.calorieGoal, 2000);
      expect(goals.proteinGoal, 150);
      expect(goals.carbsGoal, 200);
      expect(goals.fatGoal, 65);
    });

    test('round-trips through JSON', () {
      const goals = Goals(calorieGoal: 1800, proteinGoal: 120, carbsGoal: 90.5);
      final restored = Goals.fromJson(goals.toJson());
      expect(restored.calorieGoal, 1800);
      expect(restored.proteinGoal, 120);
      expect(restored.carbsGoal, 90.5);
      expect(restored.fatGoal, 65);
    });

    test('emits snake_case keys', () {
      expect(const Goals().toJson().keys, [
        'calorie_goal',
        'protein_goal',
        'carbs_goal',
        'fat_goal',
      ]);
    });

    test(
      'survives a missing key, a null and an int where a double is wanted',
      () {
        final goals = Goals.fromJson({
          'calorie_goal': null,
          'protein_goal': 90, // int on the wire, double in Dart
        });
        expect(goals.calorieGoal, 2000);
        expect(goals.proteinGoal, 90.0);
        expect(goals.carbsGoal, 200);
        expect(goals.fatGoal, 65);
      },
    );

    test('copyWith keeps the untouched targets', () {
      const goals = Goals();
      final updated = goals.copyWith(calorieGoal: 2400);
      expect(updated.calorieGoal, 2400);
      expect(updated.proteinGoal, goals.proteinGoal);
    });
  });
}
