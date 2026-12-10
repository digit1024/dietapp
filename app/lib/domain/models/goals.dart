/// The daily targets — the `goals` section of GET/PUT
/// `/api/v1/me/settings` (server-owned since B3; `shared_preferences` is
/// only an offline read-through cache). The defaults mirror the server's
/// canonical defaults so a fresh device and a fresh account agree before the
/// first sync lands. The fiber/sugar goals the server also stores are not
/// surfaced in the UI yet and are deliberately not part of this model.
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

  /// The cache blob and the wire `goals` object share the same snake_case
  /// keys, so the same map serves both.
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
