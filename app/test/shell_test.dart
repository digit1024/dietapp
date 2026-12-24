import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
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
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer(
      (_) async =>
          WeeklySummary.fromJson({'end_date': '2026-12-09', 'days': 7}),
    );
  });

  testWidgets('uses a NavigationBar below the rail breakpoint', (tester) async {
    await pumpApp(tester, meals: meals, surface: const Size(460, 1000));

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byKey(TestKeys.navToday), findsOneWidget);
    expect(find.byKey(TestKeys.navRecipes), findsOneWidget);
    expect(find.byKey(TestKeys.navWeek), findsOneWidget);
    expect(find.byKey(TestKeys.navSettings), findsOneWidget);
    // UI pass: logging has ONE door (the slot "+"), so the duplicate doors are
    // gone — no Log tab, no "Log meal" FAB.
    expect(find.text('Log'), findsNothing);
    expect(find.text('Log meal'), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('the slot "+" opens the full-screen composer PAGE (the one '
      'logging door)', (tester) async {
    await pumpApp(tester, meals: meals, surface: const Size(460, 1000));
    await tapFinder(tester, find.byKey(TestKeys.groupAddSlot('lunch')));
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.composerSheet), findsOneWidget);
    // P9: a full-screen pushed route, not the ~92% sheet (the keyboard ate
    // every pixel of the sheet's list). And at zero items there is nothing
    // to save — the totals bar (with the save button) is absent entirely.
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byKey(TestKeys.composerTotalsBar), findsNothing);
  });

  testWidgets('scan has ONE entry: the composer header, never the app bar', (
    tester,
  ) async {
    await pumpApp(tester, meals: meals, surface: const Size(460, 1000));
    // Today's bar carries no scan action anymore.
    expect(find.byIcon(Icons.qr_code_scanner), findsNothing);
    await tapFinder(tester, find.byKey(TestKeys.groupAddSlot('lunch')));
    await tester.pumpAndSettle();
    // Inside the composer it is there exactly once.
    expect(find.byKey(TestKeys.composerScan), findsOneWidget);
  });

  testWidgets('uses a NavigationRail from 860px up', (tester) async {
    await pumpApp(tester, meals: meals, surface: const Size(1200, 900));

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail.destinations.map((d) => (d.label as Text).data), [
      'Today',
      'My Meals',
      'Week',
      'Settings',
    ]);
  });

  testWidgets('switches branches without losing the rail', (tester) async {
    await pumpApp(tester, meals: meals, surface: const Size(1200, 900));

    await tapFinder(tester, find.text('Week'));
    expect(find.byKey(TestKeys.weekScreen), findsOneWidget);
    expect(find.byType(NavigationRail), findsOneWidget);

    await tapFinder(tester, find.text('Settings'));
    expect(find.byKey(TestKeys.settingsScreen), findsOneWidget);
  });
}
