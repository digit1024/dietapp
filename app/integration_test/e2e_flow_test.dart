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

    await openDay(tester, DateTime.now().subtract(const Duration(days: 1)));
    await settle(tester, maxSeconds: 15);

    expect(find.textContaining(ApiTestHelper.mealPrefix), findsNothing);
    expect(find.byKey(TestKeys.slotHeader('lunch')), findsOneWidget);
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

    await openDay(tester, DateTime.now().subtract(const Duration(days: 1)));
    await settle(tester, maxSeconds: 15);
    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsNothing);

    await openDay(tester, DateTime.now());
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

  testWidgets('updates a meal through the composer EDIT mode (P6b)', (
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
    // P6b: a tile tap EXPANDS the items panel; Edit opens the composer.
    await tester.tap(find.text('${ApiTestHelper.mealPrefix}EditMe'));
    await settle(tester);
    await reveal(tester, find.byKey(TestKeys.mealEdit(id)));
    await tester.tap(find.byKey(TestKeys.mealEdit(id)));
    // F2: poll for the sheet instead of a fixed settle — a slow POST/refresh
    // cannot make the next tap hit a stale tree.
    await waitFor(
      tester,
      find.byKey(TestKeys.composerSheet),
      reason: 'edit sheet',
    );

    // P9: edit mode AUTO-REVEALS the name (the stored meal has one) — no
    // disclosure tap needed here, unlike create mode.
    await tester.enterText(
      find.byKey(TestKeys.composerName),
      '${ApiTestHelper.mealPrefix}Edited',
    );
    // A composite record needs at least one item — this legacy flat meal has
    // none, so stage one by hand (100 g at 123 kcal/100).
    await reveal(tester, find.byKey(TestKeys.composerManualAdd));
    await tester.tap(find.byKey(TestKeys.composerManualAdd));
    await settle(tester);
    await tester.enterText(find.byKey(TestKeys.manualLineLabel), 'Beans');
    await tester.enterText(find.byKey(TestKeys.manualLineCalories), '123');
    await reveal(tester, find.byKey(TestKeys.manualLineAdd));
    await tester.tap(find.byKey(TestKeys.manualLineAdd));
    await settle(tester);
    await tester.tap(find.byKey(TestKeys.composerSave));
    await waitFor(
      tester,
      find.text('${ApiTestHelper.mealPrefix}Edited'),
      reason: 'the renamed tile after the PATCH round trip',
    );
    // Scoped to the edited tile: the group header would render "123 kcal"
    // too on a day holding only this meal.
    expect(
      find.descendant(
        of: find.byKey(TestKeys.mealTile(id)),
        matching: find.text('123 kcal'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('logs a meal by hand through the composer', (tester) async {
    await api.cleanupTestMeals();
    // P6c: seed a PRIOR meal so /foods/history has a signature to recall —
    // the v1-compat create lands as one composite item server-side.
    await api.createMeal(
      date: ApiTestHelper.isoDate(),
      mealName: '${ApiTestHelper.mealPrefix}HistorySeed',
      calories: 120,
    );
    await launch(tester);
    // UI pass: the composer opens from a day slot's "+" on Today — the old
    // "Log manually" mode is gone; the manual door is a composer line.
    await openComposer(tester);
    // P6c: the composer loads recall chips from GET /foods/history
    // on open — the earlier seeded meal's line must show WITHOUT typing.
    await waitFor(
      tester,
      find.byKey(TestKeys.composerRecentRow(0)),
      reason: 'the query-free history sections',
    );
    expect(find.text('RECENT'), findsOneWidget);
    // P9: create mode hides name/notes behind the disclosure — reveal first.
    await reveal(tester, find.byKey(TestKeys.composerDetailsToggle));
    await tester.tap(find.byKey(TestKeys.composerDetailsToggle));
    await settle(tester);
    await tester.enterText(
      find.byKey(TestKeys.composerName),
      '${ApiTestHelper.mealPrefix}Manual',
    );
    await reveal(tester, find.byKey(TestKeys.composerManualAdd));
    await tester.tap(find.byKey(TestKeys.composerManualAdd));
    await settle(tester);
    await tester.enterText(find.byKey(TestKeys.manualLineLabel), 'Hand soup');
    await tester.enterText(find.byKey(TestKeys.manualLineGrams), '100');
    await tester.enterText(find.byKey(TestKeys.manualLineCalories), '321');
    await reveal(tester, find.byKey(TestKeys.manualLineAdd));
    await tester.tap(find.byKey(TestKeys.manualLineAdd));
    await settle(tester);
    await tester.tap(find.byKey(TestKeys.composerSave));
    await waitFor(
      tester,
      find.byKey(TestKeys.loggedUndo),
      reason: 'the logged snack',
    );

    final summary = await api.getSummary(ApiTestHelper.isoDate());
    final meals = (summary['meals'] as List).cast<Map<String, dynamic>>();
    final logged = meals.firstWhere(
      (meal) =>
          (meal['name'] ?? meal['meal_name']) ==
          '${ApiTestHelper.mealPrefix}Manual',
    );
    expect((logged['calories'] as num).toDouble(), closeTo(321, 0.5));
  });

  testWidgets('logs a searched food through the composer when the food DB '
      'is populated', (tester) async {
    if (!await api.hasFoodSearchResults('chicken')) {
      // No food data imported — nothing to search, so there is nothing to
      // prove.
      return;
    }
    await api.cleanupTestMeals();
    final today = ApiTestHelper.isoDate();
    final before = await api.mealIdsOn(today);
    await launch(tester);
    await openComposer(tester);

    final search = find.byKey(TestKeys.composerSearch);
    await tester.tap(search);
    await tester.enterText(search, 'chicken');
    // F2: poll for the FIRST result row rather than a fixed settle.
    await waitFor(
      tester,
      find.byKey(TestKeys.composerFoodResult(0)),
      reason: 'search results for chicken',
    );

    final first = find.byKey(TestKeys.composerFoodResult(0));
    await reveal(tester, first);
    expect(first, findsOneWidget);
    // tap = expand IN PLACE with the default amount primed…
    await tester.tap(first);
    await settle(tester);
    final addButton = find
        .descendant(of: first, matching: find.text('Add'))
        .first;
    await reveal(tester, addButton);
    await tester.tap(addButton);
    await waitFor(tester, find.text('1 item ·'), reason: 'the staged line');
    await tester.tap(find.byKey(TestKeys.composerSave));
    await waitFor(
      tester,
      find.byKey(TestKeys.loggedUndo),
      reason: 'the logged snack',
    );

    final added = (await api.mealIdsOn(today)).difference(before);
    expect(added, isNotEmpty);
    for (final id in added) {
      await api.deleteMeal(id);
    }
  });
}
