import 'package:dio/dio.dart';

/// HTTP helper for seeding and verifying server state during e2e tests.
///
/// Speaks the current contract (docs/STACK.md §4): log in for a bearer token,
/// then bare snake_case objects — there is no `{success, data}` envelope.
class ApiTestHelper {
  ApiTestHelper(
    this.baseUrl, {
    this.username = defaultUsername,
    this.password = defaultPassword,
  }) : _dio = Dio(
         BaseOptions(
           baseUrl: baseUrl.replaceAll(RegExp(r'/+$'), ''),
           connectTimeout: const Duration(seconds: 15),
           headers: {'Accept': 'application/json'},
         ),
       );

  /// The server's documented development credentials. Override with
  /// `--dart-define=E2E_USERNAME=… --dart-define=E2E_PASSWORD=…`.
  static const defaultUsername = String.fromEnvironment(
    'E2E_USERNAME',
    defaultValue: 'admin',
  );
  static const defaultPassword = String.fromEnvironment(
    'E2E_PASSWORD',
    defaultValue: 'dev-admin-password',
  );

  /// Every seeded meal is named with this prefix so leftovers are recognisable.
  static const mealPrefix = 'E2E_';

  final String baseUrl;
  final String username;
  final String password;
  final Dio _dio;
  final List<int> _createdMealIds = [];
  String? _token;
  String? _username;

  /// The raw access token from [login], for handing to the app under test.
  String get token => _token ?? '';

  /// The username from the login response, so the app does not have to refetch
  /// it from `GET /api/v1/me`.
  String get loggedInUsername => _username ?? '';

  /// `POST /api/v1/login`, then sends the bearer token on every later call.
  Future<void> login() async {
    final response = await _dio.post<dynamic>(
      '/api/v1/login',
      data: {'username': username, 'password': password},
    );
    final body = response.data;
    if (body is! Map || body['access_token'] == null) {
      throw StateError('Login did not return an access_token');
    }
    _token = body['access_token'].toString();
    final user = body['user'];
    _username = user is Map ? user['username']?.toString() : '';
    _dio.options.headers['Authorization'] = 'Bearer $_token';
  }

  /// `GET /healthz` — unauthenticated, so it works before [login].
  Future<void> ensureHealthy() async {
    final response = await _dio.get<dynamic>('/healthz');
    final body = response.data;
    if (body is! Map || body['ok'] != true) {
      throw StateError('Server at $baseUrl is not healthy');
    }
  }

  Future<int> createMeal({
    required String date,
    required String mealName,
    double calories = 250,
    String time = '12:00',
  }) async {
    final response = await _dio.post<dynamic>(
      '/api/v1/meals',
      data: {
        'date': date,
        'time': time,
        'meal_name': mealName,
        'quantity': 1,
        'unit': 'serving',
        'calories': calories,
        'protein': 20,
        'carbs': 30,
        'fat': 10,
      },
    );
    final body = response.data;
    if (body is! Map || body['id'] == null) {
      throw StateError('createMeal did not return a meal: ${response.data}');
    }
    final id = (body['id'] as num).toInt();
    _createdMealIds.add(id);
    return id;
  }

  /// `DELETE /api/v1/meals/{id}` answers 204 with an empty body.
  Future<void> deleteMeal(int id) async {
    await _dio.delete<dynamic>('/api/v1/meals/$id');
    _createdMealIds.remove(id);
  }

  Future<Map<String, dynamic>> getSummary(String date) async {
    final response = await _dio.get<dynamic>('/api/v1/meals/summary/$date');
    final body = response.data;
    if (body is! Map) throw StateError('summary was not an object: $body');
    return Map<String, dynamic>.from(body);
  }

  /// `GET /api/v1/meals?date=` — the meals logged on [date].
  Future<List<Map<String, dynamic>>> mealsOn(String date) async {
    final response = await _dio.get<dynamic>(
      '/api/v1/meals',
      queryParameters: {'date': date, 'limit': 100},
    );
    final body = response.data;
    final items = body is Map ? body['items'] : null;
    if (items is! List) return const [];
    return items.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }

  Future<Set<int>> mealIdsOn(String date) async => {
    for (final meal in await mealsOn(date)) (meal['id'] as num).toInt(),
  };

  /// Deletes meals the *app* created (this helper has no id for them), matched
  /// by the [mealPrefix] so a failed run cannot leave test data behind.
  Future<void> cleanupPrefixedMeals(String date) async {
    for (final meal in await mealsOn(date)) {
      final name = meal['meal_name']?.toString() ?? '';
      if (!name.startsWith(mealPrefix)) continue;
      final id = (meal['id'] as num).toInt();
      try {
        await _dio.delete<dynamic>('/api/v1/meals/$id');
      } on DioException {
        // Already gone.
      }
      _createdMealIds.remove(id);
    }
  }

  /// Deletes every meal this helper created. Called from `tearDown`.
  Future<void> cleanupTestMeals() async {
    for (final id in List<int>.from(_createdMealIds)) {
      try {
        await _dio.delete<dynamic>('/api/v1/meals/$id');
      } on DioException {
        // Already gone (a test deleted it); nothing to clean up.
      }
    }
    _createdMealIds.clear();
  }

  /// False when the food table is empty, so the search test can skip itself.
  Future<bool> hasFoodSearchResults(String query) async {
    try {
      final response = await _dio.get<dynamic>(
        '/api/v1/foods/search',
        queryParameters: {'q': query, 'limit': 5},
      );
      final body = response.data;
      if (body is! Map) return false;
      return (body['items'] as List?)?.isNotEmpty ?? false;
    } on DioException {
      return false;
    }
  }

  /// `YYYY-MM-DD` for today (or [date]) in the API's calendar format.
  static String isoDate([DateTime? date]) {
    final day = date ?? DateTime.now();
    return '${day.year.toString().padLeft(4, '0')}-'
        '${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';
  }
}
