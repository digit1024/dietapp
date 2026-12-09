/// Local daily targets. Never sent to the server — persisted in
/// `shared_preferences` under `AppConfig.kGoals`.
class Goals {
  const Goals({
    this.calorieGoal = 2000,
    this.proteinGoal = 150,
    this.carbsGoal = 200,
    this.fatGoal = 65,
  });

  final int calorieGoal;
  final double proteinGoal;
  final double carbsGoal;
  final double fatGoal;

  Goals copyWith({
    int? calorieGoal,
    double? proteinGoal,
    double? carbsGoal,
    double? fatGoal,
  }) => Goals(
    calorieGoal: calorieGoal ?? this.calorieGoal,
    proteinGoal: proteinGoal ?? this.proteinGoal,
    carbsGoal: carbsGoal ?? this.carbsGoal,
    fatGoal: fatGoal ?? this.fatGoal,
  );

  /// The local blob follows the same snake_case convention as the wire format.
  Map<String, dynamic> toJson() => {
    'calorie_goal': calorieGoal,
    'protein_goal': proteinGoal,
    'carbs_goal': carbsGoal,
    'fat_goal': fatGoal,
  };

  factory Goals.fromJson(Map<String, dynamic> j) => Goals(
    calorieGoal: (j['calorie_goal'] as num?)?.toInt() ?? 2000,
    proteinGoal: (j['protein_goal'] as num?)?.toDouble() ?? 150,
    carbsGoal: (j['carbs_goal'] as num?)?.toDouble() ?? 200,
    fatGoal: (j['fat_goal'] as num?)?.toDouble() ?? 65,
  );
}
