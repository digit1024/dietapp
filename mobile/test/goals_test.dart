import 'package:dietapp_mobile/domain/models/goals.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Goals round-trip JSON', () {
    const goals = Goals(calorieGoal: 1800, proteinGoal: 120);
    final restored = Goals.fromJson(goals.toJson());
    expect(restored.calorieGoal, 1800);
    expect(restored.proteinGoal, 120);
  });
}
