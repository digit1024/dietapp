import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/food.dart';
import '../../domain/models/food_history.dart';
import '../../domain/models/food_meta.dart';

/// A page of food search results: the matches plus the total number of hits,
/// which the list may be shorter than.
typedef FoodSearchResult = ({int total, List<Food> items});

class FoodRepository {
  FoodRepository(this._client);

  final ApiClient _client;

  /// Full-text search ordered by relevance. The calorie filters keep their
  /// camelCase names — that is how the server declares its query aliases.
  Future<FoodSearchResult> search(
    String query, {
    int limit = 20,
    double? minCalories,
    double? maxCalories,
  }) async {
    final queryParameters = <String, dynamic>{'q': query, 'limit': limit};
    if (minCalories != null) queryParameters['minCalories'] = minCalories;
    if (maxCalories != null) queryParameters['maxCalories'] = maxCalories;
    final body = await _client.getMap(
      '/api/v1/foods/search',
      queryParameters: queryParameters,
    );
    final items = ((body['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Food.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return (
      total: (body['total'] as num?)?.toInt() ?? items.length,
      items: items,
    );
  }

  /// Search PLUS the caller's history sections in ONE round trip (P6a, the
  /// contract-freeze shape of docs/STACK.md §4): the composer's result list is
  /// "Recent first, then foods", which needs both halves at once.
  Future<FoodSearchPage> searchWithHistory(
    String query, {
    int limit = 20,
  }) async {
    final body = await _client.getMap(
      '/api/v1/foods/search',
      queryParameters: {'q': query, 'limit': limit, 'includeHistory': 'true'},
    );
    return FoodSearchPage.fromJson(body, history: true);
  }

  /// GET /api/v1/foods/history (P6c): the composer's query-free recall —
  /// the same section shapes as `includeHistory`, wider item cap, no q. The
  /// empty-state chips paint from this on sheet open (the session cache stays
  /// the instant paint between opens); failures are SILENT at the caller (a
  /// convenience, never a gate).
  Future<FoodHistory> fetchHistory() async =>
      FoodHistory.fromJson(await _client.getMap('/api/v1/foods/history'));

  /// POST /foods — the user's OWN custom product (P6a). Returns the full
  /// enriched wire row. Refusals arrive as ApiException: `quota_exceeded`
  /// (409, `details.limit`), `rate_limited` (429) and `validation_error` (422).
  ///
  /// NOTE (N9 wire reality): the frozen food payload has no top-level
  /// `fiber`/`sugar` keys, so a response does NOT echo those two entered
  /// values even though they are stored (they reach history through meal-item
  /// snapshots). Callers keep their own form state for display.
  Future<Food> createCustom({
    required String name,
    required double calories,
    double? protein,
    double? carbs,
    double? fat,
    double? fiber,
    double? sugar,
    String? brand,
    String? portionLabel,
    double? portionGrams,
  }) async => Food.fromJson(
    await _client.postMap(
      '/api/v1/foods',
      body: {
        'name': name,
        'calories': calories,
        'protein': ?protein,
        'carbs': ?carbs,
        'fat': ?fat,
        'fiber': ?fiber,
        'sugar': ?sugar,
        if (brand != null && brand.trim().isNotEmpty) 'brand': brand.trim(),
        if (portionLabel != null && portionLabel.trim().isNotEmpty)
          'portion': {'label': portionLabel.trim(), 'grams': ?portionGrams},
      },
    ),
  );

  Future<Food> getById(int id) async =>
      Food.fromJson(await _client.getMap('/api/v1/foods/$id'));

  /// DELETE /foods/{id} (P7d) — retire the caller's OWN custom product.
  /// 204 on success. Refusals arrive as [ApiException] with the server code:
  /// `not_found` (404 — a catalog row, someone else's custom or the unstamped
  /// legacy cohort; the server never says which) and `food_in_use` (409,
  /// `details.template_ids` + a message naming the blocking My Meals).
  /// Logged history is unaffected either way (label + frozen snapshot).
  Future<void> deleteFood(int id) =>
      _client.deleteForEmpty('/api/v1/foods/$id');

  /// Exact OFF barcode lookup (P2). A hit answers the same enriched shape as
  /// [getById]; failures arrive as [ApiException]s carrying the server code —
  /// `unknown_barcode` (404, well-formed but not in the database → the
  /// miss→prefill path, `details['code']` is the normalized code) and
  /// `invalid_barcode` (400, scanner junk → never a prefill).
  Future<Food> fetchByBarcode(String code) async =>
      Food.fromJson(await _client.getMap('/api/v1/foods/barcode/$code'));

  /// N2 capture of a scanned-but-unknown code (202 + `{}`; the answer is
  /// deliberately ignored). Callers fire this and forget it — the journey
  /// lands the meal regardless, and a 429 budget refusal must stay silent.
  Future<void> reportScanMiss(String code) async {
    await _client.postMap('/api/v1/foods/scan-miss', body: {'code': code});
  }

  /// Data vintage of the imported product tables (P3 recipe hint +
  /// attribution). All-null before the first import.
  Future<FoodMeta> fetchMeta() async =>
      FoodMeta.fromJson(await _client.getMap('/api/v1/foods/meta'));
}

final foodRepositoryProvider = Provider<FoodRepository>(
  (ref) => FoodRepository(ref.watch(apiClientProvider)),
);
