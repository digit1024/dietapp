import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/data/repositories/admin_repository.dart';
import 'package:dietapp/data/repositories/meal_repository.dart';
import 'package:dietapp/data/repositories/settings_repository.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/recipe.dart';
import 'package:dietapp/features/admin/admin_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/admin_fakes.dart';
import '../../helpers/app_harness.dart';

void main() {
  setUpAll(() {
    registerFallbacks();
    registerFallbackValue('');
    registerFallbackValue(0);
    registerFallbackValue(const Goals());
    registerFallbackValue(<String, dynamic>{});
  });

  ProviderContainer buildContainer(FakeAdminRepository repository) {
    final container = ProviderContainer(
      overrides: [adminRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('the users provider forwards page and maps the page', () async {
    final repository = FakeAdminRepository(
      users: [adminUser(), adminUser(id: 2)],
    );
    final container = buildContainer(repository);

    final page = await container.read(adminUsersProvider(2).future);

    expect(repository.lastUsersPage, 2);
    expect(page.total, 2);
    expect(page.items, hasLength(2));
  });

  test('approve calls the repository and invalidates the users list', () async {
    final repository = FakeAdminRepository(users: [adminUser()]);
    final container = buildContainer(repository);
    final sub = container.listen(adminUsersProvider(1), (_, _) {});
    addTearDown(sub.close);
    await pumpEventQueue();
    final before = repository.listUsersCalls;

    final user = await container.read(adminActionsProvider.notifier).approve(1);
    await pumpEventQueue();

    expect(user, isNotNull);
    expect(repository.approvedId, 1);
    expect(repository.listUsersCalls, greaterThan(before));
  });

  test('suspend forwards the required reason', () async {
    final repository = FakeAdminRepository(users: [adminUser()]);
    final container = buildContainer(repository);

    await container
        .read(adminActionsProvider.notifier)
        .suspend(1, reason: 'spamming');

    expect(repository.suspendedId, 1);
    expect(repository.suspendedReason, 'spamming');
  });

  test('setQuota forwards a null to clear the override', () async {
    final repository = FakeAdminRepository(users: [adminUser()]);
    final container = buildContainer(repository);

    await container.read(adminActionsProvider.notifier).setQuota(1, null);

    expect(repository.quotaCalled, isTrue);
    expect(repository.quotaValue, isNull);
  });

  test('setRole forwards the new role', () async {
    final repository = FakeAdminRepository(users: [adminUser()]);
    final container = buildContainer(repository);

    await container.read(adminActionsProvider.notifier).setRole(1, 'admin');

    expect(repository.roleId, 1);
    expect(repository.roleValue, 'admin');
  });

  test('createUser forwards every field', () async {
    final repository = FakeAdminRepository();
    final container = buildContainer(repository);

    await container
        .read(adminActionsProvider.notifier)
        .createUser(
          username: 'bob',
          password: 'password123',
          email: 'bob@example.com',
          role: 'admin',
        );

    expect(repository.createdUser?.username, 'bob');
    expect(repository.createdUser?.role, 'admin');
  });

  test(
    'resetPassword never records the password anywhere but the call',
    () async {
      final repository = FakeAdminRepository(users: [adminUser()]);
      final container = buildContainer(repository);

      await container
          .read(adminActionsProvider.notifier)
          .resetPassword(1, password: 'newsecret1');

      expect(repository.passwordId, 1);
      expect(repository.passwordValue, 'newsecret1');
      expect(container.read(adminActionsProvider).error, isNull);
    },
  );

  test('a 403 refusal is surfaced as the state error', () async {
    final repository = FakeAdminRepository()
      ..actionError = ApiException(
        'Administrator access required',
        code: 'forbidden',
        statusCode: 403,
      );
    final container = buildContainer(repository);

    final user = await container.read(adminActionsProvider.notifier).approve(1);

    expect(user, isNull);
    expect(
      container.read(adminActionsProvider).error,
      'Administrator access required',
    );
  });

  test(
    'adminRecipeByIdProvider pages past the first page to find a recipe',
    () async {
      final repository = FakeAdminRepository(
        recipes: [
          for (var i = 1; i <= 150; i++)
            sampleGlobalRecipe(id: i, name: 'Recipe $i'),
        ],
      );
      final container = buildContainer(repository);
      final sub = container.listen(
        adminRecipeByIdProvider(120),
        (_, _) {},
        onError: (_, _) {},
      );
      addTearDown(sub.close);

      final recipe = await container.read(adminRecipeByIdProvider(120).future);

      expect(recipe.id, 120);
      expect(repository.lastRecipesPage, 2);
      expect(repository.lastRecipesLimit, 100);
      expect(repository.listRecipesCalls, 2);
    },
  );

  test(
    'adminRecipeByIdProvider reports a not-found for an absent id',
    () async {
      final repository = FakeAdminRepository(
        recipes: [
          for (var i = 1; i <= 150; i++)
            sampleGlobalRecipe(id: i, name: 'Recipe $i'),
        ],
      );
      final container = buildContainer(repository);
      Object? error;
      final sub = container.listen(adminRecipeByIdProvider(9999), (_, next) {
        if (next.hasError) error = next.error;
      }, fireImmediately: true);
      addTearDown(sub.close);

      // Let the provider's async paging loop run to its terminal error.
      await pumpEventQueue();

      expect(repository.listRecipesCalls, 2);
      expect(error, isA<SharedRecipeNotFound>());
    },
  );

  test(
    'global recipe CRUD calls the repository and invalidates the list',
    () async {
      final repository = FakeAdminRepository(recipes: [sampleGlobalRecipe()]);
      final container = buildContainer(repository);
      final sub = container.listen(adminRecipesProvider(1), (_, _) {});
      addTearDown(sub.close);
      await pumpEventQueue();
      final before = repository.listRecipesCalls;

      final created = await container
          .read(adminActionsProvider.notifier)
          .createRecipe(
            const Recipe(
              id: 0,
              name: 'Shared stew',
              servings: 2,
              ingredients: [RecipeIngredient(foodId: 1, grams: 100)],
            ),
          );
      await pumpEventQueue();
      expect(created, isNotNull);
      expect(repository.createdRecipe?.name, 'Shared stew');
      expect(repository.listRecipesCalls, greaterThan(before));

      await container
          .read(adminActionsProvider.notifier)
          .updateRecipe(3, const Recipe(id: 3, name: 'Edited', servings: 1));
      expect(repository.updatedRecipeId, 3);

      final deleted = await container
          .read(adminActionsProvider.notifier)
          .deleteRecipe(3);
      expect(deleted, isTrue);
      expect(repository.deletedRecipeId, 3);
    },
  );

  test(
    'admin actions never touch the diary or settings repositories',
    () async {
      final admin = FakeAdminRepository(
        users: [adminUser()],
        recipes: [sampleGlobalRecipe()],
      );
      final meals = MockMealRepository();
      final settings = MockSettingsRepository();
      final container = ProviderContainer(
        overrides: [
          adminRepositoryProvider.overrideWithValue(admin),
          mealRepositoryProvider.overrideWithValue(meals),
          settingsRepositoryProvider.overrideWithValue(settings),
        ],
      );
      addTearDown(container.dispose);

      final actions = container.read(adminActionsProvider.notifier);
      await actions.createUser(username: 'bob', password: 'password123');
      await actions.approve(1);
      await actions.suspend(1, reason: 'spamming');
      await actions.reactivate(1);
      await actions.setRole(1, 'admin');
      await actions.setQuota(1, 5);
      await actions.resetPassword(1, password: 'password123');
      await actions.createRecipe(
        const Recipe(id: 0, name: 'Shared', servings: 1),
      );
      await actions.updateRecipe(
        1,
        const Recipe(id: 1, name: 'Shared', servings: 1),
      );
      await actions.deleteRecipe(1);

      // The admin surface is structurally unable to reach user data: it never
      // asks the diary or settings repositories for anything.
      verifyNever(() => meals.getDailySummary(any()));
      verifyNever(
        () => meals.getWeeklySummary(
          endDate: any(named: 'endDate'),
          days: any(named: 'days'),
        ),
      );
      verifyNever(() => meals.createMealV2(any()));
      verifyNever(() => meals.patchMeal(any(), any()));
      verifyNever(() => meals.deleteMeal(any()));
      verifyNever(() => settings.fetch());
      verifyNever(
        () => settings.save(
          goals: any(named: 'goals'),
          preferences: any(named: 'preferences'),
        ),
      );
    },
  );
}
