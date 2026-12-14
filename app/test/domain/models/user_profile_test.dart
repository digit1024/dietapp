import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/user_profile.dart';
import 'package:dietapp/features/onboarding/onboarding_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ProfileBundle parsing', () {
    test('parses the full GET /me/profile bundle', () {
      final bundle = ProfileBundle.fromJson({
        'onboarding': {
          'completed_at': '2026-12-14T09:00:00',
          'version': 1,
          'required': true,
          'setup': 'done',
        },
        'profile': {
          'sex': 'female',
          'birth_year': 1994,
          'height_cm': 168.0,
          'weight_kg': 72.0,
          'activity_level': 'light',
          'goal_type': 'lose',
          'plan_mode': 'lose',
          'goal_weight_kg': 65.0,
          'goal_rate_kg_per_week': 0.25,
          'diet_style': 'balanced',
          'safety_flags': <String>[],
          'plan_formula_version': 1,
        },
        'plan': {
          'goals': {
            'calorie_goal': 1720,
            'protein_goal': 129,
            'carbs_goal': 170,
            'fat_goal': 58,
            'fiber_goal': 24,
            'sugar_goal': 43,
          },
          'source': 'calculated',
          'effective_rate_kg_per_week': 0.25,
          'projected_date': '2027-06-28',
          'bmr': 1449,
          'tdee': 1992,
        },
      });

      expect(bundle.isCompleted, isTrue);
      expect(bundle.isLegacy, isFalse);
      expect(bundle.onboarding.required, isTrue);
      expect(bundle.hasSafetyFlags, isFalse);
      expect(bundle.profile?.sex, 'female');
      expect(bundle.profile?.birthYear, 1994);
      expect(bundle.profile?.heightCm, 168);
      expect(bundle.profile?.goalWeightKg, 65);
      expect(bundle.profile?.goalRateKgPerWeek, 0.25);
      expect(bundle.plan?.goals.calorieGoal, 1720);
      expect(bundle.plan?.goals.proteinGoal, 129);
      expect(bundle.plan?.goals.fiberGoal, 24);
      expect(bundle.plan?.projectedDate, '2027-06-28');
      expect(bundle.plan?.bmr, 1449);
      expect(bundle.plan?.tdee, 1992);
    });

    test('preview has no onboarding section but still parses', () {
      final bundle = ProfileBundle.fromJson({
        'profile': {
          'sex': 'male',
          'safety_flags': ['eating_disorder_history'],
        },
        'plan': {
          'goals': {'calorie_goal': 1992, 'fiber_goal': 28},
          'source': 'calculated',
          'effective_rate_kg_per_week': null,
          'projected_date': null,
        },
      });

      expect(bundle.hasOnboarding, isFalse);
      expect(bundle.isCompleted, isFalse);
      expect(bundle.onboarding.isCompleted, isFalse);
      expect(bundle.onboarding.required, isFalse);
      expect(bundle.profile?.hasSafetyFlags, isTrue);
      expect(bundle.plan?.goals.calorieGoal, 1992);
      expect(bundle.plan?.effectiveRateKgPerWeek, isNull);
      expect(bundle.plan?.projectedDate, isNull);
    });

    test('survives missing keys, nulls and wrong types', () {
      final bundle = ProfileBundle.fromJson({
        'onboarding': {
          'completed_at': null,
          'version': 'bad',
          'required': null,
          'setup': 42,
        },
        'profile': {
          'birth_year': '1994',
          'height_cm': 'tall',
          'weight_kg': null,
          'safety_flags': 'not-a-list',
          'goal_weight_kg': 'heavy',
        },
        'plan': {'goals': 'not-a-map', 'bmr': 'low', 'tdee': 1992.9},
      });

      expect(bundle.onboarding.version, 0);
      expect(bundle.onboarding.required, isTrue);
      expect(bundle.onboarding.setup, '42');
      expect(bundle.profile?.birthYear, 0);
      expect(bundle.profile?.heightCm, 0);
      expect(bundle.profile?.weightKg, 0);
      expect(bundle.profile?.safetyFlags, isEmpty);
      expect(bundle.profile?.goalWeightKg, isNull);
      expect(bundle.plan?.goals.calorieGoal, 0);
      expect(bundle.plan?.bmr, isNull);
      expect(bundle.plan?.tdee, 1992);
    });

    test('an onboarding section without the required key fails closed', () {
      final bundle = ProfileBundle.fromJson({
        'onboarding': {'completed_at': null, 'version': 0, 'setup': 'pending'},
      });
      expect(bundle.hasOnboarding, isTrue);
      expect(bundle.onboarding.required, isTrue);
    });

    test('legacy is completed but not done', () {
      final bundle = ProfileBundle.fromJson({
        'onboarding': {
          'completed_at': '2025-01-01T00:00:00',
          'version': 0,
          'setup': 'legacy',
        },
      });
      expect(bundle.isCompleted, isTrue);
      expect(bundle.isLegacy, isTrue);
    });
  });

  group('ProfileDraft body', () {
    const base = ProfileDraft(
      goalType: 'lose',
      sex: 'female',
      age: 32,
      safetyAnswered: true,
      heightCm: 168,
      weightKg: 72,
      goalWeightKg: 65,
      goalRateKgPerWeek: 0.25,
      activityLevel: 'light',
      dietStyle: 'balanced',
    );

    test('sends snake_case and metric values', () {
      final body = base.toBody();
      expect(body['sex'], 'female');
      expect(body['age'], 32);
      expect(body['height_cm'], 168);
      expect(body['weight_kg'], 72);
      expect(body['goal_weight_kg'], 65);
      expect(body['goal_rate_kg_per_week'], 0.25);
      expect(body['diet_style'], 'balanced');
      expect(body['safety_flags'], isEmpty);
      expect(body.containsKey('targets'), isFalse);
    });

    test('maintain omits goal weight and pace', () {
      final body = base.copyWith(goalType: 'maintain').toBody();
      expect(body['goal_type'], 'maintain');
      expect(body.containsKey('goal_weight_kg'), isFalse);
      expect(body.containsKey('goal_rate_kg_per_week'), isFalse);
    });

    test('a safety flag omits goal weight/pace and custom targets', () {
      final body = base
          .copyWith(
            safetyFlags: const ['eating_disorder_history'],
            customTargets: const Goals(calorieGoal: 1500),
          )
          .toBody();
      expect(body['safety_flags'], ['eating_disorder_history']);
      expect(body.containsKey('goal_weight_kg'), isFalse);
      expect(body.containsKey('goal_rate_kg_per_week'), isFalse);
      expect(body.containsKey('targets'), isFalse);
    });

    test('custom targets are sent only after Adjust targets', () {
      final body = base
          .copyWith(customTargets: const Goals(calorieGoal: 1800))
          .toBody();
      expect(body['targets'], {
        'calorie_goal': 1800,
        'protein_goal': 150.0,
        'carbs_goal': 200.0,
        'fat_goal': 65.0,
      });
    });

    test('round-trips through the local draft JSON', () {
      final restored = ProfileDraft.fromJson({
        ...base.toJson(),
        'custom_targets': const Goals(calorieGoal: 1800).toJson(),
      });
      expect(restored.goalType, 'lose');
      expect(restored.age, 32);
      expect(restored.heightCm, 168);
      expect(restored.weightKg, 72);
      expect(restored.goalWeightKg, 65);
      expect(restored.goalRateKgPerWeek, 0.25);
      expect(restored.activityLevel, 'light');
      expect(restored.safetyAnswered, isTrue);
      expect(restored.customTargets?.calorieGoal, 1800);
    });
  });

  group('helpers', () {
    test('parseDecimal accepts a decimal comma', () {
      expect(parseDecimal('72,5'), 72.5);
      expect(parseDecimal('72.5'), 72.5);
      expect(parseDecimal('  '), isNull);
      expect(parseDecimal(null), isNull);
    });

    test('unit conversions round-trip', () {
      expect(lbToKg(kgToLb(72)), closeTo(72, 1e-9));
      expect(inchesToCm(cmToInches(168)), closeTo(168, 1e-9));
      final feet = cmToFeetInches(168);
      expect(feet.feet, 5);
      expect(feet.inches, closeTo(6.14, 0.01));
    });

    test('maintain and a safety override skip goal weight and pace', () {
      const base = ProfileDraft(
        goalType: 'lose',
        age: 32,
        heightCm: 168,
        weightKg: 72,
      );
      expect(onboardingSteps(base), contains(OnboardingStep.goalWeight));
      expect(onboardingSteps(base), contains(OnboardingStep.pace));

      final maintain = base.copyWith(goalType: 'maintain');
      expect(
        onboardingSteps(maintain),
        isNot(contains(OnboardingStep.goalWeight)),
      );
      expect(onboardingSteps(maintain), isNot(contains(OnboardingStep.pace)));

      final flagged = base.copyWith(
        safetyFlags: const ['pregnancy_breastfeeding'],
      );
      expect(
        onboardingSteps(flagged),
        isNot(contains(OnboardingStep.goalWeight)),
      );
      expect(onboardingSteps(flagged), isNot(contains(OnboardingStep.pace)));

      final minor = base.copyWith(age: 16);
      expect(
        onboardingSteps(minor),
        isNot(contains(OnboardingStep.goalWeight)),
      );
    });

    test('pace presets match what the server accepts', () {
      expect(pacePresets('lose'), [0.25, 0.5, 0.75]);
      expect(pacePresets('gain'), [0.25, 0.5]);
      expect(pacePresets('maintain'), isEmpty);
    });
  });
}
