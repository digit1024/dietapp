/// A logged meal, mirroring the `meals` row plus the server-derived
/// `meal_type` (docs/STACK.md §6: derived from `time`, never persisted).
class Meal {
  const Meal({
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
    this.fiber,
    this.sugar,
    this.notes,
    this.mealType,
    this.createdAt,
  });

  final int id;

  /// `YYYY-MM-DD`.
  final String date;

  /// `HH:MM` — the API rejects seconds.
  final String time;

  final String mealName;
  final double quantity;
  final String unit;
  final double calories;

  /// Genuinely optional on the wire, so they stay nullable here.
  final double? protein;
  final double? carbs;
  final double? fat;
  final double? fiber;
  final double? sugar;
  final String? notes;

  /// `breakfast` | `lunch` | `snack` | `dinner` | `other`, computed by the
  /// server from [time]. Null only if the server omits it.
  final String? mealType;

  final String? createdAt;

  /// Suggested `HH:MM` per meal type, used to prefill a form when the user
  /// picks a type. Each value sits inside the band the server derives that
  /// type from, so the saved meal comes back with the type the user chose.
  /// This is a *suggestion* map: only the server maps a time to a type.
  static const defaultTimeForType = {
    'breakfast': '08:00',
    'lunch': '12:30',
    'snack': '15:30',
    'dinner': '19:00',
    'other': '21:30',
  };

  factory Meal.fromJson(Map<String, dynamic> j) {
    final rawTime = j['time']?.toString() ?? '';
    return Meal(
      id: (j['id'] as num?)?.toInt() ?? 0,
      date: j['date']?.toString() ?? '',
      // Legacy rows may carry HH:MM:SS; only HH:MM is accepted back.
      time: rawTime.length > 5 ? rawTime.substring(0, 5) : rawTime,
      mealName: j['meal_name']?.toString() ?? '',
      quantity: (j['quantity'] as num?)?.toDouble() ?? 0,
      unit: j['unit']?.toString() ?? '',
      calories: (j['calories'] as num?)?.toDouble() ?? 0,
      protein: (j['protein'] as num?)?.toDouble(),
      carbs: (j['carbs'] as num?)?.toDouble(),
      fat: (j['fat'] as num?)?.toDouble(),
      fiber: (j['fiber'] as num?)?.toDouble(),
      sugar: (j['sugar'] as num?)?.toDouble(),
      notes: j['notes']?.toString(),
      mealType: j['meal_type']?.toString(),
      createdAt: j['created_at']?.toString(),
    );
  }

  Meal copyWith({
    int? id,
    String? date,
    String? time,
    String? mealName,
    double? quantity,
    String? unit,
    double? calories,
    double? protein,
    double? carbs,
    double? fat,
    double? fiber,
    double? sugar,
    String? notes,
    String? mealType,
  }) => Meal(
    id: id ?? this.id,
    date: date ?? this.date,
    time: time ?? this.time,
    mealName: mealName ?? this.mealName,
    quantity: quantity ?? this.quantity,
    unit: unit ?? this.unit,
    calories: calories ?? this.calories,
    protein: protein ?? this.protein,
    carbs: carbs ?? this.carbs,
    fat: fat ?? this.fat,
    fiber: fiber ?? this.fiber,
    sugar: sugar ?? this.sugar,
    notes: notes ?? this.notes,
    mealType: mealType ?? this.mealType,
    createdAt: createdAt,
  );

  /// POST /api/v1/meals body. `meal_name` is the canonical key; the server
  /// still accepts the legacy `mealName` alias but new clients must not send it.
  Map<String, dynamic> toCreateJson() => {
    'date': date,
    'time': time,
    'meal_name': mealName,
    'quantity': quantity,
    'unit': unit,
    'calories': calories,
    if (protein != null) 'protein': protein,
    if (carbs != null) 'carbs': carbs,
    if (fat != null) 'fat': fat,
    if (fiber != null) 'fiber': fiber,
    if (sugar != null) 'sugar': sugar,
    if (notes != null) 'notes': notes,
  };

  /// PUT /api/v1/meals/{id} body. Nullable columns are always sent so a value
  /// can be cleared; the server rejects an explicit null only for columns that
  /// are NOT NULL.
  Map<String, dynamic> toUpdateJson() => {
    ...toCreateJson(),
    'protein': protein,
    'carbs': carbs,
    'fat': fat,
    'fiber': fiber,
    'sugar': sugar,
    'notes': notes,
  };
}
