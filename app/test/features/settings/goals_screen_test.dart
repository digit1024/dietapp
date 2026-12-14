import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/user_settings.dart';
import 'package:dietapp/features/settings/goals_screen.dart';
import 'package:dietapp/features/settings/settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';

/// The B3 goals flow: the server is the source of truth, the device cache is
/// the offline fallback, and a failed save must surface instead of pretending
/// it succeeded.
void main() {
  late MockSettingsRepository settings;

  setUp(() {
    settings = MockSettingsRepository();
    registerFallbackValue(const Goals());
  });

  /// Mounts the GoalsScreen the way the app opens it: pushed on top of a
  /// root route (Settings does `context.push('/goals')`), so a successful
  /// save has somewhere to pop back to.
  Future<void> pumpGoals(WidgetTester tester, {Goals? cached}) async {
    SharedPreferences.setMockInitialValues({});
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const StubScreen('root')),
        GoRoute(path: '/goals', builder: (_, _) => const GoalsScreen()),
      ],
    );
    await tester.pumpWidget(
      wrapWithProviders(
        MaterialApp.router(theme: ThemeData.light(), routerConfig: router),
        settings: settings,
        goals: cached,
      ),
    );
    await tester.pumpAndSettle();
    router.push('/goals');
    await tester.pumpAndSettle();
  }

  testWidgets('loads the goals from the server', (tester) async {
    when(() => settings.fetch()).thenAnswer(
      (_) async =>
          const UserSettings(goals: Goals(calorieGoal: 2400, proteinGoal: 111)),
    );
    await pumpGoals(tester, cached: const Goals());

    verify(() => settings.fetch()).called(1);
    expect(fieldValue(tester, TestKeys.goalsCalories), '2400');
    expect(fieldValue(tester, TestKeys.goalsProtein), '111');
    expect(find.byKey(TestKeys.goalsOffline), findsNothing);
  });

  testWidgets(
    'falls back to the cache and shows an offline hint when the server '
    'is unreachable',
    (tester) async {
      // No statusCode = connectivity failure (ApiException.fromDioException
      // sets one only when the server answered).
      when(() => settings.fetch())
          .thenThrow(ApiException('Cannot reach the server (network or URL)'));
      await pumpGoals(tester, cached: const Goals(calorieGoal: 2200));

      // The cached goals stay on screen, flagged as stale/offline.
      expect(fieldValue(tester, TestKeys.goalsCalories), '2200');
      expect(find.byKey(TestKeys.goalsOffline), findsOneWidget);
      expect(find.textContaining('Offline'), findsOneWidget);
    },
  );

  testWidgets('saving writes to the server, then pops', (tester) async {
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenAnswer(
      (invocation) async => UserSettings(
        goals: invocation.namedArguments[#goals] as Goals? ?? const Goals(),
      ),
    );
    await pumpGoals(tester);

    await enterTextAt(tester, TestKeys.goalsCalories, '1800');
    await tapFinder(tester, find.byKey(TestKeys.goalsSave));

    final captured = verify(
      () => settings.save(
        goals: captureAny(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).captured;
    expect((captured.single as Goals).calorieGoal, 1800);
    expect(find.text('Goals saved'), findsOneWidget);
    expect(find.text('root'), findsOneWidget); // popped back
  });

  testWidgets('accepts a decimal comma in macro fields', (tester) async {
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenAnswer(
      (invocation) async => UserSettings(
        goals: invocation.namedArguments[#goals] as Goals? ?? const Goals(),
      ),
    );
    await pumpGoals(tester);

    await enterTextAt(tester, TestKeys.goalsProtein, '72,5');
    await tapFinder(tester, find.byKey(TestKeys.goalsSave));

    final captured = verify(
      () => settings.save(
        goals: captureAny(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).captured;
    expect((captured.single as Goals).proteinGoal, 72.5);
    expect(find.text('Goals saved'), findsOneWidget);
  });

  testWidgets('a failed save surfaces the error and does not pop', (
    tester,
  ) async {
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenThrow(ApiException('Server returned 500', statusCode: 500));
    await pumpGoals(tester);

    await enterTextAt(tester, TestKeys.goalsCalories, '1800');
    await tapFinder(tester, find.byKey(TestKeys.goalsSave));

    expect(find.byKey(TestKeys.goalsError), findsOneWidget);
    expect(find.text('Server returned 500'), findsOneWidget);
    expect(find.text('Goals saved'), findsNothing);
    expect(find.text('root'), findsNothing); // stayed on the screen
    // The provider kept the previously server-confirmed value: a failed save
    // is never applied locally as if it had succeeded.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(GoalsScreen)),
    );
    expect(container.read(goalsProvider).calorieGoal, 2000);
  });

  testWidgets('an offline save marks the settings stale', (tester) async {
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenThrow(ApiException('Cannot reach the server (network or URL)'));
    await pumpGoals(tester);

    await enterTextAt(tester, TestKeys.goalsCalories, '1800');
    await tapFinder(tester, find.byKey(TestKeys.goalsSave));

    expect(
      find.text('Cannot reach the server (network or URL)'),
      findsOneWidget,
    );
    expect(find.byKey(TestKeys.goalsOffline), findsOneWidget);
    expect(find.text('root'), findsNothing);
  });

  testWidgets('gibberish input is reported locally and never sent', (
    tester,
  ) async {
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    await pumpGoals(tester);

    await enterTextAt(tester, TestKeys.goalsCalories, 'abc');
    await tapFinder(tester, find.byKey(TestKeys.goalsSave));

    expect(find.byKey(TestKeys.goalsError), findsOneWidget);
    expect(find.text('Enter a number for every goal'), findsOneWidget);
    verifyNever(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    );
  });

  testWidgets('a server validation error is shown verbatim', (tester) async {
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenThrow(
      ApiException(
        'Request validation failed',
        code: 'validation_error',
        statusCode: 422,
      ),
    );
    await pumpGoals(tester);

    // 100 kcal is below the server's 500 floor: the 422 message surfaces.
    await enterTextAt(tester, TestKeys.goalsCalories, '100');
    await tapFinder(tester, find.byKey(TestKeys.goalsSave));

    expect(find.text('Request validation failed'), findsOneWidget);
    expect(find.byKey(TestKeys.goalsOffline), findsNothing); // server answered
    expect(find.text('root'), findsNothing);
  });
}
