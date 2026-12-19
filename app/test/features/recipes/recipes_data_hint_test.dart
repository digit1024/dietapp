import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food_meta.dart';
import 'package:dietapp/features/recipes/recipes_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/recipes_fakes.dart';

void main() {
  late MockFoodRepository foods;

  setUpAll(registerFallbacks);

  setUp(() {
    foods = MockFoodRepository();
    when(() => foods.fetchMeta()).thenAnswer(
      (_) async => const FoodMeta(
        importBatch: 'off-new-20261217',
        productCount: 10,
        loadedAt: '2026-12-17T01:02:03',
      ),
    );
  });

  Future<void> pumpRecipes(
    WidgetTester tester, {
    String? lastSeen,
    String? lastSeenFor,
    String username = 'admin',
  }) => pumpScreen(
    tester,
    const RecipesScreen(),
    foods: foods,
    authState: AuthState(
      baseUrl: 'http://test.local',
      token: harnessToken,
      username: username,
      role: 'admin', // keep the harness default so nothing else shifts
    ),
    recipes: FakeRecipesRepository(
      privateRecipes: [sampleRecipe(id: 1, name: 'Oat bowl')],
    ),
    prefs: lastSeen == null
        ? const {}
        : {'dietapp.off.batch.${lastSeenFor ?? username}': lastSeen},
  );

  testWidgets('a newer batch than the user acknowledged shows the one-time '
      'chip', (tester) async {
    await pumpRecipes(tester, lastSeen: 'off-old-20261101');
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.recipesDataHint), findsOneWidget);
    expect(
      find.text('Product data updated — recipe totals recalculated'),
      findsOneWidget,
    );
  });

  testWidgets('showing the chip stores the batch so it never nags again', (
    tester,
  ) async {
    await pumpRecipes(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.recipesDataHint), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('dietapp.off.batch.admin'), 'off-new-20261217');
  });

  testWidgets('the same batch the user already saw stays silent', (
    tester,
  ) async {
    await pumpRecipes(tester, lastSeen: 'off-new-20261217');
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.recipesDataHint), findsNothing);
  });

  testWidgets('no import yet (null batch) never shows the chip', (
    tester,
  ) async {
    when(() => foods.fetchMeta()).thenAnswer((_) async => const FoodMeta());
    await pumpRecipes(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.recipesDataHint), findsNothing);
  });

  testWidgets('user A acknowledging a batch does NOT silence user B (per-user '
      'cache key)', (tester) async {
    // The device cache holds admin's acknowledgement of the CURRENT batch…
    await pumpRecipes(
      tester,
      lastSeen: 'off-new-20261217',
      lastSeenFor: 'admin',
      username: 'bob',
    );
    await tester.pumpAndSettle();

    // …bob never saw it: the chip must still appear for him (the key is
    // `dietapp.off.batch.<username>`, so a shared key would silence B).
    expect(find.byKey(TestKeys.recipesDataHint), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    // Bob's acknowledgement is stored under HIS key, untouched by admin's.
    expect(prefs.getString('dietapp.off.batch.bob'), 'off-new-20261217');
    expect(prefs.getString('dietapp.off.batch.admin'), 'off-new-20261217');
  });

  testWidgets('dismiss hides the chip', (tester) async {
    await pumpRecipes(tester, lastSeen: 'off-old');
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.recipesDataHint), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.recipesDataHintDismiss));
    expect(find.byKey(TestKeys.recipesDataHint), findsNothing);
  });
}
