import 'package:dio/dio.dart';

/// HTTP helper for seeding / verifying backend state during e2e tests.
class ApiTestHelper {
  ApiTestHelper(this.baseUrl)
      : _dio = Dio(
          BaseOptions(
            baseUrl: baseUrl.replaceAll(RegExp(r'/+$'), ''),
            connectTimeout: const Duration(seconds: 15),
            headers: {'Content-Type': 'application/json'},
          ),
        );

  final String baseUrl;
  final Dio _dio;
  final List<int> _createdMealIds = [];

  static const testDateEmpty = '2099-01-01';
  static const testDateWithMeals = '2099-01-02';
  static const mealPrefix = 'E2E_';

  Future<void> ensureHealthy() async {
    final res = await _dio.get<Map<String, dynamic>>('/health');
    if (res.data?['success'] != true) {
      throw StateError('Backend not healthy at $baseUrl');
    }
  }

  Future<int> createMeal({
    required String date,
    required String mealName,
    int calories = 250,
    String time = '12:00',
  }) async {
    final res = await _dio.post<Map<String, dynamic>>(
      '/api/v1/meals',
      data: {
        'date': date,
        'time': time,
        'mealName': mealName,
        'quantity': 1,
        'unit': 'serving',
        'calories': calories,
        'protein': 20,
        'carbs': 30,
        'fat': 10,
      },
    );
    final body = res.data;
    if (body?['success'] != true) {
      throw StateError('createMeal failed: ${body?['error']}');
    }
    final id = body!['data']['id'] as int;
    _createdMealIds.add(id);
    return id;
  }

  Future<void> deleteMeal(int id) async {
    await _dio.delete('/api/v1/meals/$id');
    _createdMealIds.remove(id);
  }

  Future<Map<String, dynamic>> getSummary(String date) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/v1/meals/summary/$date',
    );
    return res.data!['data'] as Map<String, dynamic>;
  }

  Future<void> cleanupTestMeals() async {
    for (final id in List<int>.from(_createdMealIds)) {
      try {
        await _dio.delete('/api/v1/meals/$id');
      } catch (_) {}
    }
    _createdMealIds.clear();
  }

  Future<bool> hasFoodSearchResults(String query) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '/api/v1/foods/search',
        queryParameters: {'q': query, 'limit': 5},
      );
      final data = res.data?['data'] as List<dynamic>? ?? [];
      return data.isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}
