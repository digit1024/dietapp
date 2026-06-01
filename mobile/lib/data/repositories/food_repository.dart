import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/food.dart';

class FoodRepository {
  FoodRepository(this._client);

  final ApiClient _client;

  Future<List<FoodSearchItem>> search(String query, {int limit = 20}) async {
    final result = await _client.dio.get<Map<String, dynamic>>(
      '/api/v1/foods/search',
      queryParameters: {'q': query, 'limit': limit},
    );
    final body = result.data;
    if (body == null || body['success'] != true) {
      throw Exception(body?['error'] ?? 'Search failed');
    }
    final data = body['data'] as List<dynamic>? ?? [];
    return data
        .map((e) => FoodSearchItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<FoodDetail> getById(int id) async {
    return _client.getData(
      '/api/v1/foods/$id',
      parser: (json) => FoodDetail.fromJson(json as Map<String, dynamic>),
    );
  }
}

final foodRepositoryProvider = Provider<FoodRepository>((ref) {
  return FoodRepository(ref.watch(apiClientProvider));
});
