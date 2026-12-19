import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/food.dart';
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

  Future<Food> getById(int id) async =>
      Food.fromJson(await _client.getMap('/api/v1/foods/$id'));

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
