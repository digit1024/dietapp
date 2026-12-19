import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/data/repositories/recipes_repository.dart';
import 'package:dietapp/domain/models/meal.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockApiClient extends Mock implements ApiClient {}

void main() {
  late MockApiClient client;
  late RecipesRepository repository;

  Map<String, dynamic> recipeJson({int id = 1, String name = 'Oat bowl'}) => {
    'id': id,
    'name': name,
    'description': null,
    'servings': 2,
    'is_global': false,
    'ingredients': [
      {
        'id': 1,
        'food_id': 10,
        'food_description': 'Oats',
        'grams': 100,
        'position': 0,
        'per_100g': {'calories': 300, 'protein': 10, 'carbs': 50, 'fat': 5},
        'macros': {'calories': 300, 'protein': 10, 'carbs': 50, 'fat': 5},
      },
    ],
    'totals': {'calories': 300, 'protein': 10, 'carbs': 50, 'fat': 5},
    'per_serving': {'calories': 150, 'protein': 5, 'carbs': 25, 'fat': 2.5},
    'created_at': '2026-12-01T09:00:00',
    'updated_at': '2026-12-01T09:00:00',
  };

  setUpAll(() {
    registerFallbackValue(<String, dynamic>{});
  });

  setUp(() {
    client = MockApiClient();
    repository = RecipesRepository(client);
  });

  group('list', () {
    test('sends scope/pagination, omits a blank q and maps the page', () async {
      when(
        () => client.getMap(
          '/api/v1/templates',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => {
          'total': 1,
          'items': [recipeJson()],
          'pagination': {'page': 1},
        },
      );

      final result = await repository.list(scope: 'private', q: '   ');

      final params =
          verify(
                () => client.getMap(
                  '/api/v1/templates',
                  queryParameters: captureAny(named: 'queryParameters'),
                ),
              ).captured.single
              as Map<String, dynamic>;
      expect(params, {'scope': 'private', 'page': 1, 'limit': 20});
      expect(params.containsKey('q'), isFalse);

      expect(result.total, 1);
      expect(result.items.single.name, 'Oat bowl');
      expect(result.items.single.perServing.calories, 150);
    });

    test('forwards a trimmed q and the shared scope', () async {
      when(
        () => client.getMap(
          '/api/v1/templates',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => {'total': 0, 'items': <dynamic>[]});

      await repository.list(scope: 'global', q: '  oats ');

      final params =
          verify(
                () => client.getMap(
                  '/api/v1/templates',
                  queryParameters: captureAny(named: 'queryParameters'),
                ),
              ).captured.single
              as Map<String, dynamic>;
      expect(params['scope'], 'global');
      expect(params['q'], 'oats');
    });
  });

  test('get maps a single recipe', () async {
    when(() => client.getMap('/api/v1/templates/7'))
        .thenAnswer((_) async => recipeJson(id: 7, name: 'Rice'));

    final recipe = await repository.get(7);
    expect(recipe.id, 7);
    expect(recipe.name, 'Rice');
  });

  test('create posts the create payload', () async {
    when(() => client.postMap('/api/v1/templates', body: any(named: 'body')))
        .thenAnswer((_) async => recipeJson(id: 20));

    final recipe = await repository.create(
      Recipe(
        id: 0,
        name: 'Oat bowl',
        servings: 2,
        ingredients: const [RecipeIngredient(foodId: 10, grams: 100)],
      ),
    );

    final body =
        verify(
              () => client.postMap(
                '/api/v1/templates',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body['name'], 'Oat bowl');
    expect(body['ingredients'], [
      {'food_id': 10, 'grams': 100.0},
    ]);
    expect(recipe.id, 20);
  });

  test('update puts the partial payload to the id path', () async {
    when(() => client.putMap('/api/v1/templates/3', body: any(named: 'body')))
        .thenAnswer((_) async => recipeJson(id: 3, name: 'Updated'));

    await repository.update(
      3,
      const Recipe(id: 3, name: 'Updated', servings: 1),
    );

    final body =
        verify(
              () => client.putMap(
                '/api/v1/templates/3',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body['name'], 'Updated');
    expect(body.containsKey('description'), isTrue);
    expect(body['description'], isNull);
  });

  test('delete calls the empty-body delete on the id path', () async {
    when(() => client.deleteForEmpty('/api/v1/templates/4'))
        .thenAnswer((_) async {});

    await repository.delete(4);
    verify(() => client.deleteForEmpty('/api/v1/templates/4')).called(1);
  });

  test('log posts date/time/servings and maps the created meal', () async {
    when(
      () => client.postMap('/api/v1/templates/9/log', body: any(named: 'body')),
    ).thenAnswer(
      (_) async => {
        'id': 55,
        'date': '2026-12-10',
        'time': '12:30',
        'meal_name': 'Oat bowl',
        'quantity': 2,
        'unit': 'serving',
        'calories': 300,
      },
    );

    final meal = await repository.log(
      9,
      date: '2026-12-10',
      time: '12:30',
      servings: 2,
    );

    final body =
        verify(
              () => client.postMap(
                '/api/v1/templates/9/log',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body, {'date': '2026-12-10', 'time': '12:30', 'servings': 2.0});
    expect(meal, isA<Meal>());
    expect(meal.id, 55);
    expect(meal.mealName, 'Oat bowl');
  });

  test('propagates ApiException from the client unchanged', () async {
    when(() => client.getMap('/api/v1/templates/1')).thenThrow(
      ApiException('Recipe not found', code: 'not_found', statusCode: 404),
    );

    await expectLater(
      repository.get(1),
      throwsA(
        isA<ApiException>()
            .having((e) => e.code, 'code', 'not_found')
            .having((e) => e.statusCode, 'statusCode', 404),
      ),
    );
  });
}
