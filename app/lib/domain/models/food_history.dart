import 'food.dart';
import 'meal_item.dart';

/// Parsed `GET /api/v1/foods/search?includeHistory=true` (docs/STACK.md §4
/// "History fusion"): the frozen search fields PLUS the three recall
/// sections. Parsing is defensive; a server without the flag simply leaves
/// [hasHistory] false and the sections empty.
class FoodSearchPage {
  const FoodSearchPage({
    required this.total,
    required this.items,
    this.recentItems = const [],
    this.pastMeals = const [],
    this.templates = const [],
    this.hasHistory = false,
  });

  factory FoodSearchPage.fromJson(
    Map<String, dynamic> j, {
    bool history = false,
  }) {
    final items = ((j['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Food.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final h = history && j['history'] is Map
        ? Map<String, dynamic>.from(j['history'] as Map)
        : null;
    List<T> rows<T>(String key, T Function(Map<String, dynamic>) parse) =>
        ((h?[key] as List?) ?? [])
            .whereType<Map>()
            .map((e) => parse(Map<String, dynamic>.from(e)))
            .toList();
    return FoodSearchPage(
      total: (j['total'] as num?)?.toInt() ?? items.length,
      items: items,
      recentItems: rows('recent_items', RecentItem.fromJson),
      pastMeals: rows('past_meals', PastMeal.fromJson),
      templates: rows('templates', HistoryTemplate.fromJson),
      hasHistory: h != null,
    );
  }

  final int total;
  final List<Food> items;

  /// Quick-add pool: the caller's recently logged line signatures.
  final List<RecentItem> recentItems;

  /// Re-log targets (composite meals of the last 30 days).
  final List<PastMeal> pastMeals;

  /// Own + shared templates matching the query.
  final List<HistoryTemplate> templates;

  /// Whether the response carried a `history` block at all (a server without
  /// the P6a sections, or a request without the flag, leaves this false).
  final bool hasHistory;
}

/// One `history.recent_items` entry. The snapshot macros are PER 100 `unit`s
/// (frozen at log time) — [kcalAt] is the local preview only; the server
/// recomputes authoritative totals when the meal is logged.
class RecentItem {
  const RecentItem({
    required this.label,
    required this.unit,
    required this.grams,
    required this.uses,
    required this.per100,
    this.foodId,
    this.lastUsed,
  });

  factory RecentItem.fromJson(Map<String, dynamic> j) {
    final snap = j['snapshot'];
    final snapshot = snap is Map
        ? Map<String, dynamic>.from(snap)
        : const <String, dynamic>{};
    double? macro(String key) =>
        snapshot[key] is num ? (snapshot[key] as num).toDouble() : null;
    return RecentItem(
      label: j['label']?.toString() ?? '',
      unit: j['unit']?.toString() ?? 'g',
      grams: j['grams'] is num ? (j['grams'] as num).toDouble() : 0,
      uses: j['uses'] is num ? (j['uses'] as num).toInt() : 0,
      foodId: j['food_id'] is num ? (j['food_id'] as num).toInt() : null,
      lastUsed: j['last_used']?.toString(),
      per100: {for (final key in MealTotals.keys) key: macro(key)},
    );
  }

  final String label;
  final String unit;
  final double grams;
  final int uses;
  final Map<String, double?> per100;
  final int? foodId;
  final String? lastUsed;

  /// Short-tap add = "the last amount": reuse the stored grams.
  double get lastGrams => grams;

  double? kcalAt(double amount) {
    final per = per100['calories'];
    return per == null ? null : per * amount / 100;
  }

  /// `×3 · last 200 g` — the quick-add badge the composer renders.
  String get badgeLabel =>
      '×$uses · last ${_num(grams)} ${unit == 'g' ? 'g' : unit}';

  static String _num(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';
}

/// One `history.past_meals` entry — a Re-log candidate.
class PastMeal {
  const PastMeal({
    required this.mealId,
    required this.name,
    required this.uses,
    required this.itemCount,
    required this.totals,
    this.date,
  });

  factory PastMeal.fromJson(Map<String, dynamic> j) => PastMeal(
    mealId: j['meal_id'] is num ? (j['meal_id'] as num).toInt() : 0,
    name: j['name']?.toString() ?? '',
    uses: j['uses'] is num ? (j['uses'] as num).toInt() : 0,
    itemCount: j['item_count'] is num ? (j['item_count'] as num).toInt() : 0,
    date: j['date']?.toString(),
    totals: MealTotals.fromJson(j['totals']),
  );

  final int mealId;
  final String name;
  final int uses;
  final int itemCount;
  final String? date;
  final MealTotals totals;
}

/// One `history.templates` entry.
class HistoryTemplate {
  const HistoryTemplate({
    required this.id,
    required this.name,
    required this.servings,
    required this.isGlobal,
    required this.itemCount,
    required this.totals,
  });

  factory HistoryTemplate.fromJson(Map<String, dynamic> j) => HistoryTemplate(
    id: j['id'] is num ? (j['id'] as num).toInt() : 0,
    name: j['name']?.toString() ?? '',
    servings: j['servings'] is num ? (j['servings'] as num).toDouble() : 1,
    isGlobal: j['is_global'] == true,
    itemCount: j['item_count'] is num ? (j['item_count'] as num).toInt() : 0,
    totals: MealTotals.fromJson(j['totals']),
  );

  final int id;
  final String name;
  final double servings;
  final bool isGlobal;
  final int itemCount;
  final MealTotals totals;
}

/// The bare `history` block — the shape GET /api/v1/foods/history answers and
/// the `history` key of a search?includeHistory response (P6c: one parser for
/// both surfaces). Defensive like every model here: malformed rows drop, the
/// page never throws.
class FoodHistory {
  const FoodHistory({
    this.recentItems = const [],
    this.pastMeals = const [],
    this.templates = const [],
  });

  factory FoodHistory.fromJson(Map<String, dynamic> j) {
    List<T> rows<T>(String key, T Function(Map<String, dynamic>) parse) =>
        ((j[key] as List?) ?? [])
            .whereType<Map>()
            .map((e) => parse(Map<String, dynamic>.from(e)))
            .toList();
    return FoodHistory(
      recentItems: rows('recent_items', RecentItem.fromJson),
      pastMeals: rows('past_meals', PastMeal.fromJson),
      templates: rows('templates', HistoryTemplate.fromJson),
    );
  }

  final List<RecentItem> recentItems;
  final List<PastMeal> pastMeals;
  final List<HistoryTemplate> templates;

  bool get isEmpty =>
      recentItems.isEmpty && pastMeals.isEmpty && templates.isEmpty;
}
