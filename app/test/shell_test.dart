import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'helpers/app_harness.dart';

void main() {
  late MockMealRepository meals;

  setUp(() {
    meals = MockMealRepository();
    when(() => meals.getDailySummary(any()))
        .thenAnswer((_) async => DailySummary.fromJson({'date': '2026-12-09'}));
  });

  testWidgets('uses a NavigationBar below the rail breakpoint', (tester) async {
    await pumpApp(tester, meals: meals, surface: const Size(460, 1000));

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byKey(TestKeys.navToday), findsOneWidget);
    expect(find.byKey(TestKeys.navLog), findsOneWidget);
    expect(find.byKey(TestKeys.navRecipes), findsOneWidget);
    expect(find.byKey(TestKeys.navWeek), findsOneWidget);
    expect(find.byKey(TestKeys.navSettings), findsOneWidget);
    // The Today branch keeps its quick-action button.
    expect(find.text('Log meal'), findsOneWidget);
  });

  testWidgets('uses a NavigationRail from 860px up', (tester) async {
    await pumpApp(tester, meals: meals, surface: const Size(1200, 900));

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail.destinations.map((d) => (d.label as Text).data), [
      'Today',
      'Log',
      'Recipes',
      'Week',
      'Settings',
    ]);
  });

  testWidgets('switches branches without losing the rail', (tester) async {
    await pumpApp(tester, meals: meals, surface: const Size(1200, 900));

    await tapFinder(tester, find.text('Week'));
    expect(find.byKey(TestKeys.weekScreen), findsOneWidget);
    expect(find.byType(NavigationRail), findsOneWidget);

    await tapFinder(tester, find.text('Log'));
    expect(find.byKey(TestKeys.logScreen), findsOneWidget);
  });
}
