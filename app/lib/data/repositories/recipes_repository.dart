import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../domain/models/meal.dart';
import '../../domain/models/recipe.dart';

/// A page of recipes: the items plus the total number of matches (which the
/// page may be shorter than), mirroring `/api/v1/templates`.
typedef RecipeListResult = ({int total, List<Recipe> items});

/// The My-Meal templates API (`/api/v1/templates` — the P6a rename of
/// `/api/v1/recipes`; the old path is a deprecated alias the client no longer
/// calls). Every call goes through [ApiClient],
/// so failures arrive as `ApiException`; the server is the source of truth and
/// there is no offline cache for recipes.
class RecipesRepository {
  RecipesRepository(this._client);

  final ApiClient _client;

  /// Paged list of the caller's visible recipes.
  ///
  /// [scope] defaults to `all` (own private + global); the UI passes `private`
  /// for "My" and `global` for "Shared". An empty [q] is omitted so the server
  /// applies no name filter.
  Future<RecipeListResult> list({
    String scope = 'all',
    String? q,
    int page = 1,
    int limit = 20,
  }) async {
    final queryParameters = <String, dynamic>{
      'scope': scope,
      'page': page,
      'limit': limit,
    };
    final query = q?.trim();
    if (query != null && query.isNotEmpty) queryParameters['q'] = query;

    final body = await _client.getMap(
      '/api/v1/templates',
      queryParameters: queryParameters,
    );
    final items = ((body['items'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => Recipe.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return (
      total: (body['total'] as num?)?.toInt() ?? items.length,
      items: items,
    );
  }

  Future<Recipe> get(int id) async =>
      Recipe.fromJson(await _client.getMap('/api/v1/templates/$id'));

  Future<Recipe> create(Recipe recipe) async => Recipe.fromJson(
    await _client.postMap('/api/v1/templates', body: recipe.toCreateJson()),
  );

  Future<Recipe> update(int id, Recipe recipe) async => Recipe.fromJson(
    await _client.putMap('/api/v1/templates/$id', body: recipe.toUpdateJson()),
  );

  /// Answers `204` with an empty body, or `404` when not the caller's.
  Future<void> delete(int id) =>
      _client.deleteForEmpty('/api/v1/templates/$id');

  /// Snapshots the recipe into the diary and returns the created meal.
  Future<Meal> log(
    int id, {
    required String date,
    required String time,
    required double servings,
  }) async => Meal.fromJson(
    await _client.postMap(
      '/api/v1/templates/$id/log',
      body: RecipeLogRequest(
        date: date,
        time: time,
        servings: servings,
      ).toJson(),
    ),
  );
}

final recipesRepositoryProvider = Provider<RecipesRepository>(
  (ref) => RecipesRepository(ref.watch(apiClientProvider)),
);
