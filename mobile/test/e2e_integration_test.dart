import 'package:dietapp_mobile/app.dart';
import 'package:dietapp_mobile/core/auth/auth_provider.dart';
import 'package:dietapp_mobile/core/auth/memory_auth_storage.dart';
import 'package:dietapp_mobile/core/config/test_keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:integration_test/integration_test.dart';

import '../integration_test/helpers/api_test_helper.dart';

/// Host-runnable integration tests (real API, full widget tree).
/// Run: flutter test test/e2e_integration_test.dart
/// Requires backend at API_BASE_URL (default http://127.0.0.1:5000).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final apiUrl = const String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:5000',
  );

  late ApiTestHelper api;

  setUpAll(() async {
    api = ApiTestHelper(apiUrl);
    await api.ensureHealthy();
  });

  tearDown(() async {
    await api.cleanupTestMeals();
  });

  testWidgets('shows empty day when no meals', (tester) async {
    await api.cleanupTestMeals();
    await launchApp(tester, apiUrl);
    await tester.tap(find.byKey(TestKeys.todayPrevDay));
    await _settle(tester);
    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);
  });

  testWidgets('shows day with meals', (tester) async {
    await api.cleanupTestMeals();
    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final id = await api.createMeal(
      date: todayStr,
      mealName: '${ApiTestHelper.mealPrefix}TodayMeal',
      calories: 420,
    );
    await launchApp(tester, apiUrl);
    expect(find.text('${ApiTestHelper.mealPrefix}TodayMeal'), findsOneWidget);
    await api.deleteMeal(id);
  });

  testWidgets('switches between dates', (tester) async {
    await api.cleanupTestMeals();
    final today = DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final id = await api.createMeal(
      date: todayStr,
      mealName: '${ApiTestHelper.mealPrefix}OnlyToday',
      calories: 100,
    );
    await launchApp(tester, apiUrl);
    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsOneWidget);
    await tester.tap(find.byKey(TestKeys.todayPrevDay));
    await _settle(tester);
    expect(find.byKey(TestKeys.todayEmpty), findsOneWidget);
    await tester.tap(find.byKey(TestKeys.todayNextDay));
    await _settle(tester);
    expect(find.text('${ApiTestHelper.mealPrefix}OnlyToday'), findsOneWidget);
    await api.deleteMeal(id);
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
    await launchApp(tester, apiUrl);
    await _tapNav(tester, TestKeys.navWeek, 'Week');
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
    await launchApp(tester, apiUrl);
    await tester.drag(
      find.byKey(TestKeys.mealDismissible(id)),
      const Offset(-500, 0),
    );
    await _settle(tester);
    await tester.tap(find.byKey(TestKeys.deleteConfirm));
    await _settle(tester);
    expect(find.text('${ApiTestHelper.mealPrefix}DeleteMe'), findsNothing);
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
    await launchApp(tester, apiUrl);
    await tester.tap(find.text('${ApiTestHelper.mealPrefix}EditMe'));
    await _settle(tester);
    await tester.enterText(
      find.byKey(TestKeys.editMealName),
      '${ApiTestHelper.mealPrefix}Edited',
    );
    await tester.enterText(find.byKey(TestKeys.editMealCalories), '555');
    await tester.tap(find.byKey(TestKeys.editMealSave));
    await _settle(tester);
    expect(find.text('${ApiTestHelper.mealPrefix}Edited'), findsOneWidget);
    await api.deleteMeal(id);
  });

  testWidgets('searches food and adds meal when DB has foods', (tester) async {
    if (!await api.hasFoodSearchResults('chicken')) {
      return;
    }
    await api.cleanupTestMeals();
    await launchApp(tester, apiUrl);
    await _tapNav(tester, TestKeys.navLog, 'Log');
    final search = find.byKey(TestKeys.logSearch);
    await tester.tap(search);
    await tester.enterText(search, 'chicken');
    await _settle(tester, maxSeconds: 15);
    final first = find.byKey(TestKeys.foodResult(0));
    expect(first, findsOneWidget);
    await tester.tap(first);
    await _settle(tester);
    await tester.tap(find.byKey(TestKeys.logSaveMeal));
    await _settle(tester, maxSeconds: 15);
    await _goToday(tester);
    expect(find.byKey(TestKeys.todayEmpty), findsNothing);
  });
}

Future<void> _settle(WidgetTester tester, {int maxSeconds = 10}) async {
  try {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 200),
      EnginePhase.sendSemanticsUpdate,
      Duration(seconds: maxSeconds),
    );
  } catch (_) {
    await tester.pump(const Duration(seconds: 1));
  }
}

Future<void> _tapNav(WidgetTester tester, Key key, String label) async {
  final byKey = find.byKey(key);
  if (byKey.evaluate().isNotEmpty) {
    await tester.tap(byKey);
  } else {
    await tester.tap(find.text(label));
  }
  await _settle(tester);
}

Future<void> _goToday(WidgetTester tester) async {
  await _tapNav(tester, TestKeys.navToday, 'Today');
}

Future<void> launchApp(WidgetTester tester, String apiUrl) async {
  final storage = MemoryAuthStorage(baseUrl: apiUrl);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authStorageProvider.overrideWithValue(storage),
      ],
      child: const DietApp(),
    ),
  );
  await _settle(tester);
  await _goToday(tester);
  await _waitForTodayLoaded(tester);
}

Future<void> _waitForTodayLoaded(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      return;
    }
    await tester.pump(const Duration(milliseconds: 500));
  }
}
