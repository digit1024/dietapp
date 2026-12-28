import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/user_profile.dart';
import 'package:dietapp/features/onboarding/onboarding_provider.dart';
import 'package:dietapp/features/onboarding/onboarding_screen.dart';
import 'package:dietapp/features/onboarding/profile_provider.dart';
import 'package:dietapp/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

ProfileDraft _draft({
  String goalType = 'lose',
  String? sex = 'female',
  int? age = 32,
  List<String> safetyFlags = const [],
  bool safetyAnswered = true,
  double? weightKg = 72,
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
  weightKg: weightKg,
  goalWeightKg: goalWeightKg,
  goalRateKgPerWeek: goalRate,
  activityLevel: activityLevel,
  dietStyle: 'balanced',
);

const _illustrations = [
  'welcome_plate',
  'goal_paths',
  'sex_pair',
  'age_cake',
  'safety_shield',
  'height_ruler',
  'weight_scale',
  'goal_weight_target',
  'pace_gauge',
  'activity_shoe',
  'diet_plate',
  'reveal_celebration',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeProfileRepository profile;

  setUp(() {
    profile = FakeProfileRepository();
  });

  Future<void> pumpOnboarding(
    WidgetTester tester, {
    ProfileDraft? draft,
    Brightness brightness = Brightness.light,
    bool reduceMotion = true,
    bool settle = true,
    bool edit = false,
    Size surface = const Size(460, 1200),
    FakeProfileRepository? repository,
  }) async {
    SharedPreferences.setMockInitialValues({});
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduceMotion);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    setSurface(tester, surface);
    if (draft != null) {
      await const OnboardingDraftStore().save(harnessToken, draft);
    }

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => OnboardingScreen(edit: edit),
        ),
        GoRoute(
          path: '/today',
          builder: (_, _) => const StubScreen('stub:/today'),
        ),
        GoRoute(
          path: '/settings',
          builder: (_, _) => const StubScreen('stub:/settings'),
        ),
      ],
    );
    await tester.pumpWidget(
      wrapWithProviders(
        MaterialApp.router(
          theme: themeData(brightness: brightness),
          routerConfig: router,
        ),
        profile: repository ?? profile,
        profileSeed: const ProfileSeed(
          token: harnessToken,
          status: ProfileGateStatus.done,
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  test('every onboarding step maps to its illustration', () {
    expect(onboardingIllustrationName(OnboardingStep.welcome), 'welcome_plate');
    expect(onboardingIllustrationName(OnboardingStep.goal), 'goal_paths');
    expect(onboardingIllustrationName(OnboardingStep.sex), 'sex_pair');
    expect(onboardingIllustrationName(OnboardingStep.age), 'age_cake');
    expect(onboardingIllustrationName(OnboardingStep.safety), 'safety_shield');
    expect(onboardingIllustrationName(OnboardingStep.height), 'height_ruler');
    expect(onboardingIllustrationName(OnboardingStep.weight), 'weight_scale');
    expect(
      onboardingIllustrationName(OnboardingStep.goalWeight),
      'goal_weight_target',
    );
    expect(onboardingIllustrationName(OnboardingStep.pace), 'pace_gauge');
    expect(
      onboardingIllustrationName(OnboardingStep.activity),
      'activity_shoe',
    );
    expect(onboardingIllustrationName(OnboardingStep.dietStyle), 'diet_plate');
    expect(
      onboardingIllustrationName(OnboardingStep.reveal),
      'reveal_celebration',
    );
  });

  testWidgets('the hero picks the light or dark asset for the current step', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft(sex: null));

    // A saved draft with no sex resumes at the Sex step.
    expect(find.byKey(TestKeys.onboardingHero), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('assets/illustrations/onboarding/light/sex_pair.svg'),
      ),
      findsOneWidget,
    );

    await pumpOnboarding(
      tester,
      draft: _draft(sex: null),
      brightness: Brightness.dark,
    );
    expect(
      find.byKey(
        const ValueKey('assets/illustrations/onboarding/dark/sex_pair.svg'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the top bar shows the step counter and progress fill', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft(sex: null));

    expect(find.text('Step 2 of 11'), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(TestKeys.onboardingProgressBar),
    );
    expect(bar.value, closeTo(2 / 11, 0.0001));

    await tapFinder(tester, find.byKey(TestKeys.onboardingSexFemale));
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    expect(find.text('Step 3 of 11'), findsOneWidget);
    final nextBar = tester.widget<LinearProgressIndicator>(
      find.byKey(TestKeys.onboardingProgressBar),
    );
    expect(nextBar.value, closeTo(3 / 11, 0.0001));
  });

  testWidgets('the revealed plan says it is an estimate, not medical advice', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft());

    final note = find.byKey(TestKeys.onboardingHealthNote);
    expect(note, findsOneWidget);
    expect(tester.widget<Text>(note).data, contains('not medical advice'));
  });

  testWidgets('reduced motion skips confetti and shows the final count', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft());

    expect(find.byKey(TestKeys.onboardingReveal), findsOneWidget);
    expect(find.text('1720 kcal'), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingConfetti), findsNothing);
  });

  testWidgets('count-up starts at zero, ends at the plan value, confetti runs', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      draft: _draft(),
      reduceMotion: false,
      settle: false,
    );

    // Advance the bootstrap + preview until the reveal content exists.
    for (
      var i = 0;
      i < 80 &&
          find.byKey(TestKeys.onboardingRevealCalories).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(find.byKey(TestKeys.onboardingRevealCalories), findsOneWidget);
    final first = tester
        .widget<Text>(find.byKey(TestKeys.onboardingRevealCalories))
        .data;
    expect(first, '0 kcal');
    expect(find.byKey(TestKeys.onboardingConfetti), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('1720 kcal'), findsOneWidget);

    // Unmount so the hero's continuous drift does not leak into the next test.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the weight slider is hidden until a value exists', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft(weightKg: null));

    // A saved draft without a weight resumes at the Weight step.
    expect(find.byKey(TestKeys.onboardingWeight), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingWeightSlider), findsNothing);
    expect(
      tester
          .widget<IconButton>(
            find.descendant(
              of: find.byKey(TestKeys.onboardingWeightIncrease),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );

    await enterTextAt(tester, TestKeys.onboardingWeight, '70');

    expect(find.byKey(TestKeys.onboardingWeightSlider), findsOneWidget);
    final slider = tester.widget<Slider>(
      find.descendant(
        of: find.byKey(TestKeys.onboardingWeightSlider),
        matching: find.byType(Slider),
      ),
    );
    expect(slider.min, 35);
    expect(slider.max, 200);
    expect(slider.divisions, 330);
  });

  testWidgets('the goal-weight slider is bounded to the healthy range', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft(goalWeightKg: null));

    // A saved lose draft without a goal weight resumes at the Goal weight step.
    expect(find.byKey(TestKeys.onboardingGoalWeight), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingGoalWeightSlider), findsNothing);

    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '65');

    expect(find.byKey(TestKeys.onboardingHealthyRange), findsOneWidget);
    final slider = tester.widget<Slider>(
      find.descendant(
        of: find.byKey(TestKeys.onboardingGoalWeightSlider),
        matching: find.byType(Slider),
      ),
    );
    // Lose: healthy minimum for 168 cm (BMI 18.5) up to just below the
    // current 72 kg, so the slider cannot emit the current weight itself.
    final healthyMin = 18.5 * (1.68 * 1.68);
    expect(slider.min, closeTo(healthyMin, 0.05));
    expect(slider.max, closeTo(72 - 0.5, 1e-9));

    // The upper endpoint is a value the validator accepts.
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '71.5');
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingNext))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('all illustrations are bundled but contact sheets are not', (
    tester,
  ) async {
    for (final theme in ['light', 'dark']) {
      for (final name in _illustrations) {
        final data = await rootBundle.load(
          'assets/illustrations/onboarding/$theme/$name.svg',
        );
        expect(data.lengthInBytes, greaterThan(0));
      }
    }
    // Contact sheets live beside the light/dark folders, not inside them, so
    // they must stay out of the bundle.
    for (final sheet in ['preview-light.svg', 'preview-dark.svg']) {
      expect(
        () => rootBundle.load('assets/illustrations/onboarding/$sheet'),
        throwsA(isA<FlutterError>()),
        reason: '$sheet must not be bundled',
      );
    }
  });

  // ---------------------------------------------------------------------------
  // Layout at the two target viewports (390x844 phone, 1100x800 desktop).
  // ---------------------------------------------------------------------------

  testWidgets('the wizard lays out at 390x844 without overflow', (
    tester,
  ) async {
    const size = Size(390, 844);
    final cases =
        <
          ({
            String name,
            ProfileDraft? draft,
            Finder body,
            Finder title,
            Key cta,
          })
        >[
          (
            name: 'welcome',
            draft: null,
            body: find.byKey(TestKeys.onboardingUnitsMetric),
            title: find.text('Welcome'),
            cta: TestKeys.onboardingNext,
          ),
          (
            name: 'weight (empty)',
            draft: _draft(weightKg: null),
            body: find.byKey(TestKeys.onboardingWeight),
            title: find.text('Current weight'),
            cta: TestKeys.onboardingNext,
          ),
          (
            name: 'reveal',
            draft: _draft(),
            body: find.byKey(TestKeys.onboardingReveal),
            title: find.text('Your daily plan'),
            cta: TestKeys.onboardingStartTracking,
          ),
        ];

    for (final c in cases) {
      await pumpOnboarding(tester, draft: c.draft, surface: size);

      expect(
        find.byKey(TestKeys.onboardingScreen),
        findsOneWidget,
        reason: '${c.name}: screen',
      );
      expect(
        find.byKey(TestKeys.onboardingProgress),
        findsOneWidget,
        reason: '${c.name}: counter',
      );
      expect(
        find.byKey(TestKeys.onboardingProgressBar),
        findsOneWidget,
        reason: '${c.name}: progress bar',
      );
      expect(
        find.byKey(TestKeys.onboardingHero),
        findsOneWidget,
        reason: '${c.name}: hero',
      );
      expect(c.title, findsWidgets, reason: '${c.name}: title');
      expect(c.body, findsOneWidget, reason: '${c.name}: body content');

      final hero = tester.getRect(find.byKey(TestKeys.onboardingHero));
      final body = tester.getRect(c.body);
      // Narrow layout stacks the hero above the scrolling question.
      expect(
        hero.height,
        closeTo(220, 0.5),
        reason: '${c.name}: narrow hero height',
      );
      expect(
        hero.bottom,
        lessThanOrEqualTo(body.top + 0.5),
        reason: '${c.name}: hero above the question',
      );

      final cta = find.byKey(c.cta);
      expect(cta, findsOneWidget, reason: '${c.name}: CTA present');
      // Hit-testing proves nothing (keyboard, hero, overlay) covers the CTA.
      expect(
        cta.hitTestable(),
        findsOneWidget,
        reason: '${c.name}: CTA tappable',
      );
      final ctaRect = tester.getRect(cta);
      expect(
        ctaRect.left,
        greaterThanOrEqualTo(0),
        reason: '${c.name}: CTA left',
      );
      expect(
        ctaRect.right,
        lessThanOrEqualTo(size.width),
        reason: '${c.name}: CTA right',
      );
      expect(
        ctaRect.top,
        greaterThanOrEqualTo(0),
        reason: '${c.name}: CTA top',
      );
      expect(
        ctaRect.bottom,
        lessThanOrEqualTo(size.height),
        reason: '${c.name}: CTA bottom',
      );
      expect(
        tester.takeException(),
        isNull,
        reason: '${c.name}: no layout exception',
      );
    }
  });

  testWidgets('the wizard lays out at 1100x800 with the hero beside the copy', (
    tester,
  ) async {
    const size = Size(1100, 800);
    final cases =
        <
          ({
            String name,
            ProfileDraft? draft,
            Finder body,
            Finder title,
            Key cta,
          })
        >[
          (
            name: 'welcome',
            draft: null,
            body: find.byKey(TestKeys.onboardingUnitsMetric),
            title: find.text('Welcome'),
            cta: TestKeys.onboardingNext,
          ),
          (
            name: 'weight (empty)',
            draft: _draft(weightKg: null),
            body: find.byKey(TestKeys.onboardingWeight),
            title: find.text('Current weight'),
            cta: TestKeys.onboardingNext,
          ),
          (
            name: 'reveal',
            draft: _draft(),
            body: find.byKey(TestKeys.onboardingReveal),
            title: find.text('Your daily plan'),
            cta: TestKeys.onboardingStartTracking,
          ),
        ];

    for (final c in cases) {
      await pumpOnboarding(tester, draft: c.draft, surface: size);

      expect(find.byKey(TestKeys.onboardingProgress), findsOneWidget);
      expect(find.byKey(TestKeys.onboardingProgressBar), findsOneWidget);
      expect(find.byKey(TestKeys.onboardingHero), findsOneWidget);
      expect(c.title, findsWidgets, reason: '${c.name}: title');
      expect(c.body, findsOneWidget, reason: '${c.name}: body content');

      final hero = tester.getRect(find.byKey(TestKeys.onboardingHero));
      final body = tester.getRect(c.body);
      expect(
        hero.height,
        closeTo(320, 0.5),
        reason: '${c.name}: wide hero height',
      );
      // Desktop is a row: the hero column sits entirely left of the copy.
      expect(
        hero.right,
        lessThanOrEqualTo(body.left + 0.5),
        reason: '${c.name}: hero beside the copy',
      );

      final cta = find.byKey(c.cta);
      expect(
        cta.hitTestable(),
        findsOneWidget,
        reason: '${c.name}: CTA tappable',
      );
      final ctaRect = tester.getRect(cta);
      expect(
        ctaRect.right,
        lessThanOrEqualTo(size.width),
        reason: '${c.name}: CTA right',
      );
      expect(
        ctaRect.bottom,
        lessThanOrEqualTo(size.height),
        reason: '${c.name}: CTA bottom',
      );
      expect(tester.takeException(), isNull, reason: '${c.name}: no overflow');
    }
  });

  testWidgets('the keyboard collapses the hero and keeps the CTA above it', (
    tester,
  ) async {
    const size = Size(390, 844);
    const keyboard = 300.0;
    await pumpOnboarding(tester, draft: _draft(weightKg: null), surface: size);
    await enterTextAt(tester, TestKeys.onboardingWeight, '72');
    expect(find.byKey(TestKeys.onboardingWeightSlider), findsOneWidget);

    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // The hero shrinks to make room for the keyboard.
    expect(
      tester.getSize(find.byKey(TestKeys.onboardingHero)).height,
      closeTo(120, 0.5),
    );
    final cta = find.byKey(TestKeys.onboardingNext);
    expect(cta.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(cta).bottom,
      lessThanOrEqualTo(size.height - keyboard + 0.5),
      reason: 'CTA must sit above the on-screen keyboard',
    );
  });

  // ---------------------------------------------------------------------------
  // Reduced motion
  // ---------------------------------------------------------------------------

  testWidgets('reduced motion leaves no continuously scheduled frames', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft(weightKg: null));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);

    await pumpOnboarding(tester, draft: _draft());
    expect(find.byKey(TestKeys.onboardingConfetti), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(find.text('1720 kcal'), findsOneWidget);
    // Reduced motion renders every macro chip at full opacity immediately.
    for (final label in [
      '129 g protein',
      '170 g carbs',
      '58 g fat',
      '24 g fiber',
    ]) {
      expect(find.textContaining(label), findsOneWidget);
      final opacities = tester
          .widgetList<Opacity>(
            find.ancestor(
              of: find.textContaining(label),
              matching: find.byType(Opacity),
            ),
          )
          .where((o) => o.opacity < 1);
      expect(opacities, isEmpty, reason: '$label should not animate');
    }
  });

  testWidgets('the count-up lands on the server value, not a constant', (
    tester,
  ) async {
    final repository = FakeProfileRepository(
      previewBundle: samplePreviewBundle(calorieGoal: 2345),
    );
    await pumpOnboarding(
      tester,
      draft: _draft(),
      reduceMotion: false,
      settle: false,
      repository: repository,
    );
    await _pumpUntil(tester, find.byKey(TestKeys.onboardingRevealCalories));

    expect(find.byKey(TestKeys.onboardingConfetti), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(TestKeys.onboardingRevealCalories)).data,
      '0 kcal',
    );
    await tester.pump(const Duration(milliseconds: 750));
    expect(find.text('2345 kcal'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('macro chips stagger in and finish fully opaque', (tester) async {
    await pumpOnboarding(
      tester,
      draft: _draft(),
      reduceMotion: false,
      settle: false,
    );
    await _pumpUntil(tester, find.byKey(TestKeys.onboardingRevealCalories));

    double opacity(String label) => tester
        .widget<Opacity>(
          find
              .ancestor(
                of: find.textContaining(label),
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;

    // Frame-by-frame pumping lets each delayed timer start its own controller,
    // so the 0/60/120/180 ms offsets stay distinct (a single long pump would
    // start every ticker on the same frame).
    for (var i = 0; i < 9; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final protein = opacity('g protein');
    final carbs = opacity('g carbs');
    final fat = opacity('g fat');
    final fiber = opacity('g fiber');
    expect(
      protein,
      greaterThan(carbs),
      reason: 'the first chip leads the stagger',
    );
    expect(carbs, greaterThan(fat));
    expect(fat, greaterThan(fiber));
    expect(protein, greaterThan(0));

    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (final label in ['g protein', 'g carbs', 'g fat', 'g fiber']) {
      expect(opacity(label), closeTo(1, 0.001));
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('confetti is excluded from semantics and ignores pointers', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      draft: _draft(),
      reduceMotion: false,
      settle: false,
    );
    await _pumpUntil(tester, find.byKey(TestKeys.onboardingRevealCalories));

    final confetti = find.byKey(TestKeys.onboardingConfetti);
    expect(confetti, findsOneWidget);
    expect(
      find.ancestor(of: confetti, matching: find.byType(IgnorePointer)),
      findsWidgets,
    );
    expect(
      find.ancestor(of: confetti, matching: find.byType(ExcludeSemantics)),
      findsWidgets,
    );
    // The celebration must not eat a tap meant for the reveal.
    final reveal = find.byKey(TestKeys.onboardingReveal);
    expect(reveal.hitTestable(), findsOneWidget);

    // One-shot: the controller runs to 1 and then stays there. A looping
    // celebration would wrap `progress` back below 1 on the later pump.
    CustomPaint confettiPaint() => tester.widget<CustomPaint>(
      find.descendant(of: confetti, matching: find.byType(CustomPaint)),
    );
    await tester.pump(const Duration(milliseconds: 16)); // first ticker frame
    await tester.pump(const Duration(milliseconds: 950));
    expect((confettiPaint().painter as dynamic).progress, closeTo(1, 0.001));
    await tester.pump(const Duration(milliseconds: 600));
    expect((confettiPaint().painter as dynamic).progress, closeTo(1, 0.001));
    await tester.pumpWidget(const SizedBox());
  });

  // ---------------------------------------------------------------------------
  // Inputs: steppers, bounds, decimal comma
  // ---------------------------------------------------------------------------

  testWidgets(
    'the weight steppers step from the value and clamp at 30–300 kg',
    (tester) async {
      await pumpOnboarding(tester, draft: _draft(weightKg: null));

      // With no value both steppers are disabled and the slider is absent.
      expect(find.byKey(TestKeys.onboardingWeightSlider), findsNothing);
      for (final key in [
        TestKeys.onboardingWeightDecrease,
        TestKeys.onboardingWeightIncrease,
      ]) {
        expect(
          tester
              .widget<IconButton>(
                find.descendant(
                  of: find.byKey(key),
                  matching: find.byType(IconButton),
                ),
              )
              .onPressed,
          isNull,
        );
      }

      await enterTextAt(tester, TestKeys.onboardingWeight, '72');
      expect(find.byKey(TestKeys.onboardingWeightSlider), findsOneWidget);

      await tapFinder(tester, find.byKey(TestKeys.onboardingWeightIncrease));
      expect(fieldValue(tester, TestKeys.onboardingWeight), '72.5');
      expect(_weightSliderValue(tester), 72.5);

      await tapFinder(tester, find.byKey(TestKeys.onboardingWeightIncrease));
      expect(fieldValue(tester, TestKeys.onboardingWeight), '73');

      await tapFinder(tester, find.byKey(TestKeys.onboardingWeightDecrease));
      expect(fieldValue(tester, TestKeys.onboardingWeight), '72.5');

      // 250 kg is above the slider's 35–200 band: the slider is hidden but the
      // stepper must continue from 250, not rewrite it to the old 200 cap.
      await enterTextAt(tester, TestKeys.onboardingWeight, '250');
      expect(find.byKey(TestKeys.onboardingWeightSlider), findsNothing);
      expect(find.textContaining('Slider covers 35–200 kg'), findsOneWidget);
      await tapFinder(tester, find.byKey(TestKeys.onboardingWeightIncrease));
      expect(fieldValue(tester, TestKeys.onboardingWeight), '250.5');
      expect(find.byKey(TestKeys.onboardingWeightSlider), findsNothing);

      // 32 kg is below the band: step to 32.5, not up to 35.
      await enterTextAt(tester, TestKeys.onboardingWeight, '32');
      expect(find.byKey(TestKeys.onboardingWeightSlider), findsNothing);
      await tapFinder(tester, find.byKey(TestKeys.onboardingWeightIncrease));
      expect(fieldValue(tester, TestKeys.onboardingWeight), '32.5');
      expect(find.byKey(TestKeys.onboardingWeightSlider), findsNothing);

      // The steppers clamp at the validator's 30–300 kg bounds.
      await enterTextAt(tester, TestKeys.onboardingWeight, '300');
      await tapFinder(tester, find.byKey(TestKeys.onboardingWeightIncrease));
      expect(fieldValue(tester, TestKeys.onboardingWeight), '300');

      await enterTextAt(tester, TestKeys.onboardingWeight, '30');
      await tapFinder(tester, find.byKey(TestKeys.onboardingWeightDecrease));
      expect(fieldValue(tester, TestKeys.onboardingWeight), '30');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a decimal comma parses for the numeric fields', (tester) async {
    expect(parseDecimal('72,5'), 72.5);
    expect(parseDecimal(' 72,5 '), 72.5);
    expect(parseDecimal('72.5'), 72.5);
    expect(parseDecimal(','), isNull);
    expect(parseDecimal(''), isNull);
    expect(parseDecimal(null), isNull);

    await pumpOnboarding(tester, draft: _draft(weightKg: null));
    await enterTextAt(tester, TestKeys.onboardingWeight, '72,5');

    // The comma stays in the field, but the model and the big readout use 72.5.
    expect(fieldValue(tester, TestKeys.onboardingWeight), '72,5');
    expect(find.text('72.5 kg'), findsOneWidget);
    expect(_weightSliderValue(tester), 72.5);
  });

  testWidgets('the goal-weight steppers stay inside the healthy band', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft(goalWeightKg: null));

    expect(find.byKey(TestKeys.onboardingGoalWeightSlider), findsNothing);
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '71.5');
    final healthyMin = 18.5 * 1.68 * 1.68;
    expect(_goalWeightSliderMax(tester), closeTo(72 - 0.5, 1e-9));

    // A lose goal cannot cross the current weight (the slider stops 0.5 below).
    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalWeightIncrease));
    expect(fieldValue(tester, TestKeys.onboardingGoalWeight), '71.5');
    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalWeightIncrease));
    expect(fieldValue(tester, TestKeys.onboardingGoalWeight), '71.5');

    // Nor drop below the healthy BMI floor.
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '52.5');
    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalWeightDecrease));
    expect(
      _goalWeightSliderValue(tester),
      closeTo(healthyMin, 0.05),
      reason: 'clamped at the BMI 18.5 minimum',
    );
    expect(fieldValue(tester, TestKeys.onboardingGoalWeight), '52.2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a gain goal-weight slider spans current weight to healthy max', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      draft: _draft(
        goalType: 'gain',
        weightKg: 60,
        goalWeightKg: null,
        goalRate: 0.25,
      ),
    );
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '65');

    final healthyMax = 24.9 * 1.68 * 1.68;
    expect(find.text('Healthy range: 52–70 kg'), findsOneWidget);
    expect(_goalWeightSliderMin(tester), closeTo(60 + 0.5, 1e-9));
    expect(_goalWeightSliderMax(tester), closeTo(healthyMax, 0.05));

    // The lower endpoint is a value the validator accepts.
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '60.5');
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.onboardingNext))
          .onPressed,
      isNotNull,
    );
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '65');

    // A gain goal cannot cross the healthy BMI ceiling.
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '70');
    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalWeightIncrease));
    expect(fieldValue(tester, TestKeys.onboardingGoalWeight), '70.3');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an empty goal-weight band hides the slider instead of inverting',
    (tester) async {
      await pumpOnboarding(
        tester,
        draft: _draft(
          goalType: 'gain',
          weightKg: 71,
          goalWeightKg: null,
          goalRate: 0.25,
        ),
      );
      await enterTextAt(tester, TestKeys.onboardingGoalWeight, '72');

      // Gain would need current + 0.5 = 71.5, but the healthy maximum is below
      // that: the band is empty, so no slider is rendered.
      expect(find.byKey(TestKeys.onboardingGoalWeightSlider), findsNothing);
      expect(
        find.textContaining('No slider band is available'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  // ---------------------------------------------------------------------------
  // Short viewports and landscape
  // ---------------------------------------------------------------------------

  testWidgets('short landscape viewports keep the title and CTA on screen', (
    tester,
  ) async {
    for (final size in [const Size(640, 360), const Size(600, 300)]) {
      await pumpOnboarding(tester, draft: _draft(sex: null), surface: size);

      expect(find.text('Sex'), findsOneWidget, reason: '$size: step title');
      final cta = find.byKey(TestKeys.onboardingNext);
      expect(cta, findsOneWidget, reason: '$size: CTA present');
      expect(cta.hitTestable(), findsOneWidget, reason: '$size: CTA tappable');
      expect(tester.takeException(), isNull, reason: '$size: no overflow');
    }
  });

  testWidgets('a keyboard on a short viewport still leaves the CTA tappable', (
    tester,
  ) async {
    const size = Size(640, 360);
    const keyboard = 200.0;
    await pumpOnboarding(tester, draft: _draft(sex: null), surface: size);

    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();

    expect(find.text('Sex'), findsOneWidget);
    final cta = find.byKey(TestKeys.onboardingNext);
    expect(cta.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(cta).bottom,
      lessThanOrEqualTo(size.height - keyboard + 0.5),
      reason: 'the CTA must stay above the keyboard',
    );
    expect(tester.takeException(), isNull);
  });

  // ---------------------------------------------------------------------------
  // Semantics
  // ---------------------------------------------------------------------------

  testWidgets('the weight slider exposes one labelled slider node', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpOnboarding(tester, draft: _draft(weightKg: null));
      await enterTextAt(tester, TestKeys.onboardingWeight, '70');
      // The label and the Slider's own value/actions are one merged node.
      final data = tester.getSemantics(find.byType(Slider)).getSemanticsData();
      expect(data.label, contains('Current weight'));
      expect(data.flagsCollection.isSlider, isTrue);
      expect(
        data.actions & SemanticsAction.increase.index,
        isNot(0),
        reason: 'the slider must expose its increase action',
      );
      expect(
        data.actions & SemanticsAction.decrease.index,
        isNot(0),
        reason: 'the slider must expose its decrease action',
      );
      // The old duplicate annotation must be gone.
      expect(find.bySemanticsLabel('Slider in kg'), findsNothing);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('the top bar announces the step and the setup progress', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpOnboarding(tester, draft: _draft(sex: null));

      expect(
        tester.getSemantics(find.bySemanticsLabel('Step 2 of 11')),
        isSemantics(label: 'Step 2 of 11', isLiveRegion: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Setup progress')),
        isSemantics(label: 'Setup progress', value: '18%'),
      );
    } finally {
      handle.dispose();
    }
  });

  // ---------------------------------------------------------------------------
  // Steps, back/close and the full fresh walk
  // ---------------------------------------------------------------------------

  testWidgets('edit mode uses a close affordance, forward flow uses back', (
    tester,
  ) async {
    final repository = FakeProfileRepository(bundle: sampleDoneBundle());
    await pumpOnboarding(tester, edit: true, repository: repository);
    expect(find.byKey(TestKeys.onboardingGoalLose), findsOneWidget);
    expect(
      tester.widget<IconButton>(find.byKey(TestKeys.onboardingBack)).tooltip,
      'Close',
    );
    expect(find.byIcon(Icons.close), findsWidgets);

    await pumpOnboarding(tester); // fresh run starts on Welcome with no back
    expect(find.byKey(TestKeys.onboardingBack), findsNothing);
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));
    expect(
      tester.widget<IconButton>(find.byKey(TestKeys.onboardingBack)).tooltip,
      'Back',
    );
    expect(find.byIcon(Icons.arrow_back), findsWidgets);
  });

  testWidgets('edit-mode Close falls back to Settings when nothing can pop', (
    tester,
  ) async {
    // Onboarding is the initial route, so context.canPop() is false. A legacy
    // account has no profile row; Close must still leave the flow.
    await pumpOnboarding(
      tester,
      edit: true,
      repository: FakeProfileRepository(bundle: sampleLegacyBundle()),
    );

    expect(
      tester.widget<IconButton>(find.byKey(TestKeys.onboardingBack)).tooltip,
      'Close',
    );
    await tapFinder(tester, find.byKey(TestKeys.onboardingBack));

    expect(find.text('stub:/settings'), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingScreen), findsNothing);
  });

  testWidgets('a fresh run reaches the reveal with every TestKey reachable', (
    tester,
  ) async {
    await pumpOnboarding(tester, surface: const Size(460, 1200));

    // Welcome
    expect(find.byKey(TestKeys.onboardingUnitsMetric), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingUnitsImperial), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingUnitsMetric));
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Goal
    expect(find.byKey(TestKeys.onboardingGoalLose), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingGoalMaintain), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingGoalGain), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalLose));
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Sex
    expect(find.byKey(TestKeys.onboardingSexFemale), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingSexMale), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingSexFemale));
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Age
    await enterTextAt(tester, TestKeys.onboardingAge, '32');
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Safety
    expect(find.byKey(TestKeys.onboardingSafetyPregnancy), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingSafetyEatingDisorder), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingSafetyNone), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingSafetyNone));
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Height
    expect(find.byKey(TestKeys.onboardingHeight), findsOneWidget);
    await enterTextAt(tester, TestKeys.onboardingHeight, '168');
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Weight
    expect(find.byKey(TestKeys.onboardingWeight), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingWeightDecrease), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingWeightIncrease), findsOneWidget);
    await enterTextAt(tester, TestKeys.onboardingWeight, '72');
    expect(find.byKey(TestKeys.onboardingWeightSlider), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Goal weight
    expect(find.byKey(TestKeys.onboardingGoalWeight), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingGoalWeightDecrease), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingGoalWeightIncrease), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingGoalWeightSlider), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingHealthyRange), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Pace
    expect(find.byKey(TestKeys.onboardingPace025), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingPace05), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingPace075), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingPace05));
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Activity
    expect(find.byKey(TestKeys.onboardingActivitySedentary), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingActivityLight), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingActivityModerate), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingActivityActive), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingActivityVeryActive), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingActivityLight));
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Diet style
    expect(find.byKey(TestKeys.onboardingDietBalanced), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingDietHighProtein), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingDietLowerCarb), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingDietVegetarian), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingDietVegan), findsOneWidget);
    await tapFinder(tester, find.byKey(TestKeys.onboardingDietBalanced));
    await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

    // Reveal
    expect(find.byKey(TestKeys.onboardingReveal), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingRevealCalories), findsOneWidget);
    expect(find.text('1720 kcal'), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingHowCalculated), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingAdjustTargets), findsOneWidget);
    expect(find.byKey(TestKeys.onboardingStartTracking), findsOneWidget);
    expect(profile.previewCalls, 1);

    await tapFinder(tester, find.byKey(TestKeys.onboardingStartTracking));
    expect(profile.completeCalls, 1);
    expect(profile.updateCalls, 0);
    final body = profile.lastCompleteBody!;
    expect(body['goal_type'], 'lose');
    expect(body['goal_weight_kg'], isNotNull);
    expect(body['goal_rate_kg_per_week'], 0.5);
    // Visual-only state never leaks into the wire body.
    expect(body.containsKey('units'), isFalse);
    expect(body.containsKey('theme'), isFalse);
    expect(find.text('stub:/today'), findsOneWidget);
  });

  // ---------------------------------------------------------------------------
  // Re-verification of the P0 visual fixes
  // ---------------------------------------------------------------------------

  testWidgets(
    'short landscape heroes give way and drop under 240px available',
    (tester) async {
      for (final entry in {
        const Size(640, 360): 121.6,
        const Size(600, 300): 97.6,
      }.entries) {
        await pumpOnboarding(
          tester,
          draft: _draft(sex: null),
          surface: entry.key,
        );
        expect(find.text('Sex'), findsOneWidget, reason: '${entry.key}: title');
        final hero = find.byKey(TestKeys.onboardingHero);
        expect(hero, findsOneWidget, reason: '${entry.key}: hero still shown');
        expect(
          tester.getSize(hero).height,
          closeTo(entry.value, 0.5),
          reason: '${entry.key}: the hero gives way before the CTA',
        );
        expect(
          find.byKey(TestKeys.onboardingNext).hitTestable(),
          findsOneWidget,
          reason: '${entry.key}: CTA tappable',
        );
        expect(
          tester.takeException(),
          isNull,
          reason: '${entry.key}: no overflow',
        );
      }

      // The top bar is 56 px, so 296 px leaves exactly 240 px for the content:
      // the (tiny) hero is still shown.
      await pumpOnboarding(
        tester,
        draft: _draft(sex: null),
        surface: const Size(600, 296),
      );
      expect(find.text('Sex'), findsOneWidget);
      expect(find.byKey(TestKeys.onboardingHero), findsOneWidget);
      expect(
        tester.getSize(find.byKey(TestKeys.onboardingHero)).height,
        closeTo(96, 0.5),
      );
      expect(tester.takeException(), isNull);

      // 295 px leaves 239 px: the hero is dropped, not squeezed into the CTA.
      await pumpOnboarding(
        tester,
        draft: _draft(sex: null),
        surface: const Size(600, 295),
      );
      expect(find.text('Sex'), findsOneWidget);
      expect(find.byKey(TestKeys.onboardingHero), findsNothing);
      final cta = find.byKey(TestKeys.onboardingNext);
      expect(cta.hitTestable(), findsOneWidget);
      expect(tester.getRect(cta).bottom, lessThanOrEqualTo(295));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a keyboard caps the landscape hero at 120px', (tester) async {
    const size = Size(640, 400);
    const keyboard = 100.0;
    await pumpOnboarding(tester, draft: _draft(sex: null), surface: size);
    expect(
      tester.getSize(find.byKey(TestKeys.onboardingHero)).height,
      closeTo(137.6, 0.5), // min(280, (400 - 56) * 0.40)
    );

    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byKey(TestKeys.onboardingHero)).height,
      closeTo(120, 0.5),
      reason: 'the keyboard hero is capped at 120 px',
    );
    final cta = find.byKey(TestKeys.onboardingNext);
    expect(cta.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(cta).bottom,
      lessThanOrEqualTo(size.height - keyboard),
      reason: 'the CTA must stay above the keyboard',
    );
  });

  testWidgets('forward and back slide the outgoing page the other way', (
    tester,
  ) async {
    await pumpOnboarding(tester, reduceMotion: false, settle: false);
    await _pumpUntil(tester, find.byKey(TestKeys.onboardingUnitsMetric));

    Rect page(OnboardingStep step) =>
        tester.getRect(find.byKey(ValueKey<OnboardingStep>(step)));

    // Forward: the incoming goal starts on the right, the leaving welcome is
    // already sliding out to the left (AnimatedSwitcher reverses the outgoing
    // animation). `_forward` alone would have put both on the same side.
    await tester.tap(find.byKey(TestKeys.onboardingNext));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(page(OnboardingStep.goal).left, greaterThan(0));
    expect(page(OnboardingStep.welcome).left, lessThan(0));

    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(const ValueKey<OnboardingStep>(OnboardingStep.welcome)),
      findsNothing,
    );

    // Back: the signs swap, so the two pages never travel together.
    await tester.tap(find.byKey(TestKeys.onboardingBack));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(page(OnboardingStep.welcome).left, lessThan(0));
    expect(page(OnboardingStep.goal).left, greaterThan(0));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the weight slider appears only inside the 35–200 kg band', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft(weightKg: null));
    for (final value in ['34.9', '35', '200', '200.1']) {
      await enterTextAt(tester, TestKeys.onboardingWeight, value);
      final inside = value == '35' || value == '200';
      expect(
        find.byKey(TestKeys.onboardingWeightSlider),
        inside ? findsOneWidget : findsNothing,
        reason: '$value kg slider visibility',
      );
      if (!inside) {
        expect(
          find.textContaining('Slider covers 35–200 kg'),
          findsOneWidget,
          reason: '$value kg shows the band hint instead of a dead slider',
        );
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the lose goal-weight endpoints are accepted by the validator', (
    tester,
  ) async {
    await pumpOnboarding(tester, draft: _draft(goalWeightKg: null));
    final healthyMin = 18.5 * 1.68 * 1.68;

    FilledButton next() =>
        tester.widget<FilledButton>(find.byKey(TestKeys.onboardingNext));

    // Upper endpoint: current weight minus 0.5 kg.
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '71.5');
    expect(find.byKey(TestKeys.onboardingGoalWeightSlider), findsOneWidget);
    expect(next().onPressed, isNotNull);
    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalWeightIncrease));
    expect(fieldValue(tester, TestKeys.onboardingGoalWeight), '71.5');
    expect(next().onPressed, isNotNull);

    // Lower endpoint: the BMI 18.5 minimum. Stepping down clamps exactly to it,
    // and the endpoint itself (18.5, not below) still continues.
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '52.5');
    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalWeightDecrease));
    expect(_goalWeightSliderValue(tester), closeTo(healthyMin, 0.05));
    expect(next().onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the gain goal-weight endpoints are accepted by the validator', (
    tester,
  ) async {
    await pumpOnboarding(
      tester,
      draft: _draft(
        goalType: 'gain',
        weightKg: 60,
        goalWeightKg: null,
        goalRate: 0.25,
      ),
    );
    FilledButton next() =>
        tester.widget<FilledButton>(find.byKey(TestKeys.onboardingNext));

    // Lower endpoint: exactly current + 0.5 kg.
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '60.5');
    expect(next().onPressed, isNotNull);

    // Upper endpoint: the healthy BMI 24.9 maximum.
    final healthyMax = 24.9 * 1.68 * 1.68;
    await enterTextAt(tester, TestKeys.onboardingGoalWeight, '70');
    await tapFinder(tester, find.byKey(TestKeys.onboardingGoalWeightIncrease));
    expect(_goalWeightSliderValue(tester), closeTo(healthyMax, 0.05));
    expect(next().onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each slider is one labelled node and the hero art is hidden', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpOnboarding(tester, draft: _draft(weightKg: null));
      await enterTextAt(tester, TestKeys.onboardingWeight, '70');
      _expectSingleSliderNode(tester, 'Current weight');

      // The decorative SVG must not become an image node in the semantics tree.
      final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
      expect(svg.excludeFromSemantics, isTrue);
      final imageNodes = _semanticsNodes(tester)
          .where((node) => node.getSemanticsData().flagsCollection.isImage)
          .toList();
      expect(imageNodes, isEmpty);

      await pumpOnboarding(tester, draft: _draft(goalWeightKg: null));
      await enterTextAt(tester, TestKeys.onboardingGoalWeight, '65');
      _expectSingleSliderNode(tester, 'Goal weight');

      // The old duplicate, actionless annotation is gone for both controls.
      expect(find.bySemanticsLabel('Slider in kg'), findsNothing);
      expect(find.bySemanticsLabel('Slider in lb'), findsNothing);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('the live counter and progress value follow the step', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpOnboarding(tester, draft: _draft(sex: null));
      expect(
        tester.getSemantics(find.bySemanticsLabel('Step 2 of 11')),
        isSemantics(label: 'Step 2 of 11', isLiveRegion: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Setup progress')),
        isSemantics(label: 'Setup progress', value: '18%'),
      );

      await tapFinder(tester, find.byKey(TestKeys.onboardingSexFemale));
      await tapFinder(tester, find.byKey(TestKeys.onboardingNext));

      expect(
        tester.getSemantics(find.bySemanticsLabel('Step 3 of 11')),
        isSemantics(label: 'Step 3 of 11', isLiveRegion: true),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Setup progress')),
        isSemantics(label: 'Setup progress', value: '27%'),
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('both contact sheets stay out of the asset bundle', (
    tester,
  ) async {
    for (final sheet in ['preview-light.svg', 'preview-dark.svg']) {
      expect(
        () => rootBundle.load('assets/illustrations/onboarding/$sheet'),
        throwsA(isA<FlutterError>()),
        reason: '$sheet is review-only and must not be bundled',
      );
    }

    var loaded = 0;
    for (final theme in ['light', 'dark']) {
      for (final name in _illustrations) {
        final data = await rootBundle.load(
          'assets/illustrations/onboarding/$theme/$name.svg',
        );
        expect(data.lengthInBytes, greaterThan(0));
        loaded++;
      }
    }
    expect(loaded, 24);
  });
}

/// Pumps 16 ms frames until [target] is present, without settling (the hero
/// animates forever when motion is enabled).
Future<void> _pumpUntil(
  WidgetTester tester,
  Finder target, {
  int maxFrames = 120,
}) async {
  for (var i = 0; i < maxFrames && target.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(target, findsWidgets);
}

Slider _weightSlider(WidgetTester tester) => tester.widget<Slider>(
  find.descendant(
    of: find.byKey(TestKeys.onboardingWeightSlider),
    matching: find.byType(Slider),
  ),
);

double _weightSliderValue(WidgetTester tester) => _weightSlider(tester).value;

Slider _goalWeightSlider(WidgetTester tester) => tester.widget<Slider>(
  find.descendant(
    of: find.byKey(TestKeys.onboardingGoalWeightSlider),
    matching: find.byType(Slider),
  ),
);

double _goalWeightSliderValue(WidgetTester tester) =>
    _goalWeightSlider(tester).value;

double _goalWeightSliderMin(WidgetTester tester) =>
    _goalWeightSlider(tester).min;

double _goalWeightSliderMax(WidgetTester tester) =>
    _goalWeightSlider(tester).max;

/// Every node in the live semantics tree, in depth-first order.
List<SemanticsNode> _semanticsNodes(WidgetTester tester) {
  final root = tester
      .binding
      .renderViews
      .first
      .owner!
      .semanticsOwner!
      .rootSemanticsNode!;
  final nodes = <SemanticsNode>[];
  void walk(SemanticsNode node) {
    nodes.add(node);
    node.visitChildren((child) {
      walk(child);
      return true;
    });
  }

  walk(root);
  return nodes;
}

/// A slider may own an internal child node that is merged into its parent; that
/// is still one accessible control. Assert exactly one *exposed* slider node
/// carries the human label and the value/adjust actions.
void _expectSingleSliderNode(WidgetTester tester, String label) {
  final sliders = _semanticsNodes(tester)
      .where((node) => node.getSemanticsData().flagsCollection.isSlider)
      .toList();
  final exposed = sliders.where((node) => !node.isMergedIntoParent).toList();
  expect(
    exposed,
    hasLength(1),
    reason: '$label must expose exactly one slider node',
  );

  final data = exposed.single.getSemanticsData();
  expect(data.label, contains(label));
  expect(data.value, matches(RegExp(r'^\d+%$')));
  expect(
    data.actions & SemanticsAction.increase.index,
    isNot(0),
    reason: '$label must expose the increase action',
  );
  expect(
    data.actions & SemanticsAction.decrease.index,
    isNot(0),
    reason: '$label must expose the decrease action',
  );
}
