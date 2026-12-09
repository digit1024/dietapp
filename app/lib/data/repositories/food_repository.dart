import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/food.dart';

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
}

final foodRepositoryProvider = Provider<FoodRepository>(
  (ref) => FoodRepository(ref.watch(apiClientProvider)),
);
