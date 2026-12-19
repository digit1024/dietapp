import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/data/repositories/admin_repository.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockApiClient extends Mock implements ApiClient {}

void main() {
  late MockApiClient client;
  late AdminRepository repository;

  Map<String, dynamic> accountJson({
    int id = 1,
    String username = 'alice',
    String role = 'user',
    String status = 'active',
    int? quota,
  }) => {
    'id': id,
    'username': username,
    'email': null,
    'role': role,
    'status': status,
    'created_at': '2026-12-01T09:00:00',
    'approved_at': '2026-12-01T09:00:00',
    'suspended_at': null,
    'max_private_recipes': quota,
    'meal_count': 3,
  };

  Map<String, dynamic> recipeJson({int id = 1}) => {
    'id': id,
    'name': 'Shared stew',
    'description': null,
    'servings': 2,
    'is_global': true,
    'ingredients': <dynamic>[],
    'totals': {'calories': 100, 'protein': 1, 'carbs': 1, 'fat': 1},
    'per_serving': {'calories': 50, 'protein': 1, 'carbs': 1, 'fat': 1},
    'created_at': '2026-12-01T09:00:00',
    'updated_at': '2026-12-01T09:00:00',
  };

  setUpAll(() {
    registerFallbackValue(<String, dynamic>{});
    registerFallbackValue(const Recipe(id: 0, name: '', servings: 1));
  });

  setUp(() {
    client = MockApiClient();
    repository = AdminRepository(client);
  });

  test('listUsers sends page/limit and maps the account page', () async {
    when(
      () => client.getMap(
        '/api/v1/admin/users',
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenAnswer(
      (_) async => {
        'total': 1,
        'items': [accountJson()],
        'pagination': {'page': 1},
      },
    );

    final page = await repository.listUsers(page: 2, limit: 10);

    final params =
        verify(
              () => client.getMap(
                '/api/v1/admin/users',
                queryParameters: captureAny(named: 'queryParameters'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(params, {'page': 2, 'limit': 10});
    expect(page.total, 1);
    expect(page.items.single.username, 'alice');
    expect(page.items.single.mealCount, 3);
  });

  test('createUser posts username/password/email/role', () async {
    when(() => client.postMap('/api/v1/admin/users', body: any(named: 'body')))
        .thenAnswer((_) async => accountJson(username: 'bob'));

    await repository.createUser(
      username: 'bob',
      password: 'password123',
      email: 'bob@example.com',
      role: 'admin',
    );
    final body =
        verify(
              () => client.postMap(
                '/api/v1/admin/users',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body, {
      'username': 'bob',
      'password': 'password123',
      'email': 'bob@example.com',
      'role': 'admin',
    });
  });

  test('createUser omits a blank email', () async {
    when(() => client.postMap('/api/v1/admin/users', body: any(named: 'body')))
        .thenAnswer((_) async => accountJson());

    await repository.createUser(username: 'bob', password: 'password123');
    final body =
        verify(
              () => client.postMap(
                '/api/v1/admin/users',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body.containsKey('email'), isFalse);
    expect(body['role'], 'user');
  });

  test('approve and reactivate post to their action paths', () async {
    when(() => client.postMap('/api/v1/admin/users/4/approve'))
        .thenAnswer((_) async => accountJson(id: 4));
    when(() => client.postMap('/api/v1/admin/users/4/reactivate'))
        .thenAnswer((_) async => accountJson(id: 4, status: 'active'));

    await repository.approveUser(4);
    await repository.reactivateUser(4);

    verify(() => client.postMap('/api/v1/admin/users/4/approve')).called(1);
    verify(() => client.postMap('/api/v1/admin/users/4/reactivate')).called(1);
  });

  test('suspend requires and sends the reason', () async {
    when(
      () => client.postMap(
        '/api/v1/admin/users/5/suspend',
        body: any(named: 'body'),
      ),
    ).thenAnswer((_) async => accountJson(id: 5, status: 'suspended'));

    await repository.suspendUser(5, reason: 'spamming');

    final body =
        verify(
              () => client.postMap(
                '/api/v1/admin/users/5/suspend',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body, {'reason': 'spamming'});
  });

  test('setRole posts the role', () async {
    when(
      () => client.postMap(
        '/api/v1/admin/users/6/role',
        body: any(named: 'body'),
      ),
    ).thenAnswer((_) async => accountJson(id: 6, role: 'admin'));

    await repository.setRole(6, 'admin');
    final body =
        verify(
              () => client.postMap(
                '/api/v1/admin/users/6/role',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body, {'role': 'admin'});
  });

  test('setQuota sends an explicit null to clear the override', () async {
    when(
      () => client.postMap(
        '/api/v1/admin/users/7/quota',
        body: any(named: 'body'),
      ),
    ).thenAnswer((_) async => accountJson(id: 7));

    await repository.setQuota(7, null);
    final body =
        verify(
              () => client.postMap(
                '/api/v1/admin/users/7/quota',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body.containsKey('max_private_recipes'), isTrue);
    expect(body['max_private_recipes'], isNull);
  });

  test('setQuota sends an integer limit', () async {
    when(
      () => client.postMap(
        '/api/v1/admin/users/7/quota',
        body: any(named: 'body'),
      ),
    ).thenAnswer((_) async => accountJson(id: 7, quota: 3));

    final user = await repository.setQuota(7, 3);
    final body =
        verify(
              () => client.postMap(
                '/api/v1/admin/users/7/quota',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body, {'max_private_recipes': 3});
    expect(user.maxPrivateRecipes, 3);
  });

  test('resetPassword posts the password and returns the account', () async {
    when(
      () => client.postMap(
        '/api/v1/admin/users/8/password',
        body: any(named: 'body'),
      ),
    ).thenAnswer((_) async => accountJson(id: 8));

    final user = await repository.resetPassword(8, password: 'newsecret1');
    final body =
        verify(
              () => client.postMap(
                '/api/v1/admin/users/8/password',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body, {'password': 'newsecret1'});
    expect(user.id, 8);
  });

  test('listAudit maps the audit item shape', () async {
    when(
      () => client.getMap(
        '/api/v1/admin/audit-log',
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenAnswer(
      (_) async => {
        'total': 1,
        'items': [
          {
            'id': 1,
            'actor_user_id': 1,
            'actor_username': 'admin',
            'action': 'user.suspend',
            'target_user_id': 2,
            'target_username': 'alice',
            'detail': 'spamming',
            'created_at': '2026-12-10T12:00:00',
          },
        ],
        'pagination': {'page': 1},
      },
    );

    final page = await repository.listAudit();
    expect(page.total, 1);
    expect(page.items.single.action, 'user.suspend');
    expect(page.items.single.targetUsername, 'alice');
    expect(page.items.single.detail, 'spamming');
  });

  test('listRecipes maps global recipes', () async {
    when(
      () => client.getMap(
        '/api/v1/admin/templates',
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenAnswer(
      (_) async => {
        'total': 1,
        'items': [recipeJson()],
      },
    );

    final page = await repository.listRecipes();
    expect(page.items.single.isGlobal, isTrue);
    expect(page.items.single.name, 'Shared stew');
  });

  test('createRecipe posts the create payload', () async {
    when(
      () => client.postMap('/api/v1/admin/templates', body: any(named: 'body')),
    ).thenAnswer((_) async => recipeJson(id: 20));

    final recipe = await repository.createRecipe(
      const Recipe(
        id: 0,
        name: 'Shared stew',
        servings: 2,
        ingredients: [RecipeIngredient(foodId: 1, grams: 100)],
      ),
    );
    final body =
        verify(
              () => client.postMap(
                '/api/v1/admin/templates',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body['name'], 'Shared stew');
    expect(body['ingredients'], [
      {'food_id': 1, 'grams': 100.0},
    ]);
    expect(recipe.id, 20);
  });

  test('updateRecipe puts to the id path', () async {
    when(
      () =>
          client.putMap('/api/v1/admin/templates/3', body: any(named: 'body')),
    ).thenAnswer((_) async => recipeJson(id: 3));

    await repository.updateRecipe(
      3,
      const Recipe(id: 3, name: 'Edited', servings: 1),
    );
    verify(
      () =>
          client.putMap('/api/v1/admin/templates/3', body: any(named: 'body')),
    ).called(1);
  });

  test('deleteRecipe deletes the id path', () async {
    when(() => client.deleteForEmpty('/api/v1/admin/templates/4'))
        .thenAnswer((_) async {});

    await repository.deleteRecipe(4);
    verify(() => client.deleteForEmpty('/api/v1/admin/templates/4')).called(1);
  });

  test('propagates ApiException (403/409/422) unchanged', () async {
    when(
      () => client.getMap(
        '/api/v1/admin/users',
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenThrow(ApiException('Forbidden', code: 'forbidden', statusCode: 403));

    await expectLater(
      repository.listUsers(),
      throwsA(
        isA<ApiException>()
            .having((e) => e.code, 'code', 'forbidden')
            .having((e) => e.statusCode, 'statusCode', 403),
      ),
    );
  });

  test('only ever targets /api/v1/admin/* (never user data)', () async {
    // Answer every method broadly; the assertions below only care about paths.
    when(
      () =>
          client.getMap(any(), queryParameters: any(named: 'queryParameters')),
    ).thenAnswer((_) async => {'total': 0, 'items': <dynamic>[]});
    when(() => client.postMap(any(), body: any(named: 'body')))
        .thenAnswer((_) async => accountJson());
    when(() => client.putMap(any(), body: any(named: 'body')))
        .thenAnswer((_) async => recipeJson());
    when(() => client.deleteForEmpty(any())).thenAnswer((_) async {});

    await repository.listUsers();
    await repository.listAudit();
    await repository.listRecipes();
    await repository.createUser(username: 'bob', password: 'password123');
    await repository.approveUser(1);
    await repository.suspendUser(1, reason: 'spamming');
    await repository.reactivateUser(1);
    await repository.setRole(1, 'admin');
    await repository.setQuota(1, null);
    await repository.resetPassword(1, password: 'password123');
    await repository.createRecipe(
      const Recipe(id: 0, name: 'Shared', servings: 1),
    );
    await repository.updateRecipe(
      1,
      const Recipe(id: 1, name: 'Shared', servings: 1),
    );
    await repository.deleteRecipe(1);

    final paths = <String>[
      ...verify(
        () => client.getMap(
          captureAny(),
          queryParameters: any(named: 'queryParameters'),
        ),
      ).captured.cast<String>(),
      ...verify(() => client.postMap(captureAny(), body: any(named: 'body')))
          .captured
          .cast<String>(),
      ...verify(() => client.putMap(captureAny(), body: any(named: 'body')))
          .captured
          .cast<String>(),
      ...verify(() => client.deleteForEmpty(captureAny())).captured
          .cast<String>(),
    ];

    expect(paths, isNotEmpty);
    for (final path in paths) {
      expect(
        path.startsWith('/api/v1/admin/'),
        isTrue,
        reason: 'admin repository must stay on /admin/**: $path',
      );
      expect(path.contains('/meals'), isFalse, reason: path);
      expect(path.contains('/me/settings'), isFalse, reason: path);
    }
  });
}
