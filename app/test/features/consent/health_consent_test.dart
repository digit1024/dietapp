import 'package:dietapp/config.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/daily_summary.dart';
import 'package:dietapp/domain/models/user_profile.dart';
import 'package:dietapp/features/consent/health_consent.dart';
import 'package:dietapp/features/onboarding/onboarding_screen.dart';
import 'package:dietapp/widgets/privacy_policy_link.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/profile_fakes.dart';

const _missing = HealthConsent();
const _given = HealthConsent(granted: true, grantedAt: '2026-12-28T10:00:00');

const _answered = ProfileDraft(
  goalType: 'lose',
  sex: 'female',
  age: 32,
  safetyAnswered: true,
  heightCm: 168,
  weightKg: 72,
  goalWeightKg: 65,
  goalRateKgPerWeek: 0.25,
  activityLevel: 'light',
);

void main() {
  FilledButton agreeButton(WidgetTester tester) =>
      tester.widget(find.byKey(TestKeys.healthConsentAgree));

  Future<FakeProfileRepository> pumpSetup(
    WidgetTester tester, {
    HealthConsent? consent = _missing,
    ProfileDraft? draft,
  }) async {
    useReducedMotion(tester);
    final base = samplePendingBundle();
    final profile = FakeProfileRepository(
      bundle: consent == null ? base : base.withConsent(consent),
    );
    await pumpScreen(
      tester,
      const OnboardingScreen(),
      profile: profile,
      draft: draft,
      overrides: [
        privacyUrlProvider.overrideWithValue('https://example.com/privacy'),
      ],
    );
    return profile;
  }

  group('before setup', () {
    testWidgets('the consent comes first, unticked, with the policy link', (
      tester,
    ) async {
      final profile = await pumpSetup(tester);
      expect(find.byKey(TestKeys.healthConsent), findsOneWidget);
      expect(find.byKey(TestKeys.privacyPolicyLink), findsOneWidget);
      expect(find.byKey(TestKeys.onboardingNext), findsNothing);
      final box = tester.widget<CheckboxListTile>(
        find.byKey(TestKeys.healthConsentCheckbox),
      );
      expect(box.value, isFalse);
      expect(agreeButton(tester).onPressed, isNull);

      await tapFinder(tester, find.byKey(TestKeys.healthConsentCheckbox));
      expect(profile.grantedVersion, isNull); // ticking alone sends nothing
      await tapFinder(tester, find.byKey(TestKeys.healthConsentAgree));
      expect(profile.grantedVersion, healthConsentVersion);
      expect(find.byKey(TestKeys.healthConsent), findsNothing);
      expect(find.byKey(TestKeys.onboardingNext), findsOneWidget);
    });

    testWidgets('saved answers are not sent before the consent', (
      tester,
    ) async {
      final profile = await pumpSetup(tester, draft: _answered);
      expect(profile.previewCalls, 0);
      await tapFinder(tester, find.byKey(TestKeys.healthConsentCheckbox));
      await tapFinder(tester, find.byKey(TestKeys.healthConsentAgree));
      expect(profile.previewCalls, 1);
      expect(find.byKey(TestKeys.onboardingReveal), findsOneWidget);
    });

    testWidgets('refusing opens the diary without a plan', (tester) async {
      final profile = await pumpSetup(tester);
      await tapFinder(tester, find.byKey(TestKeys.healthConsentDecline));
      expect(profile.skipCalls, 1);
      expect(profile.grantedVersion, isNull);
      expectRoutedToToday(tester);
    });

    testWidgets('a refused consent is explained and can be retried', (
      tester,
    ) async {
      final profile = await pumpSetup(tester);
      profile.consentError = ApiException(
        'The consent text has changed. Update the app and try again.',
        code: 'consent_version_mismatch',
        statusCode: 409,
      );
      await tapFinder(tester, find.byKey(TestKeys.healthConsentCheckbox));
      await tapFinder(tester, find.byKey(TestKeys.healthConsentAgree));
      expect(find.textContaining('Update the app'), findsOneWidget);
      expect(find.byKey(TestKeys.onboardingNext), findsNothing);
    });

    testWidgets('given consent, or a server without it, asks nothing', (
      tester,
    ) async {
      await pumpSetup(tester, consent: _given);
      expect(find.byKey(TestKeys.healthConsent), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await pumpSetup(tester, consent: null);
      expect(find.byKey(TestKeys.healthConsent), findsNothing);
    });
  });

  group('the questions', () {
    testWidgets('under 18 cannot continue', (tester) async {
      await pumpSetup(
        tester,
        consent: _given,
        draft: const ProfileDraft(goalType: 'lose', sex: 'female'),
      );
      await enterTextAt(tester, TestKeys.onboardingAge, '17');
      expect(find.textContaining('18 or older'), findsOneWidget);
      FilledButton next() => tester.widget(find.byKey(TestKeys.onboardingNext));
      expect(next().onPressed, isNull);
      await enterTextAt(tester, TestKeys.onboardingAge, '18');
      expect(next().onPressed, isNotNull);
    });

    testWidgets('the safety question can be skipped, exclusively', (
      tester,
    ) async {
      await pumpSetup(
        tester,
        consent: _given,
        draft: const ProfileDraft(goalType: 'lose', sex: 'female', age: 30),
      );
      bool ticked(Key key) =>
          tester.widget<CheckboxListTile>(find.byKey(key)).value!;
      await tapFinder(
        tester,
        find.byKey(TestKeys.onboardingSafetyEatingDisorder),
      );
      await tapFinder(tester, find.byKey(TestKeys.onboardingSafetyUndisclosed));
      expect(ticked(TestKeys.onboardingSafetyUndisclosed), isTrue);
      expect(ticked(TestKeys.onboardingSafetyEatingDisorder), isFalse);
      expect(find.textContaining('maintenance'), findsOneWidget);
      await tapFinder(tester, find.byKey(TestKeys.onboardingSafetyNone));
      expect(ticked(TestKeys.onboardingSafetyUndisclosed), isFalse);
    });

    test('an undisclosed answer drops the deficit from the request', () {
      final body = _answered
          .copyWith(safetyFlags: const ['not_disclosed'])
          .toBody();
      expect(body['safety_flags'], ['not_disclosed']);
      expect(body.containsKey('goal_weight_kg'), isFalse);
    });
  });

  group('an existing user, in the real app', () {
    late MockMealRepository meals;

    Future<FakeProfileRepository> pumpExisting(
      WidgetTester tester, {
      HealthConsent consent = _missing,
      String location = '/today',
    }) async {
      useReducedMotion(tester);
      meals = MockMealRepository();
      when(() => meals.getDailySummary(any())).thenAnswer(
        (i) async => DailySummary(
          date: i.positionalArguments.first as String,
          mealCount: 0,
          meals: const [],
          totalCalories: 0,
          totalProtein: 0,
          totalCarbs: 0,
          totalFat: 0,
          totalFiber: 0,
          totalSugar: 0,
        ),
      );
      final profile = FakeProfileRepository(
        bundle: sampleDoneBundle().withConsent(consent),
      );
      await pumpApp(
        tester,
        meals: meals,
        profile: profile,
        authState: const AuthState(
          baseUrl: 'http://test.local',
          token: harnessToken,
          username: 'alice',
          role: 'user',
        ),
        initialLocation: location,
      );
      return profile;
    }

    testWidgets('keeps the diary and is asked on Today', (tester) async {
      final profile = await pumpExisting(tester);
      expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
      await tapFinder(tester, find.byKey(TestKeys.todayConsentReview));
      await tapFinder(tester, find.byKey(TestKeys.healthConsentCheckbox));
      await tapFinder(tester, find.byKey(TestKeys.healthConsentAgree));
      expect(profile.grantedVersion, healthConsentVersion);
      expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
      expect(find.byKey(TestKeys.todayConsentCard), findsNothing);
    });

    testWidgets('"Not now" is remembered for this account only', (
      tester,
    ) async {
      await pumpExisting(tester);
      await tapFinder(tester, find.byKey(TestKeys.todayConsentLater));
      expect(find.byKey(TestKeys.todayConsentCard), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool('${AppConfig.kConsentLater}.alice/$healthConsentVersion'),
        isTrue,
      );
    });

    testWidgets('can delete the profile instead', (tester) async {
      final profile = await pumpExisting(tester);
      await tapFinder(tester, find.byKey(TestKeys.todayConsentReview));
      await tapFinder(tester, find.byKey(TestKeys.healthConsentWithdraw));
      await tapFinder(
        tester,
        find.byKey(TestKeys.healthConsentWithdrawConfirm),
      );
      expect(profile.withdrawCalls, 1);
      expect(find.byKey(TestKeys.todayScreen), findsOneWidget);
    });

    testWidgets('withdraws in Settings and stays in the diary', (tester) async {
      final profile = await pumpExisting(
        tester,
        consent: _given,
        location: '/settings',
      );
      expect(find.textContaining('28 Dec 2026'), findsOneWidget);
      await tapFinder(tester, find.byKey(TestKeys.healthConsentWithdraw));
      expect(find.textContaining('Your meals stay'), findsOneWidget);
      await tapFinder(
        tester,
        find.byKey(TestKeys.healthConsentWithdrawConfirm),
      );
      expect(profile.withdrawCalls, 1);
      expect(find.byKey(TestKeys.settingsScreen), findsOneWidget);
      expect(find.textContaining('No health data is stored'), findsOneWidget);
      // Still set up: no wizard took over.
      expect(find.byKey(TestKeys.onboardingScreen), findsNothing);
    });

    testWidgets('changing the plan asks first', (tester) async {
      await pumpExisting(tester, location: '/onboarding?edit=1');
      expect(find.byKey(TestKeys.healthConsent), findsOneWidget);
      expect(find.byKey(TestKeys.onboardingNext), findsNothing);
    });
  });
}
