import 'dart:convert';

/// One row of the food table, as returned by `GET /api/v1/foods/search` and
/// `GET /api/v1/foods/{id}`.
///
/// Both endpoints return the same object; search just omits the large
/// `all_nutrients` blob unless `includeNutrients=true` is passed.
/// [FoodSearchItem] and [FoodDetail] are aliases that let a call site say which
/// projection it is holding without duplicating the parsing.
class Food {
  const Food({
    required this.id,
    required this.description,
    this.fdcId,
    this.ndbNumber,
    this.foodClass,
    this.foodCategory,
    this.scientificName,
    this.calories,
    this.protein,
    this.carbs,
    this.fat,
    this.dataType,
    this.publicationDate,
    this.isHistoricalReference = false,
    this.portions = const [],
    this.allNutrients = const [],
    this.nutrientConversionFactors = const {},
  });

  final int id;
  final String description;
  final int? fdcId;
  final String? ndbNumber;
  final String? foodClass;
  final String? foodCategory;
  final String? scientificName;

  /// Per 100 g, as imported from Food Data Central. Nullable: legacy rows may
  /// not have every macro.
  final double? calories;
  final double? protein;
  final double? carbs;
  final double? fat;

  final String? dataType;
  final String? publicationDate;
  final bool isHistoricalReference;

  final List<FoodPortion> portions;
  final List<Map<String, dynamic>> allNutrients;
  final Map<String, dynamic> nutrientConversionFactors;

  factory Food.fromJson(Map<String, dynamic> j) => Food(
    id: (j['id'] as num?)?.toInt() ?? 0,
    description: j['description']?.toString() ?? '',
    fdcId: (j['fdc_id'] as num?)?.toInt(),
    ndbNumber: j['ndb_number']?.toString(),
    foodClass: j['food_class']?.toString(),
    foodCategory: j['food_category']?.toString(),
    scientificName: j['scientific_name']?.toString(),
    calories: (j['calories'] as num?)?.toDouble(),
    protein: (j['protein'] as num?)?.toDouble(),
    carbs: (j['carbs'] as num?)?.toDouble(),
    fat: (j['fat'] as num?)?.toDouble(),
    dataType: j['data_type']?.toString(),
    publicationDate: j['publication_date']?.toString(),
    // A real JSON bool — the server casts the INTEGER column.
    isHistoricalReference: j['is_historical_reference'] == true,
    portions: _decodeList(j['food_portions'])
        .map((e) => FoodPortion.fromJson(e))
        .toList(),
    allNutrients: _decodeList(j['all_nutrients']),
    nutrientConversionFactors: _decodeMap(j['nutrient_conversion_factors']),
  );

  String get subtitle {
    final kcal = calories;
    if (kcal != null) return '${kcal.round()} kcal / 100g';
    return foodCategory ?? '';
  }
}

/// The search projection of a [Food] (no `all_nutrients` unless asked for).
typedef FoodSearchItem = Food;

/// The full projection of a [Food], used once an item is picked for logging.
typedef FoodDetail = Food;

/// One portion option of a food.
///
/// Portions are stored as a raw USDA JSON blob: the server decodes the column
/// but does **not** rewrite its keys, so they stay camelCase (`gramWeight`,
/// `measureUnit`) even though every top-level response key is snake_case.
class FoodPortion {
  const FoodPortion({
    required this.amount,
    required this.gramWeight,
    this.id,
    this.modifier,
  });

  final int? id;
  final double amount;
  final double gramWeight;
  final String? modifier;

  factory FoodPortion.fromJson(Map<String, dynamic> j) {
    // `measureUnit` is an object in Foundation data and a plain string in some
    // Survey rows; fall back to the portion's own `modifier`.
    String? modifier;
    final measureUnit = j['measureUnit'] ?? j['measure_unit'];
    if (measureUnit is Map) {
      modifier =
          measureUnit['abbreviation']?.toString() ??
          measureUnit['name']?.toString();
    } else if (measureUnit is String) {
      modifier = measureUnit;
    }
    modifier ??= j['modifier']?.toString() ?? j['portionDescription']?.toString();
    if (modifier != null && modifier.trim().isEmpty) modifier = null;

    return FoodPortion(
      id: (j['id'] as num?)?.toInt(),
      amount:
          (j['amount'] as num?)?.toDouble() ??
          (j['value'] as num?)?.toDouble() ??
          1,
      gramWeight:
          (j['gramWeight'] as num?)?.toDouble() ??
          (j['gram_weight'] as num?)?.toDouble() ??
          100,
      modifier: modifier,
    );
  }

  /// `1 cup (91g)`, or `100g` when the row carries no modifier.
  String get label {
    final grams = '${gramWeight.toStringAsFixed(0)}g';
    final modifier = this.modifier;
    if (modifier == null) return grams;
    final amount = this.amount;
    final quantity = amount == amount.roundToDouble()
        ? amount.toInt().toString()
        : amount.toString();
    return '$quantity $modifier ($grams)';
  }
}

/// JSON columns arrive already decoded by the server, but legacy rows were
/// double-stringified on import, so a value may still be a JSON string.
/// Decoding is best-effort and never throws: a malformed row yields nothing.
List<Map<String, dynamic>> _decodeList(dynamic raw) {
  final decoded = _decode(raw);
  if (decoded is! List) return const [];
  return decoded
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
}

Map<String, dynamic> _decodeMap(dynamic raw) {
  final decoded = _decode(raw);
  if (decoded is! Map) return const {};
  return Map<String, dynamic>.from(decoded);
}

dynamic _decode(dynamic raw) {
  var value = raw;
  for (var i = 0; i < 2 && value is String; i++) {
    final text = value.trim();
    if (text.isEmpty) return null;
    try {
      value = jsonDecode(text);
    } on FormatException {
      return null;
    }
  }
  return value;
}
