@Tags(['e2e'])
library;

import 'package:dietapp/core/config/test_keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../integration_test/helpers/api_test_helper.dart';
import '../integration_test/helpers/test_app.dart';

/// Host-runnable e2e: a real server, the full widget tree, no device needed.
///
///   docker compose up -d db   # Postgres on 127.0.0.1:5433
///   cd server && DATABASE_URL=postgresql://dietapp:$POSTGRES_PASSWORD@localhost:5433/dietapp \
///     uvicorn app.main:app --port 8000
///   cd app && ./scripts/run_e2e.sh host
///
/// Tagged `e2e`, so the normal gate (`flutter test --exclude-tags e2e`) skips it.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final apiUrl = const String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8000',
  );

  late ApiTestHelper api;

  setUpAll(() async {
    api = ApiTestHelper(apiUrl);
    await api.ensureHealthy();
    await api.login();
  });

  tearDown(() async {
    await api.cleanupTestMeals();
    await api.cleanupPrefixedMeals(ApiTestHelper.isoDate());
  });

  /// A tall, phone-like viewport: the default 800x600 test window would hide
  /// meals below the fold of the lazy list.
  Future<void> launch(WidgetTester tester) async {
    await launchTestApp(
      tester,
      baseUrl: apiUrl,
      token: api.token,
      username: api.loggedInUsername,
      surface: const Size(800, 1600),
    );
    await goToToday(tester);
    await waitForLoaded(tester);
  }

  testWidgets('shows an empty day when nothing is logged', (tester) async {
    await api.cleanupTestMeals();
    await launch(tester);
    await tester.tap(find.byKey(TestKeys.todayPrevDay));
    await settle(tester);
    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);
  });

  testWidgets('shows the day with its meals', (tester) async {
    await api.cleanupTestMeals();
    await api.createMeal(
      date: ApiTestHelper.isoDate(),
      mealName: '${ApiTestHelper.mealPrefix}TodayMeal',
      calories: 420,
    );
    await launch(tester);
    final tile = find.text('${ApiTestHelper.mealPrefix}TodayMeal');
    await reveal(tester, tile);
    expect(tile, findsOneWidget);
    expect(find.byKey(TestKeys.todayEmpty), findsNothing);
  });

  testWidgets('moves between days', (tester) async {
    await api.cleanupTestMeals();
    await api.createMeal(
      date: ApiTestHelper.isoDate(),
      mealName: '${ApiTestHelper.mealPrefix}OnlyToday',
      calories: 100,
    );
    await launch(tester);
    await reveal(tester, find.text('${ApiTestHelper.mealPrefix}OnlyToday'));
    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsOneWidget);

    await tester.tap(find.byKey(TestKeys.todayPrevDay));
    await settle(tester);
    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);

    await tester.tap(find.byKey(TestKeys.todayNextDay));
    await settle(tester);
    await reveal(tester, find.text('${ApiTestHelper.mealPrefix}OnlyToday'));
    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsOneWidget);
  });

  testWidgets('shows the weekly summary', (tester) async {
    await api.cleanupTestMeals();
    await api.createMeal(
      date: ApiTestHelper.isoDate(),
      mealName: '${ApiTestHelper.mealPrefix}Week',
      calories: 300,
    );
    await launch(tester);
    await goToWeek(tester);
    expect(find.byKey(TestKeys.weekScreen), findsOneWidget);
    expect(find.textContaining('kcal / day avg'), findsOneWidget);
    expect(find.textContaining('days on target'), findsOneWidget);
  });

  testWidgets('deletes a meal by swiping', (tester) async {
    await api.cleanupTestMeals();
    final id = await api.createMeal(
      date: ApiTestHelper.isoDate(),
      mealName: '${ApiTestHelper.mealPrefix}DeleteMe',
      calories: 200,
    );
    await launch(tester);
    final tile = find.byKey(TestKeys.mealDismissible(id));
    await reveal(tester, tile);
    await tester.drag(tile, const Offset(-500, 0));
    await settle(tester);
    await tester.tap(find.byKey(TestKeys.deleteConfirm));
    await settle(tester);
    // Let the app finish its own refetch before querying the API: the server
    // 500s when two requests overlap (sqlite connection created in another
    // threadpool worker), so the helper must not race the app.
    await waitForLoaded(tester);
    expect(find.text('${ApiTestHelper.mealPrefix}DeleteMe'), findsNothing);
    // Assert on this meal, not on the day's total: the server may hold data
    // from other runs.
    final summary = await api.getSummary(ApiTestHelper.isoDate());
    final names = ((summary['meals'] as List?) ?? [])
        .map((meal) => (meal as Map)['meal_name'])
        .toList();
    expect(names, isNot(contains('${ApiTestHelper.mealPrefix}DeleteMe')));
  });

  testWidgets('updates a meal, macros included, from the edit sheet', (
    tester,
  ) async {
    await api.cleanupTestMeals();
    final id = await api.createMeal(
      date: ApiTestHelper.isoDate(),
      mealName: '${ApiTestHelper.mealPrefix}EditMe',
      calories: 200,
    );
    await launch(tester);
    await reveal(tester, find.text('${ApiTestHelper.mealPrefix}EditMe'));
    await tester.tap(find.text('${ApiTestHelper.mealPrefix}EditMe'));
    await settle(tester);

    await tester.enterText(
      find.byKey(TestKeys.manualName),
      '${ApiTestHelper.mealPrefix}Edited',
    );
    await tester.enterText(find.byKey(TestKeys.manualCalories), '555');
    await tester.enterText(find.byKey(TestKeys.manualProtein), '42');
    await tester.tap(find.byKey(TestKeys.editMealSave));
    await settle(tester);

    expect(find.text('${ApiTestHelper.mealPrefix}Edited'), findsOneWidget);
    // Scoped to the edited meal's tile. An unscoped
    // textContaining('555 kcal') is ambiguous on a fresh database: when the
    // day holds only this meal, the group header total ALSO renders
    // "555 kcal" — the assertion only ever passed when leftover meals
    // inflated the group total past 555.
    expect(
      find.descendant(
        of: find.byKey(TestKeys.mealTile(id)),
        matching: find.text('555 kcal'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('logs a meal by hand', (tester) async {
    await api.cleanupTestMeals();
    await launch(tester);
    await goToLog(tester);
    await tester.tap(find.text('Log manually'));
    await settle(tester);

    await reveal(tester, find.byKey(TestKeys.manualName));
    await tester.enterText(
      find.byKey(TestKeys.manualName),
      '${ApiTestHelper.mealPrefix}Manual',
    );
    await tester.enterText(find.byKey(TestKeys.manualCalories), '321');
    // Pin the time: `meal_type` is derived from it by the server, so an
    // explicit 12:30 makes the assertion below independent of the wall clock.
    await tester.enterText(find.byKey(TestKeys.manualTime), '12:30');
    await tester.tap(find.byKey(TestKeys.manualSubmit));
    await settle(tester);

    final summary = await api.getSummary(ApiTestHelper.isoDate());
    final meals = (summary['meals'] as List).cast<Map<String, dynamic>>();
    final logged = meals.firstWhere(
      (meal) => meal['meal_name'] == '${ApiTestHelper.mealPrefix}Manual',
    );
    expect((logged['calories'] as num).toDouble(), 321);
    expect(logged['meal_type'], 'lunch');
  });

  testWidgets('searches a food and logs it when the food DB is populated', (
    tester,
  ) async {
    if (!await api.hasFoodSearchResults('chicken')) {
      // No food data imported — nothing to search, so there is nothing to prove.
      return;
    }
    await api.cleanupTestMeals();
    final today = ApiTestHelper.isoDate();
    final before = await api.mealIdsOn(today);
    await launch(tester);
    await goToLog(tester);

    final search = find.byKey(TestKeys.logSearch);
    await tester.tap(search);
    await tester.enterText(search, 'chicken');
    await settle(tester, maxSeconds: 15);

    final first = find.byKey(TestKeys.foodResult(0));
    await reveal(tester, first);
    expect(first, findsOneWidget);
    await tester.tap(first);
    await settle(tester);
    await tester.tap(find.byKey(TestKeys.logSaveMeal));
    await settle(tester, maxSeconds: 15);

    await goToToday(tester);
    expect(find.byKey(TestKeys.todayEmpty), findsNothing);

    final added = (await api.mealIdsOn(today)).difference(before);
    expect(added, isNotEmpty);
    for (final id in added) {
      await api.deleteMeal(id);
    }
  });
}
