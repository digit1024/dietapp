import 'dart:convert';

/// The macro quartet scaled to one logging amount; every value is per the
/// record's own per-100 g figures and stays **null** when the record does
/// not carry that nutrient (never a fabricated zero).
///
/// Both logging paths return this from [Food.scaledMacros] — the barcode
/// review card and the food-search panel — so the two can no longer drift
/// apart (P3a N1).
typedef ScaledMacros = ({
  double? calories,
  double? protein,
  double? carbs,
  double? fat,
});

/// Nothing carried: the shape both panels show before a food is picked.
const ScaledMacros emptyScaledMacros = (
  calories: null,
  protein: null,
  carbs: null,
  fat: null,
);

/// One row of the food table, as returned by `GET /api/v1/foods/search`,
/// `GET /api/v1/foods/{id}` and `GET /api/v1/foods/barcode/{code}`.
///
/// All three return the same object; search just omits the large
/// `all_nutrients` blob unless `includeNutrients=true` is passed.
/// [FoodSearchItem] and [FoodDetail] are aliases that let a call site say which
/// projection it is holding without duplicating the parsing.
///
/// The P2 additive block (`language … markets`, docs/STACK.md §4) is parsed
/// into nullable/empty-default fields: pre-P2 payloads and FDC rows simply
/// leave them unset and every consumer degrades gracefully.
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
    this.language,
    this.source,
    this.sourceId,
    this.brands,
    this.quantityG,
    this.quantityRaw,
    this.nutriscoreGrade,
    this.novaGroup,
    this.vegan,
    this.vegetarian,
    this.allergens = const [],
    this.portionOptions = const [],
    this.imageUrls = const {},
    this.provenance,
    this.markets = const [],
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

  // --- P2 additive block (frozen key order on the wire, nullable in Dart) ---

  /// Language of the DISPLAY row the server resolved for this request; the
  /// review card shows a fallback chip when it differs from the user's.
  final String? language;
  final String? source;

  /// Source-native id: the barcode for OFF rows, the FDC id string for FDC.
  final String? sourceId;
  final String? brands;

  /// Product weight: the parsed grams and the raw label ("900 g", "16 fl oz").
  final double? quantityG;
  final String? quantityRaw;
  final String? nutriscoreGrade;
  final int? novaGroup;

  /// Tri-state: `null` means the source does not say (OFF sends a real bool
  /// or null — this is NOT the `== true` degrade case, unknown must stay
  /// unknown so the card never invents a claim).
  final bool? vegan;
  final bool? vegetarian;
  final List<String> allergens;
  final List<FoodPortionOption> portionOptions;
  final Map<String, String?> imageUrls;
  final FoodProvenance? provenance;
  final List<String> markets;

  factory Food.fromJson(Map<String, dynamic> j) => Food(
    // F-5: the P2 additive fields already parse defensively through _num/
    // _int; the legacy numeric keys now do too, so a stringified column in
    // a hand-edited row degrades to null/0 instead of throwing the whole
    // row out of the list.
    id: _int(j['id']) ?? 0,
    description: j['description']?.toString() ?? '',
    fdcId: _int(j['fdc_id']),
    ndbNumber: j['ndb_number']?.toString(),
    foodClass: j['food_class']?.toString(),
    foodCategory: j['food_category']?.toString(),
    scientificName: j['scientific_name']?.toString(),
    calories: _num(j['calories']),
    protein: _num(j['protein']),
    carbs: _num(j['carbs']),
    fat: _num(j['fat']),
    dataType: j['data_type']?.toString(),
    publicationDate: j['publication_date']?.toString(),
    // A real JSON bool — the server casts the INTEGER column.
    isHistoricalReference: j['is_historical_reference'] == true,
    portions: _decodeList(j['food_portions'])
        .map((e) => FoodPortion.fromJson(e))
        .toList(),
    allNutrients: _decodeList(j['all_nutrients']),
    nutrientConversionFactors: _decodeMap(j['nutrient_conversion_factors']),
    language: j['language']?.toString(),
    source: j['source']?.toString(),
    sourceId: j['source_id']?.toString(),
    brands: _cleanText(j['brands']),
    quantityG: _num(j['quantity_g']),
    quantityRaw: _cleanText(j['quantity_raw']),
    nutriscoreGrade: _cleanText(j['nutriscore_grade'])?.toLowerCase(),
    novaGroup: _int(j['nova_group']),
    vegan: _triState(j['vegan']),
    vegetarian: _triState(j['vegetarian']),
    allergens: _decodeStrings(j['allergens']),
    portionOptions: _decodeList(j['portion_options'])
        .map((e) => FoodPortionOption.fromJson(e))
        .toList(),
    imageUrls: _decodeImageUrls(j['image_urls']),
    provenance: j['provenance'] is Map
        ? FoodProvenance.fromJson(
            Map<String, dynamic>.from(j['provenance'] as Map),
          )
        : null,
    markets: _decodeStrings(j['markets']),
  );

  String get subtitle {
    final kcal = calories;
    if (kcal != null) return '${kcal.round()} kcal / 100g';
    return foodCategory ?? '';
  }

  /// The best OFF render for a 200-px box, then 400 (the slot map is pre-
  /// resolved by the server — the client NEVER concatenates image paths).
  String? get frontImageUrl => imageUrls['front_200'] ?? imageUrls['front_400'];

  /// The quantity line as the source states it; grams as the fallback.
  String? get quantityLabel {
    final raw = quantityRaw;
    if (raw != null) return raw;
    final g = quantityG;
    if (g == null) return null;
    return '${g == g.roundToDouble() ? g.toInt() : g} g';
  }

  /// Human-readable brand line, or null when the product carries none.
  String? get brandLine => brands;

  /// The ONE per-100 g scaling both logging paths use (P3a N1): the review
  /// card passes its chosen grams, the food-search panel passes
  /// `portion.gramWeight * quantity`. A nutrient the record does not carry
  /// stays null instead of becoming a fake zero.
  ScaledMacros scaledMacros(double grams) {
    final factor = grams / 100;
    return (
      calories: calories == null ? null : calories! * factor,
      protein: protein == null ? null : protein! * factor,
      carbs: carbs == null ? null : carbs! * factor,
      fat: fat == null ? null : fat! * factor,
    );
  }

  /// The OFF product page for the attribution link. OFF rows carry the
  /// barcode in `source_id`; anything else has no external page to offer.
  /// Built through `Uri(pathSegments:)` (P3a N9), so a malformed import id
  /// can only ever be percent-encoded — it cannot escape the path segment
  /// or graft a query/fragment onto the attribution link.
  String? get offProductUrl {
    final id = sourceId;
    if (source != 'off' || id == null) return null;
    return Uri(
      scheme: 'https',
      host: 'world.openfoodfacts.org',
      pathSegments: ['product', id],
    ).toString();
  }
}

/// The search projection of a [Food] (no `all_nutrients` unless asked for).
typedef FoodSearchItem = Food;

/// The full projection of a [Food], used once an item is picked for logging.
typedef FoodDetail = Food;

/// One canonical portion from the P2 `portion_options` list.
///
/// Wire shape: `{key, label, grams, raw}` with keys `serving`, `package`,
/// `100g` (OFF pipeline) and `usda` (FDC rows). `grams` is null whenever the
/// source did not carry a plausible weight — the server already gated
/// plausibility, so the client renders a chip ONLY for non-null grams and
/// never fabricates a weight.
class FoodPortionOption {
  const FoodPortionOption({
    required this.key,
    this.label,
    this.grams,
    this.raw,
  });

  final String key;
  final String? label;
  final double? grams;
  final String? raw;

  factory FoodPortionOption.fromJson(Map<String, dynamic> j) =>
      FoodPortionOption(
        key: j['key']?.toString() ?? '',
        label: _cleanText(j['label']),
        grams: _num(j['grams']),
        raw: _cleanText(j['raw']),
      );

  bool get hasGrams => grams != null;

  /// `Serving (30 g)`, `100 g`, `Package (900 g)`. The grams text always
  /// mirrors the canonical weight the tap will set; the label only names an
  /// unknown key.
  String get chipLabel {
    final g = grams;
    final gramText = g == null
        ? ''
        : g == g.roundToDouble()
        ? '${g.toInt()} g'
        : '$g g';
    final word = switch (key) {
      '100g' => '100 g',
      'serving' => 'Serving',
      'package' => 'Package',
      'usda' => 'Portion',
      _ => label ?? key,
    };
    if (word == gramText || gramText.isEmpty) return word;
    return '$word ($gramText)';
  }
}

/// The frozen `provenance` object: where the row came from and when.
class FoodProvenance {
  const FoodProvenance({this.source, this.sourceUpdatedAt, this.importBatch});

  final String? source;

  /// Repo-wide UTC wire format (`YYYY-MM-DDTHH:MM:SS`), null for FDC rows.
  final String? sourceUpdatedAt;

  /// The `import_runs.batch` the row was loaded from — the data vintage.
  final String? importBatch;

  factory FoodProvenance.fromJson(Map<String, dynamic> j) => FoodProvenance(
    source: j['source']?.toString(),
    sourceUpdatedAt: j['source_updated_at']?.toString(),
    importBatch: j['import_batch']?.toString(),
  );
}

bool? _triState(dynamic value) => value is bool ? value : null;

/// Numeric defensive parse (STACK §4): a wrong type yields null instead of
/// the throw a bare `as num?` cast would cause.
double? _num(dynamic value) => value is num ? value.toDouble() : null;
int? _int(dynamic value) => value is num ? value.toInt() : null;

/// A JSON array of plain strings (allergens, markets), also tolerating the
/// legacy double-stringified form. F-4: the contract is STRINGS only — a
/// number or null inside the array is dropped, not stringified into a
/// fake tag.
List<String> _decodeStrings(dynamic raw) {
  final decoded = raw is List ? raw : _decode(raw);
  if (decoded is! List) return const [];
  return decoded
      .whereType<String>()
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
}

/// Empty strings and junk degrade to null so `!= null` checks are enough.
String? _cleanText(dynamic value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

/// `image_urls` is a slot map (`{front_400, front_200, nutrition_400,
/// ingredients_400}`) of full URL-or-null values; a product without usable
/// renders has the whole key null. Defensive: wrong types yield an empty map.
Map<String, String?> _decodeImageUrls(dynamic raw) {
  final decoded = raw is Map ? raw : _decode(raw);
  if (decoded is! Map) return const {};
  return {
    for (final entry in decoded.entries)
      entry.key.toString(): entry.value?.toString(),
  };
}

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
    modifier ??= j['modifier']?.toString();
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
