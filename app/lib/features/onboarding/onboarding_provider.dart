import '../../domain/models/user_profile.dart';

/// The branching onboarding screens, in visual order.
enum OnboardingStep {
  welcome,
  goal,
  sex,
  age,
  safety,
  height,
  weight,
  goalWeight,
  pace,
  activity,
  dietStyle,
  reveal,
}

/// The steps for the current draft. Goal weight and pace only appear for
/// lose/gain without a safety or age override; maintenance and an override
/// skip straight from weight to activity.
List<OnboardingStep> onboardingSteps(ProfileDraft draft) {
  final steps = <OnboardingStep>[
    OnboardingStep.welcome,
    OnboardingStep.goal,
    OnboardingStep.sex,
    OnboardingStep.age,
    OnboardingStep.safety,
    OnboardingStep.height,
    OnboardingStep.weight,
  ];
  if (draft.needsGoalWeight) {
    steps.addAll([OnboardingStep.goalWeight, OnboardingStep.pace]);
  }
  steps.addAll([
    OnboardingStep.activity,
    OnboardingStep.dietStyle,
    OnboardingStep.reveal,
  ]);
  return steps;
}

/// Prefill the draft from an already-completed bundle (edit mode). The units
/// preference is display-only, so it comes from settings rather than the
/// metric profile.
ProfileDraft draftFromBundle(
  ProfileBundle bundle, {
  String units = 'metric',
  DateTime? now,
}) {
  final profile = bundle.profile;
  if (profile == null) return ProfileDraft(units: units);
  return ProfileDraft(
    units: units,
    goalType: profile.goalType.isEmpty ? null : profile.goalType,
    sex: profile.sex.isEmpty ? null : profile.sex,
    age: profile.ageAt(now ?? DateTime.now()),
    safetyFlags: profile.safetyFlags,
    safetyAnswered: true,
    heightCm: profile.heightCm > 0 ? profile.heightCm : null,
    weightKg: profile.weightKg > 0 ? profile.weightKg : null,
    goalWeightKg: profile.goalWeightKg,
    goalRateKgPerWeek: profile.goalRateKgPerWeek,
    activityLevel: profile.activityLevel.isEmpty ? null : profile.activityLevel,
    dietStyle: profile.dietStyle.isEmpty ? 'balanced' : profile.dietStyle,
    customTargets: bundle.plan?.source == 'custom'
        ? bundle.plan?.goals.toGoals()
        : null,
  );
}

/// Parses a user-entered number, accepting both the decimal point and the
/// decimal comma ("72,5" as well as "72.5").
double? parseDecimal(String? raw) {
  if (raw == null) return null;
  final cleaned = raw.trim().replaceAll(',', '.');
  if (cleaned.isEmpty) return null;
  return double.tryParse(cleaned);
}

/// Parses an age-like integer, rejecting a decimal.
int? parseWholeNumber(String? raw) {
  if (raw == null) return null;
  final cleaned = raw.trim();
  if (cleaned.isEmpty) return null;
  return int.tryParse(cleaned);
}

/// The permitted pace presets for a goal. Gain shares only the conservative
/// two the server accepts (docs/ONBOARDING.md §5.3).
List<double> pacePresets(String? goalType) => switch (goalType) {
  'lose' => const [0.25, 0.5, 0.75],
  'gain' => const [0.25, 0.5],
  _ => const [],
};

/// Projected date for the pace step (display only). The reveal uses the
/// server's authoritative date and rate.
DateTime? projectedDateFor(ProfileDraft draft, {DateTime? now}) {
  final current = draft.weightKg;
  final goal = draft.goalWeightKg;
  final rate = draft.goalRateKgPerWeek;
  if (current == null || goal == null || rate == null || rate <= 0) {
    return null;
  }
  final weeks = (current - goal).abs() / rate;
  final base = now ?? DateTime.now();
  return DateTime(
    base.year,
    base.month,
    base.day,
  ).add(Duration(days: (weeks * 7).round()));
}

/// Healthy-weight band (BMI 18.5–24.9) for a height in cm, in kg.
({double min, double max})? healthyWeightRange(double? heightCm) {
  if (heightCm == null || heightCm <= 0) return null;
  final metres = heightCm / 100;
  final square = metres * metres;
  return (min: 18.5 * square, max: 24.9 * square);
}
