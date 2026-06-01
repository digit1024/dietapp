class Meal {
  Meal({
    required this.id,
    required this.date,
    required this.time,
    required this.mealName,
    required this.quantity,
    required this.unit,
    required this.calories,
    this.protein,
    this.carbs,
    this.fat,
    this.mealType,
    this.notes,
  });

  final int id;
  final String date;
  final String time;
  final String mealName;
  final double quantity;
  final String unit;
  final int calories;
  final double? protein;
  final double? carbs;
  final double? fat;
  final String? mealType;
  final String? notes;

  factory Meal.fromJson(Map<String, dynamic> json) {
    return Meal(
      id: json['id'] as int,
      date: json['date'] as String,
      time: (json['time'] as String).substring(0, 5),
      mealName: json['mealName'] as String,
      quantity: (json['quantity'] as num).toDouble(),
      unit: json['unit'] as String,
      calories: json['calories'] as int,
      protein: (json['protein'] as num?)?.toDouble(),
      carbs: (json['carbs'] as num?)?.toDouble(),
      fat: (json['fat'] as num?)?.toDouble(),
      mealType: json['mealType'] as String?,
      notes: json['notes'] as String?,
    );
  }

  Map<String, dynamic> toCreateJson() => {
        'date': date,
        'time': time,
        'mealName': mealName,
        'quantity': quantity,
        'unit': unit,
        'calories': calories,
        if (protein != null) 'protein': protein,
        if (carbs != null) 'carbs': carbs,
        if (fat != null) 'fat': fat,
        if (notes != null) 'notes': notes,
      };
}
