import 'package:dietapp_mobile/core/config/test_keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/api_test_helper.dart';
import 'helpers/test_app.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final apiUrl = const String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:5000',
  );

  late ApiTestHelper api;

  setUpAll(() async {
    api = ApiTestHelper(apiUrl);
    await api.ensureHealthy();
  });

  tearDown(() async {
    await api.cleanupTestMeals();
  });

  Future<void> resetApp(WidgetTester tester) async {
    await launchTestApp(tester, baseUrl: apiUrl);
    await goToToday(tester);
  }

  testWidgets('shows empty day when no meals', (tester) async {
    await api.cleanupTestMeals();
    await resetApp(tester);

    await tester.tap(find.byKey(TestKeys.todayPrevDay));
    await tester.pumpAndSettle(const Duration(seconds: 4));

    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);
    expect(find.textContaining(ApiTestHelper.mealPrefix), findsNothing);
  });

  testWidgets('shows day with meals from API', (tester) async {
    await api.cleanupTestMeals();
    final id = await api.createMeal(
      date: ApiTestHelper.testDateWithMeals,
      mealName: '${ApiTestHelper.mealPrefix}Lunch',
      calories: 420,
      time: '12:30',
    );

    await resetApp(tester);

    // Move forward to test date (from real today — tap next many times is brittle)
    // Instead verify via pull: open app and check API-driven today; seed on TODAY
    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    await api.deleteMeal(id);
    final todayId = await api.createMeal(
      date: todayStr,
      mealName: '${ApiTestHelper.mealPrefix}TodayMeal',
      calories: 420,
      time: '12:30',
    );

    await resetApp(tester);
    expect(find.text('${ApiTestHelper.mealPrefix}TodayMeal'), findsOneWidget);
    expect(find.byKey(TestKeys.todayEmpty), findsNothing);

    await api.deleteMeal(todayId);
  });

  testWidgets('switches between dates', (tester) async {
    await api.cleanupTestMeals();
    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final todayId = await api.createMeal(
      date: todayStr,
      mealName: '${ApiTestHelper.mealPrefix}OnlyToday',
      calories: 100,
    );

    await resetApp(tester);
    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsOneWidget);

    await tester.tap(find.byKey(TestKeys.todayPrevDay));
    await tester.pumpAndSettle(const Duration(seconds: 4));

    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsNothing);
    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);

    await tester.tap(find.byKey(TestKeys.todayNextDay));
    await tester.pumpAndSettle(const Duration(seconds: 4));
    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsOneWidget);

    await api.deleteMeal(todayId);
  });

  testWidgets('shows weekly summary', (tester) async {
    await api.cleanupTestMeals();
    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    await api.createMeal(
      date: todayStr,
      mealName: '${ApiTestHelper.mealPrefix}Week',
      calories: 300,
    );

    await resetApp(tester);
    await goToWeek(tester);

    expect(find.byKey(TestKeys.weekScreen), findsOneWidget);
    expect(find.textContaining('kcal/day'), findsOneWidget);
  });

  testWidgets('deletes meal via swipe', (tester) async {
    await api.cleanupTestMeals();
    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final id = await api.createMeal(
      date: todayStr,
      mealName: '${ApiTestHelper.mealPrefix}DeleteMe',
      calories: 200,
    );

    await resetApp(tester);
    expect(find.text('${ApiTestHelper.mealPrefix}DeleteMe'), findsOneWidget);

    await tester.drag(
      find.byKey(TestKeys.mealDismissible(id)),
      const Offset(-500, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(TestKeys.deleteConfirm));
    await tester.pumpAndSettle(const Duration(seconds: 4));

    expect(find.text('${ApiTestHelper.mealPrefix}DeleteMe'), findsNothing);
    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);
  });

  testWidgets('updates meal via edit sheet', (tester) async {
    await api.cleanupTestMeals();
    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final id = await api.createMeal(
      date: todayStr,
      mealName: '${ApiTestHelper.mealPrefix}EditMe',
      calories: 200,
    );

    await resetApp(tester);
    await tester.tap(find.text('${ApiTestHelper.mealPrefix}EditMe'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(TestKeys.editMealName), '${ApiTestHelper.mealPrefix}Edited');
    await tester.enterText(find.byKey(TestKeys.editMealCalories), '555');
    await tester.tap(find.byKey(TestKeys.editMealSave));
    await tester.pumpAndSettle(const Duration(seconds: 5));

    expect(find.text('${ApiTestHelper.mealPrefix}Edited'), findsOneWidget);
    expect(find.text('555 kcal'), findsOneWidget);

    await api.deleteMeal(id);
  });

  testWidgets('searches food and adds meal when DB has foods', (tester) async {
    final hasFoods = await api.hasFoodSearchResults('chicken');
    if (!hasFoods) {
      // ignore: avoid_print
      print('SKIP: no food DB — run backend import:foods for full search e2e');
      return;
    }

    await api.cleanupTestMeals();
    await resetApp(tester);
    await goToLog(tester);

    final searchBar = find.byKey(TestKeys.logSearch);
    expect(searchBar, findsOneWidget);
    await tester.tap(searchBar);
    await tester.pumpAndSettle();
    await tester.enterText(searchBar, 'chicken');
    await tester.pumpAndSettle(const Duration(seconds: 6));

    final firstResult = find.byKey(TestKeys.foodResult(0));
    if (firstResult.evaluate().isEmpty) {
      fail('Expected food search results for chicken');
    }

    await tester.tap(firstResult);
    await tester.pumpAndSettle(const Duration(seconds: 4));

    await tester.tap(find.byKey(TestKeys.logSaveMeal));
    await tester.pumpAndSettle(const Duration(seconds: 6));

    await goToToday(tester);
    expect(find.byKey(TestKeys.todayEmpty), findsNothing);
    expect(find.byKey(TestKeys.todayMealCount), findsOneWidget);
  });
}
