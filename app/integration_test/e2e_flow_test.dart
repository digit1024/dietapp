import 'package:dietapp/core/config/test_keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/api_test_helper.dart';
import 'helpers/test_app.dart';

/// On-device e2e against a real server.
///
///   adb reverse tcp:8000 tcp:8000
///   ./scripts/run_e2e.sh device `<device-id>` http://127.0.0.1:8000
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final apiUrl = const String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8000',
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

  Future<void> launch(WidgetTester tester) async {
    await launchTestApp(
      tester,
      baseUrl: apiUrl,
      token: api.token,
      username: api.loggedInUsername,
    );
    await goToToday(tester);
    await waitForLoaded(tester);
  }

  testWidgets('shows an empty day when nothing is logged', (tester) async {
    await api.cleanupTestMeals();
    await launch(tester);

    await tester.tap(find.byKey(TestKeys.todayPrevDay));
    await settle(tester, maxSeconds: 15);

    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);
    expect(find.textContaining(ApiTestHelper.mealPrefix), findsNothing);
  });

  testWidgets('shows the day with its meals', (tester) async {
    await api.cleanupTestMeals();
    await api.createMeal(
      date: ApiTestHelper.isoDate(),
      mealName: '${ApiTestHelper.mealPrefix}TodayMeal',
      calories: 420,
      time: '12:30',
    );

    await launch(tester);

    await reveal(tester, find.text('${ApiTestHelper.mealPrefix}TodayMeal'));
    expect(find.text('${ApiTestHelper.mealPrefix}TodayMeal'), findsOneWidget);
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
    await settle(tester, maxSeconds: 15);
    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsNothing);
    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);

    await tester.tap(find.byKey(TestKeys.todayNextDay));
    await settle(tester, maxSeconds: 15);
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
    expect(find.byKey(TestKeys.weekChart), findsOneWidget);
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
    expect(find.text('${ApiTestHelper.mealPrefix}DeleteMe'), findsOneWidget);

    await tester.drag(tile, const Offset(-500, 0));
    await settle(tester, maxSeconds: 15);
    await tester.tap(find.byKey(TestKeys.deleteConfirm));
    await settle(tester, maxSeconds: 15);
    await waitForLoaded(tester);

    expect(find.text('${ApiTestHelper.mealPrefix}DeleteMe'), findsNothing);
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
    await settle(tester, maxSeconds: 15);

    await tester.enterText(
      find.byKey(TestKeys.manualName),
      '${ApiTestHelper.mealPrefix}Edited',
    );
    await tester.enterText(find.byKey(TestKeys.manualCalories), '555');
    await tester.enterText(find.byKey(TestKeys.manualProtein), '42');
    await tester.tap(find.byKey(TestKeys.editMealSave));
    await settle(tester, maxSeconds: 15);

    expect(find.text('${ApiTestHelper.mealPrefix}Edited'), findsOneWidget);
    // Scoped to the edited meal's tile: when the day holds only this meal the
    // group header total ALSO renders "555 kcal", so an unscoped
    // textContaining finder is ambiguous (same fix as the host e2e suite).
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
    await settle(tester, maxSeconds: 15);

    await reveal(tester, find.byKey(TestKeys.manualName));
    await tester.enterText(
      find.byKey(TestKeys.manualName),
      '${ApiTestHelper.mealPrefix}Manual',
    );
    await tester.enterText(find.byKey(TestKeys.manualCalories), '321');
    await tester.enterText(find.byKey(TestKeys.manualTime), '12:30');
    await tester.tap(find.byKey(TestKeys.manualSubmit));
    await settle(tester, maxSeconds: 15);

    final meals = await api.mealsOn(ApiTestHelper.isoDate());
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
      // The food table is empty on this server; there is nothing to search.
      return;
    }
    await api.cleanupTestMeals();
    final today = ApiTestHelper.isoDate();
    final before = await api.mealIdsOn(today);

    await launch(tester);
    await goToLog(tester);

    final search = find.byKey(TestKeys.logSearch);
    expect(search, findsOneWidget);
    await tester.tap(search);
    await tester.enterText(search, 'chicken');
    await settle(tester, maxSeconds: 20);

    final first = find.byKey(TestKeys.foodResult(0));
    await reveal(tester, first);
    expect(first, findsOneWidget);
    await tester.tap(first);
    await settle(tester, maxSeconds: 15);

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
