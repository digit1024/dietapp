import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/features/onboarding/onboarding_screen.dart';
import 'package:dietapp/features/onboarding/profile_provider.dart';
import 'package:dietapp/features/settings/goals_screen.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

void main() {
  testWidgets(
    'a manual goals save refreshes the plan; edit sends custom targets',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      setSurface(tester, const Size(460, 1200));
      useReducedMotion(tester);

      final profile = FakeProfileRepository();
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (_, _) => const StubScreen('root')),
          GoRoute(path: '/goals', builder: (_, _) => const GoalsScreen()),
          GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
          GoRoute(
            path: '/onboarding',
            builder: (_, _) => const OnboardingScreen(edit: true),
          ),
        ],
      );
      await tester.pumpWidget(
        wrapWithProviders(
          MaterialApp.router(theme: ThemeData.light(), routerConfig: router),
          profile: profile,
          profileSeed: const ProfileSeed(
            token: harnessToken,
            status: ProfileGateStatus.done,
          ),
        ),
      );
      await tester.pumpAndSettle();

      router.push('/goals');
      await tester.pumpAndSettle();

      // The server's plan will reflect the manual targets after the save.
      final custom = sampleDoneBundle(
        planSource: 'custom',
        calorieGoal: 1800,
        proteinGoal: 150,
        carbsGoal: 200,
        fatGoal: 65,
      );
      profile.bundle = custom;
      profile.updateResponse = custom;
      final fetchesBeforeSave = profile.fetchCalls;

      await enterTextAt(tester, TestKeys.goalsCalories, '1800');
      await tapFinder(tester, find.byKey(TestKeys.goalsSave));
      await tester.pumpAndSettle();
      expect(find.text('root'), findsOneWidget);
      // The save must refresh the profile bundle; otherwise Settings/edit mode
      // keep showing the pre-edit calculated plan.
      expect(profile.fetchCalls, greaterThan(fetchesBeforeSave));
      // Let the "Goals saved" snack bar expire before navigating on.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      // The refresh updated the profile bundle: Settings sees 1800, not 1720.
      router.push('/settings');
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.settingsPlan), findsOneWidget);
      expect(find.textContaining('1800 kcal'), findsWidgets);

      // A subsequent edit mode seeds its custom targets from the refreshed
      // bundle and submits them on PUT.
      router.push('/onboarding?edit=1');
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.onboardingGoalLose), findsOneWidget);
      for (var i = 0; i < 20; i++) {
        if (find
            .byKey(TestKeys.onboardingStartTracking)
            .evaluate()
            .isNotEmpty) {
          break;
        }
        await tapFinder(tester, find.byKey(TestKeys.onboardingNext));
      }
      expect(find.byKey(TestKeys.onboardingStartTracking), findsOneWidget);

      await tapFinder(tester, find.byKey(TestKeys.onboardingStartTracking));

      expect(profile.updateCalls, 1);
      expect(profile.completeCalls, 0);
      final targets = profile.lastUpdateBody?['targets'] as Map?;
      expect(targets?['calorie_goal'], 1800);
      expect(targets?['protein_goal'], 150);
      expect(targets?['carbs_goal'], 200);
      expect(targets?['fat_goal'], 65);
    },
  );
}
