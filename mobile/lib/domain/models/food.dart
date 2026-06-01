import 'dart:convert';

class FoodSearchItem {
  FoodSearchItem({
    required this.id,
    required this.description,
    this.calories,
    this.protein,
    this.carbs,
    this.fat,
    this.foodCategory,
  });

  final int id;
  final String description;
  final double? calories;
  final double? protein;
  final double? carbs;
  final double? fat;
  final String? foodCategory;

  factory FoodSearchItem.fromJson(Map<String, dynamic> json) {
    return FoodSearchItem(
      id: json['id'] as int,
      description: json['description'] as String,
      calories: (json['calories'] as num?)?.toDouble(),
      protein: (json['protein'] as num?)?.toDouble(),
      carbs: (json['carbs'] as num?)?.toDouble(),
      fat: (json['fat'] as num?)?.toDouble(),
      foodCategory: json['foodCategory'] as String?,
    );
  }
}

class FoodPortion {
  FoodPortion({
    required this.id,
    required this.amount,
    required this.gramWeight,
    this.modifier,
  });

  final int? id;
  final double amount;
  final double gramWeight;
  final String? modifier;

  factory FoodPortion.fromJson(Map<String, dynamic> json) {
    final measureUnit = json['measureUnit'];
    String? modifier;
    if (measureUnit is Map<String, dynamic>) {
      modifier = measureUnit['abbreviation'] as String? ??
          measureUnit['name'] as String?;
    } else if (measureUnit is String) {
      modifier = measureUnit;
    }
    modifier ??= json['modifier'] as String?;
    if (modifier != null && modifier.isEmpty) modifier = null;

    return FoodPortion(
      id: json['id'] as int?,
      amount: (json['amount'] as num?)?.toDouble() ??
          (json['value'] as num?)?.toDouble() ??
          1,
      gramWeight: (json['gramWeight'] as num?)?.toDouble() ?? 100,
      modifier: modifier,
    );
  }

  String get label {
    if (modifier != null && modifier!.isNotEmpty) {
      return '$amount $modifier (${gramWeight.toStringAsFixed(0)}g)';
    }
    return '${gramWeight.toStringAsFixed(0)}g';
  }
}

class FoodDetail {
  FoodDetail({
    required this.id,
    required this.description,
    this.calories,
    this.protein,
    this.carbs,
    this.fat,
    this.portions = const [],
  });

  final int id;
  final String description;
  final double? calories;
  final double? protein;
  final double? carbs;
  final double? fat;
  final List<FoodPortion> portions;

  factory FoodDetail.fromJson(Map<String, dynamic> json) {
    return FoodDetail(
      id: json['id'] as int,
      description: json['description'] as String,
      calories: (json['calories'] as num?)?.toDouble(),
      protein: (json['protein'] as num?)?.toDouble(),
      carbs: (json['carbs'] as num?)?.toDouble(),
      fat: (json['fat'] as num?)?.toDouble(),
      portions: _parsePortions(json['portions'] ?? json['foodPortions']),
    );
  }

  static List<FoodPortion> _parsePortions(dynamic raw) {
    if (raw == null) return [];

    dynamic decoded = raw;
    if (decoded is String) {
      decoded = jsonDecode(decoded);
      if (decoded is String) {
        decoded = jsonDecode(decoded);
      }
    }
    if (decoded is! List) return [];

    return decoded
        .whereType<Map>()
        .map((e) => FoodPortion.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }
}
