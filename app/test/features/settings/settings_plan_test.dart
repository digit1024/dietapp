import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/features/onboarding/profile_provider.dart';
import 'package:dietapp/features/settings/goals_screen.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

void main() {
  Future<void> pumpSettings(
    WidgetTester tester,
    FakeProfileRepository profile, {
    ProfileSeed? seed,
    bool settle = true,
  }) async {
    await pumpScreen(
      tester,
      const SettingsScreen(),
      profile: profile,
      profileSeed:
          seed ??
          const ProfileSeed(
            token: harnessToken,
            status: ProfileGateStatus.done,
          ),
      authState: const AuthState(
        baseUrl: 'http://test.local',
        token: harnessToken,
        username: 'admin',
        role: 'admin',
      ),
      settle: settle,
    );
  }

  testWidgets('shows the goal, rate/date and targets', (tester) async {
    await pumpSettings(tester, FakeProfileRepository());

    expect(find.byKey(TestKeys.settingsPlan), findsOneWidget);
    expect(find.text('Lose weight'), findsOneWidget);
    expect(find.textContaining('0.25 kg/week'), findsOneWidget);
    expect(find.textContaining('1720 kcal'), findsOneWidget);
    expect(find.byKey(TestKeys.settingsPlanUpdate), findsOneWidget);
    expect(find.byKey(TestKeys.settingsPlanReset), findsOneWidget);
  });

  testWidgets('a safety flag shows the maintenance/safety note', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      FakeProfileRepository(bundle: sampleSafetyOverrideBundle()),
    );

    expect(find.text('Maintenance'), findsOneWidget);
    expect(find.byKey(TestKeys.settingsPlanSafety), findsOneWidget);
    expect(
      find.text('Targets are managed by your maintenance plan.'),
      findsOneWidget,
    );
  });

  testWidgets('rate 0 is a no-deficit plan, not a 0 kg/week loss', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      FakeProfileRepository(bundle: sampleNoDeficitBundle()),
    );

    expect(find.textContaining('No calorie deficit'), findsWidgets);
    expect(find.textContaining('0 kg/week'), findsNothing);
    expect(find.text('Lose weight'), findsNothing);
    expect(find.textContaining('1200 kcal'), findsOneWidget);
  });

  testWidgets('the no-deficit floor is sex-specific', (tester) async {
    await pumpSettings(
      tester,
      FakeProfileRepository(
        bundle: sampleDoneBundle(
          sex: 'male',
          calorieGoal: 1500,
          effectiveRate: 0,
          projectedDate: null,
        ),
      ),
    );

    expect(find.textContaining('1,500 kcal safety floor'), findsOneWidget);
    expect(find.textContaining('1,200 kcal safety floor'), findsNothing);
  });

  testWidgets('a capped rate shows with two decimals', (tester) async {
    await pumpSettings(
      tester,
      FakeProfileRepository(
        bundle: sampleDoneBundle(
          effectiveRate: 0.45,
          projectedDate: '2027-06-28',
        ),
      ),
    );

    expect(find.textContaining('0.45 kg/week'), findsOneWidget);
    expect(find.textContaining('0.5 kg/week'), findsNothing);
  });

  testWidgets('shows loading rather than "No plan yet" during first sync', (
    tester,
  ) async {
    final profile = FakeProfileRepository()..fetchNeverCompletes = true;
    await pumpSettings(tester, profile, settle: false);
    await tester.pump();

    expect(find.byKey(TestKeys.settingsPlanLoading), findsOneWidget);
    expect(find.text('No plan yet'), findsNothing);

    // Let the real answer land so no indeterminate animation is left running.
    profile.fetchGate?.complete(sampleDoneBundle());
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.settingsPlan), findsOneWidget);
  });

  testWidgets('Update plan opens the prefilled edit flow', (tester) async {
    await pumpSettings(tester, FakeProfileRepository());

    await tapFinder(tester, find.byKey(TestKeys.settingsPlanUpdate));

    expect(find.text('stub:/onboarding'), findsOneWidget);
  });

  testWidgets('Reset setup confirms, clears the server state and routes', (
    tester,
  ) async {
    final profile = FakeProfileRepository();
    await pumpSettings(tester, profile);

    await tapFinder(tester, find.byKey(TestKeys.settingsPlanReset));
    expect(
      find.text('This removes your profile and current plan. Your meals stay.'),
      findsOneWidget,
    );
    await tapFinder(tester, find.byKey(TestKeys.settingsPlanResetConfirm));

    expect(profile.resetCalls, 1);
    expect(find.text('stub:/onboarding'), findsOneWidget);
  });

  testWidgets('a failed reset stays in Settings and shows the error', (
    tester,
  ) async {
    final profile = FakeProfileRepository()
      ..resetError = ApiException('Server returned 500');
    await pumpSettings(tester, profile);

    await tapFinder(tester, find.byKey(TestKeys.settingsPlanReset));
    await tapFinder(tester, find.byKey(TestKeys.settingsPlanResetConfirm));

    expect(profile.resetCalls, 1);
    expect(find.byKey(TestKeys.settingsScreen), findsOneWidget);
    expect(find.text('Server returned 500'), findsOneWidget);
    expect(find.text('stub:/onboarding'), findsNothing);
  });

  testWidgets('an unreachable plan check says so and offers Retry', (
    tester,
  ) async {
    final profile = FakeProfileRepository()
      ..fetchError = ApiException('Cannot reach the server (network or URL)');
    await pumpSettings(
      tester,
      profile,
      seed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.unknown,
      ),
    );

    expect(find.byKey(TestKeys.settingsPlanUnavailable), findsOneWidget);
    expect(find.textContaining("Can't load your plan"), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('a later offline sync keeps the known plan and flags it', (
    tester,
  ) async {
    final profile = FakeProfileRepository();
    await pumpSettings(tester, profile);
    expect(find.byKey(TestKeys.settingsPlanOffline), findsNothing);

    profile.fetchError = ApiException(
      'Cannot reach the server (network or URL)',
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(TestKeys.settingsScreen)),
    );
    await container.read(profileProvider.notifier).retry();
    await tester.pumpAndSettle();

    // The known plan stays visible, marked stale — never replaced by defaults.
    expect(find.byKey(TestKeys.settingsPlan), findsOneWidget);
    expect(find.byKey(TestKeys.settingsPlanOffline), findsOneWidget);
    expect(find.text('Lose weight'), findsOneWidget);
  });

  testWidgets('goals are disabled while a safety flag is set', (tester) async {
    await pumpScreen(
      tester,
      const GoalsScreen(),
      profile: FakeProfileRepository(bundle: sampleSafetyOverrideBundle()),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
    );

    expect(find.byKey(TestKeys.goalsSafetyBanner), findsOneWidget);
    expect(
      find.text('Targets are managed by your maintenance plan.'),
      findsOneWidget,
    );
    expect(
      tester.widget<TextField>(find.byKey(TestKeys.goalsCalories)).enabled,
      isFalse,
    );
    expect(
      tester.widget<TextField>(find.byKey(TestKeys.goalsProtein)).enabled,
      isFalse,
    );
    expect(
      tester.widget<FilledButton>(find.byKey(TestKeys.goalsSave)).onPressed,
      isNull,
    );
  });

  testWidgets('goals remain editable without a safety flag', (tester) async {
    await pumpScreen(
      tester,
      const GoalsScreen(),
      profile: FakeProfileRepository(),
      profileSeed: const ProfileSeed(
        token: harnessToken,
        status: ProfileGateStatus.done,
      ),
    );

    expect(find.byKey(TestKeys.goalsSafetyBanner), findsNothing);
    expect(
      tester.widget<TextField>(find.byKey(TestKeys.goalsCalories)).enabled,
      isTrue,
    );
    expect(
      tester.widget<FilledButton>(find.byKey(TestKeys.goalsSave)).onPressed,
      isNotNull,
    );
  });
}
