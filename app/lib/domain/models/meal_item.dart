/// One `meal_items` line of the P6a v2 wire (docs/STACK.md §4 "Meals v2").
///
/// Parsing is defensive like every other model here — a malformed value
/// degrades to null/0 instead of throwing the row away. `per100` carries the
/// six snapshot macros PER 100 `unit`s (JSON null → `null`, "the source does
/// not say"), plus the provenance meta the composer renders (image_base for
/// OFF lines, origin for the manual badge).
class MealItem {
  const MealItem({
    required this.id,
    required this.position,
    required this.label,
    required this.grams,
    required this.unit,
    this.foodId,
    this.per100 = const {},
    this.source = '',
    this.origin = '',
    this.imageBase,
    this.foodSourceId,
    this.lineMacros = MealTotals.zero,
  });

  final int id;
  final int position;
  final String label;

  /// Quantity in [unit] — NOT necessarily grams: backfilled legacy lines carry
  /// the stored count in its original unit (`sztuka`). The composer must
  /// render `grams + unit` verbatim for such lines (they have no `foodId`).
  final double grams;
  final String unit;
  final int? foodId;

  /// Snapshot macros keyed by nutrient (`calories…sugar`), null = unknown.
  final Map<String, double?> per100;
  final String source;
  final String origin;

  /// Provenance meta (frozen strings; `image_base` renders the OFF thumb).
  final String? imageBase;
  final String? foodSourceId;

  /// Server-rounded line contribution (the `macros` block) — display only.
  final MealTotals lineMacros;

  /// A line the server could not (re)snapshot into a catalog product:
  /// `food_id` NULL with `source == 'food'` is the deleted-product state.
  bool get isCatalog => foodId != null;
  bool get hasImage => imageBase != null && imageBase!.isNotEmpty;

  factory MealItem.fromJson(Map<String, dynamic> j) {
    final snap = j['macro_snapshot'];
    final snapshot = snap is Map
        ? Map<String, dynamic>.from(snap)
        : const <String, dynamic>{};
    return MealItem(
      id: _toInt(j['id']),
      position: _toInt(j['position']),
      label: j['label']?.toString() ?? '',
      grams: _toDouble(j['grams']),
      unit: j['unit']?.toString() ?? 'g',
      foodId: j['food_id'] is num ? (j['food_id'] as num).toInt() : null,
      per100: {
        for (final key in MealTotals.keys) key: _toDoubleOrNull(snapshot[key]),
      },
      source: snapshot['source']?.toString() ?? '',
      origin: snapshot['origin']?.toString() ?? '',
      imageBase: _clean(snapshot['image_base']),
      foodSourceId: _clean(snapshot['food_source_id']),
      lineMacros: MealTotals.fromJson(j['macros']),
    );
  }

  static int _toInt(Object? value) => value is num ? value.toInt() : 0;
  static double? _toDoubleOrNull(Object? value) =>
      value is num ? value.toDouble() : null;
  static double _toDouble(Object? value) => _toDoubleOrNull(value) ?? 0;
  static String? _clean(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }
}

/// The six summed macros of a v2 meal (`totals` on the wire) or of one line.
class MealTotals {
  const MealTotals({
    this.calories = 0,
    this.protein,
    this.carbs,
    this.fat,
    this.fiber,
    this.sugar,
  });

  static const keys = ['calories', 'protein', 'carbs', 'fat', 'fiber', 'sugar'];
  static const zero = MealTotals();

  final double calories;

  /// Null means "nothing carried" — never displayed as a fake 0.
  final double? protein;
  final double? carbs;
  final double? fat;
  final double? fiber;
  final double? sugar;

  factory MealTotals.fromJson(Object? raw) {
    if (raw is! Map) return zero;
    double? num_(String key) {
      final value = raw[key];
      return value is num ? value.toDouble() : null;
    }

    return MealTotals(
      calories: num_('calories') ?? 0,
      protein: num_('protein'),
      carbs: num_('carbs'),
      fat: num_('fat'),
      fiber: num_('fiber'),
      sugar: num_('sugar'),
    );
  }
}

/// The wire body of one v2 composer line, built at SAVE time (server-side
/// snapshots mean the client never sends macros for a catalog line —
/// docs/STACK.md §4 snapshot-not-trusted).
abstract final class ComposerLineBody {
  /// Catalog line: `food_id` + grams (+ `ml` only when the unit toggle says
  /// so; `g` is the server default). Nothing else — the snapshot is the
  /// server's job.
  static Map<String, dynamic> catalog({
    required int foodId,
    required double grams,
    String unit = 'g',
  }) => {'food_id': foodId, 'grams': grams, if (unit == 'ml') 'unit': 'ml'};

  /// Free-text line: label + grams + unit + the per-100 macros the USER
  /// typed (server flags it origin=manual).
  static Map<String, dynamic> freeText({
    required String label,
    required double grams,
    required String unit,
    required double calories,
    double? protein,
    double? carbs,
    double? fat,
    double? fiber,
    double? sugar,
  }) => {
    'label': label,
    'grams': grams,
    if (unit != 'g') 'unit': unit,
    'calories': calories,
    'protein': ?protein,
    'carbs': ?carbs,
    'fat': ?fat,
    'fiber': ?fiber,
    'sugar': ?sugar,
  };
}
