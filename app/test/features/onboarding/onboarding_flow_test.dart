import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/settings_repository.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/domain/models/user_profile.dart';
import 'package:dietapp/domain/models/user_settings.dart';
import 'package:dietapp/features/onboarding/onboarding_screen.dart';
import 'package:dietapp/features/onboarding/profile_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

ProfileDraft _completeDraft({
  String goalType = 'lose',
  String? sex = 'female',
  int? age = 32,
  List<String> safetyFlags = const [],
  bool safetyAnswered = true,
  double? goalWeightKg = 65,
  double? goalRate = 0.25,
  String activityLevel = 'light',
}) => ProfileDraft(
  goalType: goalType,
  sex: sex,
  age: age,
  safetyFlags: safetyFlags,
  safetyAnswered: safetyAnswered,
  heightCm: 168,
  weightKg: 72,
  goalWeightKg: goalWeightKg,
  goalRateKgPerWeek: goalRate,
  activityLevel: activityLevel,
  dietStyle: 'balanced',
);

void main() {
  late FakeProfileRepository profile;

  setUp(() {
    profile = FakeProfileRepository();
  });

  Future<void> pumpOnboarding(
    WidgetTester tester, {
    ProfileDraft? draft,
    bool edit = false,
    String? from,
    SettingsRepository? settings,
    FakeProfileRepository? repository,
  }) async {
    // The hero animates continuously; reduced motion keeps pumpAndSettle finite.
    useReducedMotion(tester);
    await pumpScreen(
      tester,
      OnboardingScreen(edit: edit, from: from),
      profile: repository ?? profile,
      profileSeed: ProfileSeed(
        token: harnessToken,
        status: edit ? ProfileGateStatus.done : ProfileGateStatus.pending,
      ),
      draft: draft,
      settings: settings,
    );
  }

  Future<void> tapNext(WidgetTester tester) async {
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));
  }

  Future<void> advanceToReveal(WidgetTester tester, {int maxTaps = 20}) async {
    for (var i = 0; i < maxTaps; i++) {
      if (find.byKey(TestKeys.onboardingStartTracking).evaluate().isNotEmpty) {
        return;
      }
      await tapNext(tester);
    }
  }

  testWidgets('sex is required and cannot be skipped', (tester) async {
    await pumpOnboarding(tester, draft: _completeDraft(sex: null));

    // A saved draft resumes at the first unanswered question: Sex.
    expect(find.byKey(TestKeys.onboardingSexFemale), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingNext))
          .onPressed,
      isNull,
    );

    await tapFinder(tester, find.byKey(TestKeys.onboardingSexFemale));
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingNext))
          .onPressed,
      isNotNull,
    );
    await tapNext(tester);

    expect(find.byKey(TestKeys.onboardingAge), findsOneWidget);
    expect(find.text('Step 3 of 11'), findsOneWidget);
  });

  testWidgets('safety "None of these" is exclusive with a flag', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _completeDraft(safetyAnswered: false));

    // Resumes at Safety: everything before it is answered.
    expect(find.byKey(TestKeys.onboardingSafetyNone), findsOneWidget);

    await tapFinder(
      tester,
      find.byKey(TestKeys.onboardingSafetyEatingDisorder),
    );
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(TestKeys.onboardingSafetyEatingDisorder),
          )
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<CheckboxListTile>(find.byKey(TestKeys.onboardingSafetyNone))
          .value,
      isFalse,
    );

    await tapFinder(tester, find.byKey(TestKeys.onboardingSafetyNone));
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(TestKeys.onboardingSafetyEatingDisorder),
          )
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<CheckboxListTile>(find.byKey(TestKeys.onboardingSafetyNone))
          .value,
      isTrue,
    );
  });

  testWidgets('a safety flag shows the maintenance override note', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      draft: _completeDraft(
        safetyFlags: const ['eating_disorder_history'],
        safetyAnswered: false,
      ),
    );

    expect(find.byKey(TestKeys.onboardingSafetyOverrideNote), findsOneWidget);
    expect(find.textContaining('maintenance plan'), findsOneWidget);
  });

  testWidgets('maintain skips goal weight and pace entirely', (tester) async {
    await pumpOnboarding(
      tester,
      draft: _completeDraft(
        goalType: 'maintain',
        goalWeightKg: null,
        goalRate: null,
      ),
    );

    for (var i = 0; i < 20; i++) {
      expect(find.byKey(TestKeys.onboardingGoalWeight), findsNothing);
      expect(find.byKey(TestKeys.onboardingPace025), findsNothing);
      if (find.byKey(TestKeys.onboardingStartTracking).evaluate().isNotEmpty) {
        break;
      }
      await tapNext(tester);
    }

    expect(find.byKey(TestKeys.onboardingStartTracking), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingReveal), findsOneWidget);
  });

  testWidgets('a safety override also skips goal weight and pace', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      draft: _completeDraft(safetyFlags: const ['pregnancy_breastfeeding']),
    );

    for (var i = 0; i < 20; i++) {
      expect(find.byKey(TestKeys.onboardingGoalWeight), findsNothing);
      expect(find.byKey(TestKeys.onboardingPace025), findsNothing);
      if (find.byKey(TestKeys.onboardingStartTracking).evaluate().isNotEmpty) {
        break;
      }
      await tapNext(tester);
    }

    expect(find.byKey(TestKeys.onboardingStartTracking), findsOneWidget);
    expect(find.textContaining('Maintenance'), findsWidgets);
  });

  testWidgets('reaching the reveal calls preview and shows the plan', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _completeDraft());
    await advanceToReveal(tester);

    expect(profile.previewCalls, 1);
    expect(find.byKey(TestKeys.onboardingReveal), findsOneWidget);
    expect(find.text('1720 kcal'), findsOneWidget);
    expect(find.textContaining('129 g protein'), findsOneWidget);
    expect(find.textContaining('24 g fiber'), findsOneWidget);
    expect(profile.lastPreviewBody?['goal_weight_kg'], 65);
    expect(profile.lastPreviewBody?['goal_rate_kg_per_week'], 0.25);
    expect(profile.lastPreviewBody?.containsKey('targets'), isFalse);
  });

  testWidgets('adjust targets re-runs preview and sends the custom targets', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _completeDraft());
    await advanceToReveal(tester);

    await tapFinder(tester, find.byKey(TestKeys.onboardingAdjustTargets));
    await enterTextAt(tester, TestKeys.onboardingAdjustCalories, '1800');
    await tapFinder(tester, find.byKey(TestKeys.onboardingAdjustApply));

    expect(profile.previewCalls, 2);
    expect(profile.lastPreviewBody?['targets'], isA<Map>());
    expect((profile.lastPreviewBody?['targets'] as Map)['calorie_goal'], 1800);

    await tapFinder(tester, find.byKey(TestKeys.onboardingStartTracking));
    expect(
      (profile.lastCompleteBody?['targets'] as Map?)?['calorie_goal'],
      1800,
    );
  });

  testWidgets('start tracking completes with the draft body and routes', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _completeDraft(), from: '/settings');
    await advanceToReveal(tester);

    await tapFinder(tester, find.byKey(TestKeys.onboardingStartTracking));

    expect(profile.completeCalls, 1);
    expect(profile.updateCalls, 0);
    final body = profile.lastCompleteBody!;
    expect(body['sex'], 'female');
    expect(body['age'], 32);
    expect(body['height_cm'], 168);
    expect(body['weight_kg'], 72);
    expect(body['activity_level'], 'light');
    expect(body['goal_type'], 'lose');
    expect(body['goal_weight_kg'], 65);
    expect(body['goal_rate_kg_per_week'], 0.25);
    expect(body['diet_style'], 'balanced');
    expect(body['safety_flags'], isEmpty);
    expect(body.containsKey('targets'), isFalse);
    // The completion returns to the preserved `from` path.
    expect(find.text('stub:/settings'), findsOneWidget);
  });

  testWidgets('a failed completion stays on the reveal with the error', (
    tester,
  ) async {
    profile.completeError = ApiException('Server returned 500');
    await pumpOnboarding(tester, draft: _completeDraft());
    await advanceToReveal(tester);

    await tapFinder(tester, find.byKey(TestKeys.onboardingStartTracking));

    expect(find.byKey(TestKeys.onboardingReveal), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingError), findsOneWidget);
    expect(find.text('Server returned 500'), findsOneWidget);
    expect(find.text('stub:/today'), findsNothing);
  });

  testWidgets('edit mode prefills and saves with PUT, returning to settings', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      edit: true,
      repository: profile..bundle = sampleDoneBundle(),
    );

    // Edit mode starts at Goal, so the goal cards are immediately visible.
    expect(find.byKey(TestKeys.onboardingGoalLose), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingNext))
          .onPressed,
      isNotNull,
    );

    await advanceToReveal(tester);
    await tapFinder(tester, find.byKey(TestKeys.onboardingStartTracking));

    expect(profile.updateCalls, 1);
    expect(profile.completeCalls, 0);
    expect(profile.lastUpdateBody?['goal_type'], 'lose');
    expect(find.text('stub:/settings'), findsOneWidget);
  });

  testWidgets('welcome writes the existing units preference', (tester) async {
    final settings = MockSettingsRepository();
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenAnswer(
      (invocation) async => UserSettings(
        preferences: UserPreferences.fromJson({
          ...const UserPreferences().toJson(),
          ...?(invocation.namedArguments[#preferences] as Map?)
              ?.cast<String, dynamic>(),
        }),
      ),
    );

    await pumpOnboarding(tester, settings: settings);

    await tapFinder(tester, find.byKey(TestKeys.onboardingUnitsImperial));
    await tapNext(tester);

    final captured = verify(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: captureAny(named: 'preferences'),
      ),
    ).captured;
    expect(captured.single, {'units': 'imperial'});
  });

  testWidgets('a failed units save shows an inline error, keeps the draft', (
    tester,
  ) async {
    final settings = MockSettingsRepository();
    when(() => settings.fetch()).thenAnswer((_) async => const UserSettings());
    when(
      () => settings.save(
        goals: any(named: 'goals'),
        preferences: any(named: 'preferences'),
      ),
    ).thenThrow(ApiException('Cannot reach the server (network or URL)'));

    await pumpOnboarding(tester, settings: settings);

    await tapFinder(tester, find.byKey(TestKeys.onboardingUnitsImperial));
    await tapNext(tester);

    expect(find.byKey(TestKeys.onboardingError), findsOneWidget);
    expect(
      find.text('Cannot reach the server (network or URL)'),
      findsOneWidget,
    );
    // The flow continued (the draft is not lost) and the choice is kept.
    expect(find.byKey(TestKeys.onboardingGoalLose), findsOneWidget);
  });

  testWidgets('a preview failure shows Retry and blocks Start tracking', (
    tester,
  ) async {
    profile.previewError = ApiException('Server returned 500');
    await pumpOnboarding(tester, draft: _completeDraft());
    await advanceToReveal(tester);

    expect(find.byKey(TestKeys.onboardingPreviewError), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingPreviewRetry), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingStartTracking))
          .onPressed,
      isNull,
    );
  });

  testWidgets('rate 0 is a no-deficit plan, not a 0 kg/week loss', (
    tester,
  ) async {
    profile.previewOverride = sampleNoDeficitPreview();
    await pumpOnboarding(tester, draft: _completeDraft());
    await advanceToReveal(tester);

    expect(find.textContaining('No calorie deficit'), findsWidgets);
    expect(find.textContaining('0 kg/week'), findsNothing);
    expect(find.textContaining('Lose weight'), findsNothing);
    expect(find.textContaining('1200 kcal'), findsOneWidget);
    // No safety flag is set, so manual targets remain available.
    expect(find.byKey(TestKeys.onboardingAdjustTargets), findsOneWidget);
  });

  testWidgets('the reveal shows a capped rate with two decimals', (
    tester,
  ) async {
    profile.previewOverride = samplePreviewBundle(
      effectiveRate: 0.45,
      projectedDate: '2027-06-28',
    );
    await pumpOnboarding(tester, draft: _completeDraft());
    await advanceToReveal(tester);

    expect(find.textContaining('0.45 kg/week'), findsOneWidget);
    expect(find.textContaining('0.5 kg/week'), findsNothing);
  });

  testWidgets('intentional maintain keeps Adjust and shows no override note', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      draft: _completeDraft(
        goalType: 'maintain',
        goalWeightKg: null,
        goalRate: null,
      ),
    );
    await advanceToReveal(tester);

    expect(find.text('Maintenance plan'), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingAdjustTargets), findsOneWidget);
    expect(
      find.textContaining("Calorie deficits aren't recommended"),
      findsNothing,
    );
    expect(
      find.textContaining("We're not setting a calorie deficit"),
      findsNothing,
    );
  });

  testWidgets('changing sex to male clears an emptied safety answer', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      draft: _completeDraft(
        sex: null,
        safetyFlags: const ['pregnancy_breastfeeding'],
        safetyAnswered: true,
      ),
    );
    // A saved draft with no sex resumes at Sex.
    expect(find.byKey(TestKeys.onboardingSexFemale), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingSexMale));

    // sex -> age -> safety
    await tapNext(tester);
    await tapNext(tester);

    expect(find.byKey(TestKeys.onboardingSafetyPregnancy), findsNothing);
    expect(
      tester
          .widget<CheckboxListTile>(find.byKey(TestKeys.onboardingSafetyNone))
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingNext))
          .onPressed,
      isNull,
    );
  });

  testWidgets('a lose intent is blocked below a BMI of 18.5 before preview', (
    tester,
  ) async {
    profile.bundle = sampleDoneBundle(weightKg: 48, goalWeightKg: 45);
    await pumpOnboarding(tester, edit: true, repository: profile);

    // Edit mode opens on Goal.
    expect(find.byKey(TestKeys.onboardingGoalLose), findsOneWidget);
    expect(
      find.textContaining('not available below a BMI of 18.5'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingNext))
          .onPressed,
      isNull,
    );
    expect(profile.previewCalls, 0);
  });

  testWidgets('goal weight is bounded to 30–300 kg', (tester) async {
    await pumpOnboarding(tester, draft: _completeDraft(goalWeightKg: 29));

    // The invalid goal weight is the first question that needs attention.
    expect(find.byKey(TestKeys.onboardingGoalWeight), findsOneWidget);
    expect(
      find.text('Choose a goal weight between 30 and 300 kg'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingNext))
          .onPressed,
      isNull,
    );
  });

  testWidgets('edit mode Back on Goal pops to the previous screen', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    useReducedMotion(tester);
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(
          path: '/settings',
          builder: (_, _) => const StubScreen('settings'),
        ),
        GoRoute(
          path: '/onboarding',
          builder: (_, _) => const OnboardingScreen(edit: true),
        ),
      ],
    );
    await tester.pumpWidget(
      wrapWithProviders(
        MaterialApp.router(theme: ThemeData.light(), routerConfig: router),
        profile: FakeProfileRepository(bundle: sampleDoneBundle()),
        profileSeed: const ProfileSeed(
          token: harnessToken,
          status: ProfileGateStatus.done,
        ),
      ),
    );
    await tester.pumpAndSettle();

    router.push('/onboarding?edit=1');
    await tester.pumpAndSettle();
    expect(find.byKey(TestKeys.onboardingGoalLose), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.onboardingBack));

    expect(find.text('settings'), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingUnitsMetric), findsNothing);
  });

  testWidgets('legacy accounts edit with PUT even without a profile row', (
    tester,
  ) async {
    profile.bundle = sampleLegacyBundle();
    profile.updateResponse = sampleDoneBundle();
    await pumpOnboarding(tester, edit: true, repository: profile);

    // Starts at Goal, not Welcome, with a blank draft (no profile row exists).
    expect(find.byKey(TestKeys.onboardingGoalLose), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingUnitsMetric), findsNothing);

    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalLose));
    await tapNext(tester); // sex
    await tapFinder(tester, find.byKey(TestKeys.onboardingSexFemale));
    await tapNext(tester); // age
    await enterTextAt(tester, TestKeys.onboardingAge, '32');
    await tapNext(tester); // safety
    await tapFinder(tester, find.byKey(TestKeys.onboardingSafetyNone));
    await tapNext(tester); // height
    await enterTextAt(tester, TestKeys.onboardingHeight, '168');
    await tapNext(tester); // weight
    await enterTextAt(tester, TestKeys.onboardingWeight, '72');
    await tapNext(tester); // goal weight (seeded default)
    expect(find.byKey(TestKeys.onboardingGoalWeight), findsOneWidget);
    await tapNext(tester); // pace (seeded default)
    await tapNext(tester); // activity
    await tapFinder(tester, find.byKey(TestKeys.onboardingActivityLight));
    await tapNext(tester); // diet style
    await tapNext(tester); // reveal

    expect(find.byKey(TestKeys.onboardingReveal), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.onboardingStartTracking));

    expect(profile.updateCalls, 1);
    expect(profile.completeCalls, 0);
    expect(find.text('stub:/settings'), findsOneWidget);
  });

  testWidgets('out-of-range custom targets stay in the dialog', (tester) async {
    await pumpOnboarding(tester, draft: _completeDraft());
    await advanceToReveal(tester);

    await tapFinder(tester, find.byKey(TestKeys.onboardingAdjustTargets));
    await enterTextAt(tester, TestKeys.onboardingAdjustCalories, '100');
    await tapFinder(tester, find.byKey(TestKeys.onboardingAdjustApply));

    expect(find.byKey(TestKeys.onboardingAdjustError), findsOneWidget);
    expect(find.textContaining('500 and 10,000'), findsOneWidget);

    // The macro bound is a separate branch: a valid calorie target must not
    // let an out-of-range gram value through.
    await enterTextAt(tester, TestKeys.onboardingAdjustCalories, '1800');
    await enterTextAt(tester, TestKeys.onboardingAdjustProtein, '1001');
    await tapFinder(tester, find.byKey(TestKeys.onboardingAdjustApply));

    expect(find.byKey(TestKeys.onboardingAdjustError), findsOneWidget);
    expect(find.textContaining('0 and 1,000'), findsOneWidget);

    await tapFinder(tester, find.byKey(TestKeys.onboardingAdjustCancel));
    expect(find.byKey(TestKeys.onboardingReveal), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingAdjustTargets), findsOneWidget);
  });

  testWidgets('a saved draft resumes at the first unanswered step', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _completeDraft(safetyAnswered: false));

    // Everything before Safety is answered, so it opens there rather than on
    // Welcome.
    expect(find.byKey(TestKeys.onboardingSafetyNone), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingUnitsMetric), findsNothing);
  });

  testWidgets('the no-deficit reveal floor is sex-specific', (tester) async {
    profile.previewOverride = sampleNoDeficitPreview();
    await pumpOnboarding(tester, draft: _completeDraft(sex: 'male'));
    await advanceToReveal(tester);

    expect(find.textContaining('1,500 kcal safety floor'), findsOneWidget);
    expect(find.textContaining('1,200 kcal safety floor'), findsNothing);
  });
}
