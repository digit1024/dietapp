import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/weekly_summary.dart';
import 'package:dietapp/features/trends/trends_screen.dart';
import 'package:dietapp/widgets/charts.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

WeeklySummary _week({String endDate = '2026-12-09'}) {
  // Four days at or under the 2000 kcal goal, three above it.
  final calories = [1800, 2400, 1500, 2100, 1900, 2600, 1300];
  return WeeklySummary.fromJson({
    'end_date': endDate,
    'days': 7,
    'summaries': [
      for (var i = 0; i < calories.length; i++)
        {
          'date': '2026-12-0${i + 3}',
          'meal_count': 3,
          'total_calories': calories[i],
          'total_protein': 100,
          'total_carbs': 180,
          'total_fat': 55,
        },
    ],
    'averages': {
      'calories': 1942.86,
      'protein': 100,
      'carbs': 180,
      'fat': 55,
      'fiber': 21,
      'sugar': 48,
    },
  });
}

void main() {
  late MockMealRepository meals;

  setUp(() {
    meals = MockMealRepository();
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer((_) async => _week());
  });

  Future<void> pumpWeek(WidgetTester tester, {Goals? goals}) => pumpScreen(
    tester,
    const TrendsScreen(),
    meals: meals,
    goals: goals,
    weekEnd: DateTime(2026, 12, 9),
  );

  testWidgets('shows the average, the on-target count and the macro averages', (
    tester,
  ) async {
    await pumpWeek(tester);

    expect(find.byKey(TestKeys.weekAverages), findsOneWidget);
    expect(find.text('1943'), findsOneWidget); // AnimatedCount settles here
    expect(find.text('kcal / day avg'), findsOneWidget);
    expect(find.textContaining('4 of 7 days on target'), findsOneWidget);
    expect(find.text('100g'), findsOneWidget);
    expect(find.text('180g'), findsOneWidget);
    expect(find.text('55g'), findsOneWidget);
  });

  testWidgets('counts a day as on target when it is exactly at the goal', (
    tester,
  ) async {
    await pumpWeek(tester, goals: const Goals(calorieGoal: 1500));
    // Only 1500 (exactly on the goal) and 1300 are at or under it.
    expect(find.textContaining('2 of 7 days on target'), findsOneWidget);
  });

  testWidgets('draws one bar per day', (tester) async {
    await pumpWeek(tester);

    final chart = tester.widget<BarChart>(find.byType(BarChart));
    expect(find.byKey(TestKeys.weekChart), findsOneWidget);
    expect(chart.data.barGroups, hasLength(7));
    expect(chart.data.barGroups.map((g) => g.barRods.single.toY), [
      1800,
      2400,
      1500,
      2100,
      1900,
      2600,
      1300,
    ]);
    // The goal line is drawn across the chart.
    expect(chart.data.extraLinesData.horizontalLines.single.y, 2000);
  });

  testWidgets('steps back a week and refetches that range', (tester) async {
    await pumpWeek(tester);

    await tapFinder(tester, find.byKey(TestKeys.weekPrev));

    verify(() => meals.getWeeklySummary(endDate: '2026-12-09', days: 7))
        .called(1);
    verify(() => meals.getWeeklySummary(endDate: '2026-12-02', days: 7))
        .called(1);
  });

  testWidgets('drills into the day a bar belongs to', (tester) async {
    await pumpWeek(tester);

    final rect = tester.getRect(find.byKey(TestKeys.weekChart));
    // Bars are laid out inside the plot area, which starts after the axis
    // labels; the third of seven space-around groups is at (i + 0.5) / 7.
    final plotLeft = rect.left + WeeklyCalorieChart.leftAxisReserved;
    final plotWidth = rect.width - WeeklyCalorieChart.leftAxisReserved;
    final barCenter = plotLeft + plotWidth * (2.5 / 7);
    await tester.tapAt(Offset(barCenter, rect.bottom - 40));
    await tester.pumpAndSettle();

    expectRoutedToToday(tester);
  });

  testWidgets('offers a retry when the week cannot be loaded', (tester) async {
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenThrow(ApiException('Cannot reach the server (network or URL)'));
    await pumpWeek(tester);

    expect(find.text('Cannot load the week'), findsOneWidget);
    expect(
      find.text('Cannot reach the server (network or URL)'),
      findsOneWidget,
    );

    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer((_) async => _week());
    await tapFinder(tester, find.text('Retry'));
    expect(find.text('kcal / day avg'), findsOneWidget);
  });

  testWidgets('survives a week with no data at all', (tester) async {
    when(
      () => meals.getWeeklySummary(
        endDate: any(named: 'endDate'),
        days: any(named: 'days'),
      ),
    ).thenAnswer(
      (_) async =>
          WeeklySummary.fromJson({'end_date': '2026-12-09', 'days': 7}),
    );
    await pumpWeek(tester);

    expect(find.textContaining('0 of 0 days on target'), findsOneWidget);
    expect(find.byType(BarChart), findsOneWidget);
  });
}
