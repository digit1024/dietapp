import 'package:dietapp/core/auth/auth_provider.dart';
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

  testWidgets('redirects to the login screen without a token', (tester) async {
    await pumpApp(
      tester,
      meals: meals,
      authState: const AuthState(baseUrl: 'http://test.local'),
    );

    expect(find.byKey(TestKeys.loginScreen), findsOneWidget);
    expect(find.byKey(TestKeys.todayScreen), findsNothing);
  });

  testWidgets('lands on Today with a stored token', (tester) async {
    await pumpApp(tester, meals: meals);

    expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
    expect(find.byKey(TestKeys.loginScreen), findsNothing);
    verify(() => meals.getDailySummary(any())).called(1);
  });

  testWidgets('builds both the light and the dark theme', (tester) async {
    await pumpApp(tester, meals: meals);

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.theme?.brightness, Brightness.light);
    expect(app.darkTheme?.brightness, Brightness.dark);
    expect(app.themeMode, ThemeMode.system);
    expect(app.title, 'Diet Tracker');
  });
}
