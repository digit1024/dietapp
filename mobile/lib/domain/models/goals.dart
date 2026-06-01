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
  }) {
    return Goals(
      calorieGoal: calorieGoal ?? this.calorieGoal,
      proteinGoal: proteinGoal ?? this.proteinGoal,
      carbsGoal: carbsGoal ?? this.carbsGoal,
      fatGoal: fatGoal ?? this.fatGoal,
    );
  }

  Map<String, dynamic> toJson() => {
        'calorieGoal': calorieGoal,
        'proteinGoal': proteinGoal,
        'carbsGoal': carbsGoal,
        'fatGoal': fatGoal,
      };

  factory Goals.fromJson(Map<String, dynamic> json) {
    return Goals(
      calorieGoal: (json['calorieGoal'] as num?)?.toInt() ?? 2000,
      proteinGoal: (json['proteinGoal'] as num?)?.toDouble() ?? 150,
      carbsGoal: (json['carbsGoal'] as num?)?.toDouble() ?? 200,
      fatGoal: (json['fatGoal'] as num?)?.toDouble() ?? 65,
    );
  }
}
